## port-of: language-server/src/messages.rs
## port-status: verified
## (no upstream tests: tests/differential/lsp/capture_messages.sh records what
## upstream does with generated message streams, this replays them)
#
# SPDX-License-Identifier: Apache-2.0
#
# The suite "lsp-server crate" ports the tests of the crate lsp-server 0.10.0
# (src/msg.rs and src/lib.rs; MIT OR Apache-2.0, used here under Apache-2.0).

import std/[deques, json, os, strutils, unittest]
import gleam_in_nim/lsp_server
import ../tools/messagetrace


suite "lsp: messages":
  test "every recorded message stream":
    let scripts = scripts()
    check scripts.len > 0
    var same = 0
    for path in scripts:
      let expected = readFile(path.changeFileExt("trace"))
      let actual = trace(readFile(path))
      if actual == expected:
        inc same
      else:
        checkpoint "DIFFERENT " & path.extractFilename
        let a = actual.splitLines
        let e = expected.splitLines
        for i in 0 ..< max(a.len, e.len):
          let x = (if i < a.len: a[i] else: "<none>")
          let y = (if i < e.len: e[i] else: "<none>")
          if x != y:
            checkpoint "  line " & $(i + 1) & "\n    port:     " & x & "\n    upstream: " & y
            break
    echo "  lsp messages: ", same, " of ", scripts.len, " streams identical"
    check same == scripts.len

  test "the paths of file URLs":
    let urls = readFile(messagesDir / "urls.jsonl").splitLines
    let expected = readFile(messagesDir / "urls.trace").splitLines
    var same, notPorted = 0
    for i, line in urls:
      if line.len == 0: continue
      let actual = urlLine(parseJson(line).getStr)
      if actual == "not ported": inc notPorted
      if actual == expected[i]:
        inc same
      elif actual != "not ported":
        checkpoint "DIFFERENT " & line & "\n    port:     " & actual & "\n    upstream: " & expected[i]
    let total = urls.len - (if urls[^1].len == 0: 1 else: 0)
    echo "  file URLs: ", same, " of ", total - notPorted, " paths identical (and ", notPorted,
      " with a host the port does not parse)"
    check same + notPorted == total

suite "lsp-server crate":
  proc parse(text: string): Message = messageFromJson(parseJson(text))

  test "shutdown with explicit null":
    let m = parse("""{"jsonrpc": "2.0","id": 3,"method": "shutdown", "params": null }""")
    check m.kind == mkRequest and m.vRequest.id == requestId(3) and m.vRequest.`method` == "shutdown"

  test "shutdown with no params":
    let m = parse("""{"jsonrpc": "2.0","id": 3,"method": "shutdown"}""")
    check m.kind == mkRequest and m.vRequest.id == requestId(3) and m.vRequest.`method` == "shutdown"

  test "notification with explicit null":
    let m = parse("""{"jsonrpc": "2.0","method": "exit", "params": null }""")
    check m.kind == mkNotification and m.vNotification.`method` == "exit"

  test "notification with no params":
    let m = parse("""{"jsonrpc": "2.0","method": "exit"}""")
    check m.kind == mkNotification and m.vNotification.`method` == "exit"

  test "serialize request with null params":
    let m = toMessage(Request(id: requestId(3), `method`: "shutdown", params: newJNull()))
    check toText(m, jsonrpc = false) == """{"id":3,"method":"shutdown"}"""

  test "serialize notification with null params":
    let m = toMessage(Notification(`method`: "exit", params: newJNull()))
    check toText(m, jsonrpc = false) == """{"method":"exit"}"""

  test "serialize ok response":
    let m = toMessage(newOk(requestId(3), newJString("success")))
    check toText(m, jsonrpc = false) == """{"id":3,"result":"success"}"""

  test "serialize err response":
    let m = toMessage(newErr(requestId(3), -32600, "bad response message"))
    check toText(m, jsonrpc = false) ==
      """{"id":3,"error":{"code":-32600,"message":"bad response message"}}"""

  proc initializeStartTest(messages: seq[Message]): (RequestId, JsonNode) =
    let (server, client) = Connection.memory
    for m in messages: client.sender.send m
    result = server.initializeStart()
    check server.memoryQueues.outgoing.messages.len == 0

  test "not exit notification":
    let params = %*{"capabilities": {}}
    let (id, got) = initializeStartTest(@[
      toMessage(Notification(`method`: "initialized", params: newJObject())),
      toMessage(Request(id: requestId(234), `method`: "initialize", params: params))])
    check id == requestId(234) and got == params

  test "exit notification":
    expect ProtocolError:
      discard initializeStartTest(@[toMessage(Notification(`method`: "exit", params: newJNull()))])
