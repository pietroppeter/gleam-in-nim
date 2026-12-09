# The Nim half of the differential test of the Hex API: the same cases as
# src/main.rs, run on src/gleam_in_nim/hexpm.nim, printed the same way.
import std/[options, strutils]
import gleam_in_nim/hexpm

proc unhexBytes(s: string): seq[byte] =
  for i in 0 ..< s.len div 2: result.add byte(parseHexInt(s[2 * i .. 2 * i + 1]))

proc unhex(s: string): string =
  for b in unhexBytes(s): result.add char(b)

proc hex(bytes: openArray[byte]): string =
  for b in bytes: result.add toHex(b, 2).toLowerAscii

proc hex(s: string): string = hex(s.toOpenArrayByte(0, s.high))

proc opt(s: string): Option[string] =
  if s == "-": none(string) else: some(unhex(s))

proc writeCredentials(s: string): WriteActionCredentials =
  let parts = s.split(':')
  if parts[0] == "k": WriteActionCredentials(kind: wcApiKey, apiKey: unhex(parts[1]))
  else: WriteActionCredentials(kind: wcOAuthAccessToken, accessToken: unhex(parts[1]),
                               oneTimePassword: unhex(parts[2]))

proc readCredentials(s: string): Credentials =
  let parts = s.split(':')
  if parts[0] == "k": Credentials(kind: cApiKey, value: unhex(parts[1]))
  else: Credentials(kind: cOAuthAccessToken, value: unhex(parts[1]))

proc reason(s: string): RetirementReason =
  case s
  of "other": rrOther
  of "invalid": rrInvalid
  of "security": rrSecurity
  of "deprecated": rrDeprecated
  else: rrRenamed

const kindNames: array[ApiErrorKind, string] = ["Json", "Io", "RateLimited",
  "InvalidCredentials", "UnexpectedResponse", "InvalidPackageNameFormat",
  "IncorrectPayloadSignature", "InvalidProtobuf", "InvalidVersionFormat", "NotFound",
  "InvalidVersionRequirementFormat", "IncorrectChecksum", "Forbidden", "NotReplacing",
  "LateModification", "LateDeletion", "OAuthTimeout", "OAuthAccessDenied", "ExpiredToken",
  "OAuthRefreshTokenRejected", "IncorrectOneTimePassword"]

proc error(e: ref ApiError): string =
  if e.kind == aeJson: "E Json\n"
  else: "E " & kindNames[e.kind] & " " & hex(e.msg) & "\n"

proc request(r: HttpRequest): string =
  result = "R " & r.`method` & " " & r.url & "\n"
  for (name, value) in r.headers: result.add "H " & name & ": " & value & "\n"
  result.add "B " & hex(r.body) & "\n"

template guarded(body: untyped): string =
  try: body
  except ApiError as e: error(e)

proc unit(body: proc ()): string =
  try:
    body()
    "O ok\n"
  except ApiError as e: error(e)

proc response(status, authenticate, body: string): HttpResponse =
  result = HttpResponse(status: parseInt(status), body: unhexBytes(body))
  let value = opt(authenticate)
  if value.isSome: result.headers.add ("www-authenticate", value.get)

proc run(f: seq[string]): string =
  let config = newConfig()
  case f[0]
  of "remove_api_key": request(apiRemoveApiKeyRequest(unhex(f[1]), writeCredentials(f[2]), config))
  of "retire": request(apiRetireReleaseRequest(unhex(f[1]), unhex(f[2]), reason(f[3]),
                                               opt(f[4]), writeCredentials(f[5]), config))
  of "unretire": request(apiUnretireReleaseRequest(unhex(f[1]), unhex(f[2]),
                                                   writeCredentials(f[3]), config))
  of "remove_docs": guarded(request(apiRemoveDocsRequest(unhex(f[1]), unhex(f[2]),
                                                         writeCredentials(f[3]), config)))
  of "publish_docs": guarded(request(apiPublishDocsRequest(unhex(f[1]), unhex(f[2]),
                                     unhexBytes(f[3]), writeCredentials(f[4]), config)))
  of "publish_package": request(apiPublishPackageRequest(unhexBytes(f[1]),
                                writeCredentials(f[2]), config, f[3] == "true"))
  of "revert": guarded(request(apiRevertReleaseRequest(unhex(f[1]), unhex(f[2]),
                                                       writeCredentials(f[3]), config)))
  of "add_owner": request(apiAddOwnerRequest(unhex(f[1]), unhex(f[2]),
                          (if f[3] == "full": olFull else: olMaintainer),
                          writeCredentials(f[4]), config))
  of "transfer_owner": request(apiTransferOwnerRequest(unhex(f[1]), unhex(f[2]),
                                                       writeCredentials(f[3]), config))
  of "remove_owner": request(apiRemoveOwnerRequest(unhex(f[1]), unhex(f[2]),
                                                   writeCredentials(f[3]), config))
  of "device_auth": request(oauthDeviceAuthorisationRequest(unhex(f[1]), unhex(f[2]), config))
  of "refresh": request(oauthRefreshTokenRequest(unhex(f[1]), unhex(f[2]), config))
  of "me": request(getMeRequest(readCredentials(f[1]), config))
  of "revoke": request(revokeOauthTokenByHashRequest(unhex(f[1]), writeCredentials(f[2]), config))
  of "resp":
    let r = response(f[2], f[3], f[4])
    case f[1]
    of "remove_api_key": unit(proc () = apiRemoveApiKeyResponse(r))
    of "retire": unit(proc () = apiRetireReleaseResponse(r))
    of "unretire": unit(proc () = apiUnretireReleaseResponse(r))
    of "remove_docs": unit(proc () = apiRemoveDocsResponse(r))
    of "publish_docs": unit(proc () = apiPublishDocsResponse(r))
    of "publish_package": unit(proc () = apiPublishPackageResponse(r))
    of "revert": unit(proc () = apiRevertReleaseResponse(r))
    of "add_owner": unit(proc () = apiAddOwnerResponse(r))
    of "transfer_owner": unit(proc () = apiTransferOwnerResponse(r))
    of "remove_owner": unit(proc () = apiRemoveOwnerResponse(r))
    of "revoke": unit(proc () = revokeOauthTokenByHashResponse(r))
    of "refresh":
      guarded((let t = oauthRefreshTokenResponse(r);
               "O " & hex(t.accessToken) & " " & hex(t.refreshToken) & "\n"))
    of "me": guarded("O " & hex(getMeResponse(r).username) & "\n")
    else:
      try:
        var auth = oauthDeviceAuthorisationResponse("the-client", r)
        var output = "O " & hex(auth.userCode) & " " & hex(auth.verificationUri) & "\n"
        output.add request(auth.pollTokenRequest(config))
        for poll in f[5 .. ^1]:
          let at = poll.find(':')
          try:
            let step = auth.pollTokenResponse(response(poll[0 ..< at], "-", poll[at + 1 .. ^1]))
            case step.kind
            of psDone: output.add "O done " & hex(step.tokens.accessToken) & " " &
                                  hex(step.tokens.refreshToken) & "\n"
            of psSleepThenPollAgain: output.add "O sleep " & $step.seconds & "\n"
          except ApiError as e: output.add error(e)
        output
      except ApiError as e: error(e)
  else: raise newException(ValueError, "unknown case " & f[0])

var output = ""
for line in stdin.lines:
  if line.len == 0: continue
  let result = try: run(line.split('\t'))
               except UriPanic as e: "P " & e.msg & "\n"
  output.add result & ".\n"
stdout.write output
