## port-of: compiler-cli/src/hex/auth.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/hex/auth.rs.

## Signing in to Hex. A write command (publish, retire, owners, docs) needs
## credentials, and this is where they come from, in order:
##
## 1. a Hex API key in the environment variable `HEXPM_API_KEY`;
## 2. the OAuth refresh token kept in `credentials.toml` of the Hex cache,
##    encrypted with a local password (the age format, `encryption.nim`),
##    exchanged for a new pair of tokens at every use;
## 3. the OAuth device flow: Hex shows a code, the user confirms it in the
##    browser, and the command polls Hex until it says yes or no.
##
## How this differs from the Rust:
##
## - The tokio runtime is gone: requests are sent one after the other, and
##   the poll waits with `sleep`.
## - `opener::open_browser` is ported for what Gleam needs: `$BROWSER` when it
##   is set, otherwise `xdg-open`. Upstream falls back to a copy of the
##   xdg-open script that the crate carries; the port does not carry it, and
##   says nothing if `xdg-open` cannot be started (upstream's fallback runs
##   detached, so its failure is silent too). WSL's browser is not ported.
## - `credentials.toml` is written as `toml::to_string` writes this struct:
##   the four strings in toml_writer's default style (a multi-line basic
##   string for the armored token).

import std/[nativesockets, options, os, osproc, strutils]
from std/unicode import runeLen
import ../../[encryption, error, hexpm, paths, toml_de]
from ../../toml import `$`
import ../../crypto/sha2
import ../../error/file_io
import ../../build/package_loader/gleam_file
import ../../[http_uri, rust_debug]
import ../../io/tar_http
import ../../hex as corehex
import ../[cli, fs]

const
  hexOauthClientId* = "877731e8-cb88-45e1-9b84-9214de7da421"
  localPassPrompt* = "Local password"
  apiEnvName* = "HEXPM_API_KEY"
  readonlyApiEnvName* = "HEXPM_READ_API_KEY"

type
  EncryptedLegacyApiKey* = object
    name*: string

  HexAuthentication* = ref object
    http: HttpClient
    localPassword: Option[string]
    hexConfig: Config

  StoredOAuthRepoCredentials = object
    api: string
    repository: string
    refreshToken: string      ## an encrypted refresh token
    refreshTokenHash: string  ## its hash, so it can be revoked even if it cannot be decrypted

  StoredOAuthCredentials = object
    hexpm: StoredOAuthRepoCredentials

proc writeCredentials*(credentials: Credentials): WriteActionCredentials

proc newHexAuthentication*(http: HttpClient, hexConfig: Config): HexAuthentication =
  HexAuthentication(http: http, localPassword: none(string), hexConfig: hexConfig)

# --- opener::open_browser -------------------------------------------------------

proc openBrowser(uri: string): bool =
  ## Starts the browser on `uri`, detached; false when it cannot be started.
  let browser = getEnv("BROWSER")
  try:
    if existsEnv("BROWSER"):
      discard startProcess(browser, args = [uri], options = {poUsePath, poDaemon})
    else:
      try:
        discard startProcess("xdg-open", args = [uri], options = {poUsePath, poDaemon})
      except OSError:
        discard
    true
  except OSError:
    false

proc sendUserToOauthVerificationUrl(deviceAuthorisation: OAuthDeviceAuthorisation) =
  ## The code first, then Enter opens the browser, so the browser window does
  ## not hide the code.
  let uri = deviceAuthorisation.verificationUri
  echo "Your Hex verification code:\n\n    " & deviceAuthorisation.userCode &
    "\n\nVerify this code matches what is shown in your browser.\n\nPress Enter to open " & uri
  var line: string
  discard stdin.readLine(line)
  if not openBrowser(uri):
    echo "\nFailed to open the browser, please navigate to " & uri

# --- credentials.toml -----------------------------------------------------------

func tomlString(s: string): string =
  ## toml_writer's `TomlStringBuilder::as_default` for the strings written
  ## here: a basic string when nothing needs escaping and there is no newline,
  ## a literal one when only backslashes or double quotes would, a multi-line
  ## basic one for text with newlines, else the escaped basic string.
  var newline, escape, escapeCodes = false
  var singleQuotes, doubleQuotes, seqSingle, seqDouble = 0
  for c in s:
    if c == '\'': inc seqSingle; singleQuotes = max(singleQuotes, seqSingle)
    else: seqSingle = 0
    if c == '"': inc seqDouble; doubleQuotes = max(doubleQuotes, seqDouble)
    else: seqDouble = 0
    case c
    of '\\': escape = true
    of '\t': discard
    of '\n': newline = true
    of '\0' .. '\x08', '\x0B' .. '\x1F', '\x7F': escapeCodes = true
    else: discard
  proc escaped(s: string, ml: bool): string =
    var quotes = 0
    for c in s:
      if c == '"':
        inc quotes
        if quotes > (if ml: 2 else: 0):
          result.add "\\\""
          quotes = 0
          continue
      else: quotes = 0
      case c
      of '\b': result.add "\\b"
      of '\t': result.add "\\t"
      of '\n': result.add(if ml: "\n" else: "\\n")
      of '\f': result.add "\\f"
      of '\r': result.add "\\r"
      of '\\': result.add "\\\\"
      of '\0' .. '\x07', '\x0B', '\x0E' .. '\x1F', '\x7F': result.add "\\u" & toHex(ord(c), 4)
      else: result.add c
  if not (escapeCodes or escape or doubleQuotes > 0 or newline):
    "\"" & s & "\""
  elif not (escapeCodes or singleQuotes > 0 or newline):
    "'" & s & "'"
  elif not (escapeCodes or escape or doubleQuotes > 2):
    "\"\"\"" & (if newline: "\n" else: "") & s & "\"\"\""
  elif not (escapeCodes or singleQuotes > 2):
    "'''" & (if newline: "\n" else: "") & s & "'''"
  elif newline:
    "\"\"\"\n" & escaped(s, true) & "\"\"\""
  else:
    "\"" & escaped(s, false) & "\""

func toToml(c: StoredOAuthCredentials): string =
  "[hexpm]\n" &
    "api = " & tomlString(c.hexpm.api) & "\n" &
    "repository = " & tomlString(c.hexpm.repository) & "\n" &
    "refresh_token = " & tomlString(c.hexpm.refreshToken) & "\n" &
    "refresh_token_hash = " & tomlString(c.hexpm.refreshTokenHash) & "\n"

proc readUri(v: Value): string =
  ## `http_serde::uri`'s visitor: a string that parses as a URI.
  let s = readStr(v, "uri")
  spanning(v):
    if not parseUri(s).isOk: invalidValue("string " & rustString(s), "uri")
  s

proc readRepoCredentials(v: Value): StoredOAuthRepoCredentials =
  var c = StoredOAuthRepoCredentials()
  discard readStruct(v, StructSpec(expecting: "struct StoredOAuthRepoCredentials",
    fields: @[field("api"), field("repository"), field("refresh_token"),
              field("refresh_token_hash")]), proc (i: int, value: Value) =
      case i
      of 0: c.api = readUri(value)
      of 1: c.repository = readUri(value)
      of 2: c.refreshToken = readStr(value)
      else: c.refreshTokenHash = readStr(value))
  c

proc readCredentials(v: Value): StoredOAuthCredentials =
  var c = StoredOAuthCredentials()
  discard readStruct(v, StructSpec(expecting: "struct StoredOAuthCredentials",
    fields: @[field("hexpm")]), proc (i: int, value: Value) =
      c.hexpm = readRepoCredentials(value))
  c

# --- the local password ---------------------------------------------------------

proc askForNewLocalPassword(self: HexAuthentication) =
  ## A new password, at least eight characters long; the old one is
  ## forgotten.
  const requiredLength = 8
  self.localPassword = none(string)
  echo "Please enter a new unique password, at least " & $requiredLength &
    " characters long.\nIt will be used to locally encrypt your Hex API tokens.\n"
  while true:
    let password = askPassword(localPassPrompt)
    if password.runeLen < requiredLength:
      echo "\nPlease use a password at least " & $requiredLength & " characters long.\n"
    else:
      self.localPassword = some(password)
      return

proc getLocalPassword(self: HexAuthentication): string =
  if self.localPassword.isSome: return self.localPassword.get
  let password = askPassword(localPassPrompt)
  self.localPassword = some(password)
  password

# --- the stored token -----------------------------------------------------------

func toHexLower(bytes: openArray[byte]): string =
  for b in bytes: result.add toHex(int(b), 2).toLowerAscii

proc encryptAndStoreOauthRefreshToken(self: HexAuthentication, tokens: OAuthTokens) =
  let path = globalHexpmOauthCredentialsPath()
  let localPassword = self.getLocalPassword()
  let encryptedRefreshToken = encryptWithPassphrase(
    tokens.refreshToken.toOpenArrayByte(0, tokens.refreshToken.high), localPassword)
  let credentials = StoredOAuthCredentials(hexpm: StoredOAuthRepoCredentials(
    api: self.hexConfig.apiBase,
    repository: self.hexConfig.repositoryBase,
    refreshToken: encryptedRefreshToken,
    refreshTokenHash: toHexLower(sha256(tokens.refreshToken.toOpenArrayByte(0,
      tokens.refreshToken.high)))))
  withFileIo(fs.write(path, credentials.toToml))

proc readStoredEncryptedOauthRefreshToken(self: HexAuthentication): Option[StoredOAuthRepoCredentials] =
  let path = globalHexpmOauthCredentialsPath()
  if not (fileExists(path) or dirExists(path)): return none(StoredOAuthRepoCredentials)
  let toml = withFileIo(fs.read(path))
  let parsed = fromStr(toml, readCredentials)
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: path, cause: other($parsed.error))))
  some(parsed.value.hexpm)

proc deleteLegacyApiKeyFromFilesystem(self: HexAuthentication) =
  let path = globalHexpmLegacyCredentialsPath()
  if not (fileExists(path) or dirExists(path)): return
  withFileIo(fs.deleteFile(path))

proc readStoredLegacyApiKey(self: HexAuthentication): Option[EncryptedLegacyApiKey] =
  ## The key of the old `credentials` file: its name on the first line, the
  ## encrypted key (no longer used, but it must be there) after it.
  let path = globalHexpmLegacyCredentialsPath()
  if not (fileExists(path) or dirExists(path)): return none(EncryptedLegacyApiKey)
  let text = withFileIo(fs.read(path))
  let newline = text.find('\n')
  if newline < 0: return none(EncryptedLegacyApiKey)
  some(EncryptedLegacyApiKey(name: text[0 ..< newline]))

# --- requests -------------------------------------------------------------------

proc send(self: HexAuthentication, request: HttpRequest): HttpResponse =
  self.http.send(request)

proc revokeOldTokens(self: HexAuthentication, credentials: Credentials,
                     previousOauthToken: Option[StoredOAuthRepoCredentials],
                     previousLegacyKey: Option[EncryptedLegacyApiKey]) =
  if previousOauthToken.isNone and previousLegacyKey.isNone: return
  echo "\nRevoking old authentication credentials"
  let credentials = writeCredentials(credentials)
  if previousOauthToken.isSome:
    let request = revokeOauthTokenByHashRequest(previousOauthToken.get.refreshTokenHash,
                                                credentials, self.hexConfig)
    let response = self.send(request)
    try: revokeOauthTokenByHashResponse(response)
    except ApiError as error: raise hexError(error)
  if previousLegacyKey.isSome:
    let request = apiRemoveApiKeyRequest(previousLegacyKey.get.name, credentials, self.hexConfig)
    let response = self.send(request)
    try: apiRemoveApiKeyResponse(response)
    except ApiError as error: raise hexError(error)

proc pollForOauthNextStep(self: HexAuthentication,
                          deviceAuthorisation: var OAuthDeviceAuthorisation): PollStep =
  let request = deviceAuthorisation.pollTokenRequest(self.hexConfig)
  let response = self.send(request)
  try: deviceAuthorisation.pollTokenResponse(response)
  except ApiError as error: raise hexError(error)

proc createOauthDeviceAuthorisation(self: HexAuthentication): OAuthDeviceAuthorisation =
  ## The client is named after the machine, so its session is easy to tell
  ## apart in the Hex console.
  let clientName = "Gleam (" & getHostname() & ")"
  let request = oauthDeviceAuthorisationRequest(hexOauthClientId, clientName, self.hexConfig)
  let response = self.send(request)
  try: oauthDeviceAuthorisationResponse(hexOauthClientId, response)
  except ApiError as error: raise hexError(error)

proc createAndStoreNewCredentialsViaOauth*(self: HexAuthentication): Credentials =
  ## New tokens through the OAuth flow; the tokens stored before, if any,
  ## are revoked.
  let previousOauthToken = self.readStoredEncryptedOauthRefreshToken()
  let previousLegacyKey = self.readStoredLegacyApiKey()
  var deviceAuthorisation = self.createOauthDeviceAuthorisation()
  sendUserToOauthVerificationUrl(deviceAuthorisation)
  var tokens: OAuthTokens
  while true:
    let next = self.pollForOauthNextStep(deviceAuthorisation)
    case next.kind
    of psDone:
      tokens = next.tokens
      break
    of psSleepThenPollAgain:
      sleep(next.seconds * 1000)
  # New tokens, so a new local password to encrypt them with.
  self.askForNewLocalPassword()
  self.encryptAndStoreOauthRefreshToken(tokens)
  let credentials = tokens.asCredentials
  self.revokeOldTokens(credentials, previousOauthToken, previousLegacyKey)
  self.deleteLegacyApiKeyFromFilesystem()
  credentials

proc readAndDecryptAndRefreshStoredTokens(self: HexAuthentication): Option[OAuthTokens] =
  ## The stored refresh token, decrypted and exchanged for new tokens; the
  ## new refresh token is stored for next time. None when nothing is stored.
  let encryptedCredentials = self.readStoredEncryptedOauthRefreshToken()
  if encryptedCredentials.isNone: return none(OAuthTokens)
  let localPassword = self.getLocalPassword()
  let stored = encryptedCredentials.get.refreshToken
  var refreshToken: string
  try:
    refreshToken = decryptWithPassphrase(stored.toOpenArrayByte(0, stored.high), localPassword)
  except DecryptError:
    raise compileFailure(Error(kind: ekFailedToDecryptLocalHexApiKey))
  let request = oauthRefreshTokenRequest(hexOauthClientId, refreshToken, self.hexConfig)
  let response = self.send(request)
  var tokens: OAuthTokens
  try: tokens = oauthRefreshTokenResponse(response)
  except ApiError as error: raise hexError(error)
  self.encryptAndStoreOauthRefreshToken(tokens)
  some(tokens)

proc apiKeyCredentials*(apiKey: string): Option[Credentials] =
  let apiKey = apiKey.strip
  if apiKey.len == 0: none(Credentials)
  else: some(Credentials(kind: cApiKey, value: apiKey))

proc readEnvApiKey(): Option[Credentials] =
  ## `HEXPM_API_KEY`: a Hex API key for the write commands.
  apiKeyCredentials(getEnv(apiEnvName))

proc readEnvReadonlyApiKey*(): Option[Credentials] =
  ## `HEXPM_READ_API_KEY`: a Hex API key for the reading requests (resolving
  ## and downloading), which Hex limits less than anonymous ones.
  apiKeyCredentials(getEnv(readonlyApiEnvName))

proc getOrCreateApiCredentials*(self: HexAuthentication): Credentials =
  ## Credentials for the Hex API: from the environment, else the stored
  ## token, else the OAuth flow. A revoked session goes to the OAuth flow
  ## too: its token is no use and needs no revoking.
  let key = readEnvApiKey()
  if key.isSome: return key.get
  try:
    let tokens = self.readAndDecryptAndRefreshStoredTokens()
    if tokens.isSome: return tokens.get.asCredentials
  except CompileFailure as failure:
    if failure.error.kind != ekHexSessionRevoked: raise
  self.createAndStoreNewCredentialsViaOauth()

proc writeCredentials*(credentials: Credentials): WriteActionCredentials =
  ## `crate::hex::write_credentials`, here so that auth needs no import of
  ## `cli/hex.nim`: an OAuth token asks for a two-factor code.
  case credentials.kind
  of cApiKey: WriteActionCredentials(kind: wcApiKey, apiKey: credentials.value)
  of cOAuthAccessToken:
    let oneTimePassword = ask("Enter your two-factor authentication code")
    WriteActionCredentials(kind: wcOAuthAccessToken, accessToken: credentials.value,
                           oneTimePassword: oneTimePassword)
