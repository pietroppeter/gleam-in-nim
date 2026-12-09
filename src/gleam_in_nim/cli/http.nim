## port-of: compiler-cli/src/http.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-cli/src/http.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/http.rs

## The HTTP client of the command line: sends the requests of the Hex client
## over HTTPS.
##
## How this differs from the Rust (decision 0018): reqwest with rustls is
## Nim's `std/httpclient` with the system's OpenSSL, so a build that sends
## requests needs `-d:ssl` (without it, `send` fails with an HTTP error that
## says so). Like reqwest, it trusts the system's certificates, adds the one
## of `GLEAM_CACERTS_PATH` when it is set, and goes through the proxy of
## `HTTPS_PROXY` (or `https_proxy`, `ALL_PROXY`) unless `NO_PROXY` lists the
## host. Like reqwest, a request without an `accept` header gets `*/*`.
## Android's own trust store is not ported. The client is made anew
## for each request, where upstream keeps one in a `OnceLock`.
import std/[options, os, strutils, uri]
import ../[error, hexpm, io]
import ../io/tar_http
import ./fs

when defined(ssl):
  import std/[net, openssl]
  import std/httpclient as stdhttp except HttpClient

type
  CliHttpClient* = ref object of tar_http.HttpClient

proc newHttpClient*(): CliHttpClient = CliHttpClient()

proc httpError(message: string): ref CompileFailure =
  ## `Error::http`
  compileFailure(Error(kind: ekHttp, vHttp: message))

proc envVar(names: varargs[string]): string =
  for name in names:
    let value = getEnv(name)
    if value.len > 0: return value

proc noProxyMatches*(noProxy, host: string): bool =
  ## reqwest's `NO_PROXY`: `*` matches every host; otherwise a list of
  ## domains (a leading `.` optional), each matching itself and its
  ## subdomains, and of IP addresses.
  let host = host.toLowerAscii
  for item in noProxy.split(','):
    var item = item.strip.toLowerAscii
    if item.len == 0: continue
    if item == "*": return true
    if item.startsWith('.'): item = item[1 .. ^1]
    if item.startsWith("*."): item = item[2 .. ^1]
    if host == item or host.endsWith("." & item): return true
  false

proc proxyFor*(url: string): string =
  ## The proxy to send a request to `url` through, or "" for none.
  let parsed = parseUri(url)
  let proxy =
    if parsed.scheme == "https": envVar("HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy")
    else: envVar("HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy")
  if proxy.len == 0: return ""
  if noProxyMatches(envVar("NO_PROXY", "no_proxy"), parsed.hostname): return ""
  proxy

when defined(ssl):
  proc sslContext(): SslContext =
    ## The system's certificates, and the one of `GLEAM_CACERTS_PATH`.
    result = newContext(verifyMode = CVerifyPeer)
    let certificatePath = getEnv("GLEAM_CACERTS_PATH")
    if certificatePath.len > 0:
      discard fs.readBytes(certificatePath) # a file error first, as upstream reads it
      if SSL_CTX_load_verify_locations(result.context, certificatePath.cstring, nil) != 1:
        raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
          action: action(fiaParse), path: certificatePath,
          cause: other("not a PEM certificate"))))

method send*(self: CliHttpClient, request: HttpRequest): HttpResponse =
  when not defined(ssl):
    raise httpError("this build of the compiler cannot send HTTPS requests " &
                    "(it was built without -d:ssl)")
  else:
    let proxyUrl = proxyFor(request.url)
    let client = stdhttp.newHttpClient(userAgent = "", sslContext = sslContext(),
      proxy = (if proxyUrl.len > 0: newProxy(proxyUrl) else: nil))
    defer: client.close()
    let headers = newHttpHeaders()
    for (key, value) in request.headers: headers.add(key, value)
    # reqwest's default headers, put in when the request has none of its own
    if not headers.hasKey("accept"): headers["accept"] = "*/*"
    var body = newString(request.body.len)
    for i, b in request.body: body[i] = char(b)
    let response =
      try:
        client.request(request.url, httpMethod = request.`method`, body = body,
                       headers = headers)
      except CatchableError as error:
        raise httpError("error sending request for url (" & request.url & "): " & error.msg)
    result.status = response.code.int
    for key, value in response.headers:
      result.headers.add (key, value)
    let content =
      try: response.body
      except CatchableError as error:
        raise httpError("error decoding response body: " & error.msg)
    result.body = newSeq[byte](content.len)
    for i, c in content: result.body[i] = byte(c)
