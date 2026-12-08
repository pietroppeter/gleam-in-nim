## What upstream's message buffer and progress reporter (and under them the
## crate lsp-server) do with a stream of LSP messages, done by the port: the
## Nim side of tests/differential/lsp/port_trace.rs. tests/test_messages.nim
## compares it with the traces capture_messages.sh records.
#
# SPDX-License-Identifier: Apache-2.0

import std/[algorithm, deques, json, options, os, streams]
import gleam_in_nim/[error, lsp_server, url]
import gleam_in_nim/language_server/[messages, progress]

const requestNames: array[RequestKind, string] = ["Format", "Hover", "GoToDefinition",
  "GoToTypeDefinition", "Completion", "CodeAction", "SignatureHelp", "DocumentSymbol",
  "FoldingRange", "PrepareRename", "Rename", "FindReferences", "DocumentHighlight",
  "RenameFiles"]

proc json*(s: string): string = serdeValue(newJString(s))

proc messageLine*(m: LspMessage): string =
  case m.kind
  of lmRequest: "  request " & $m.id & " " & requestNames[m.request.kind]
  of lmNotification:
    let n = m.notification
    case n.kind
    of nkSourceFileChangedInMemory: "  changed " & json(n.path) & " " & json(n.text)
    of nkSourceFileOpened: "  opened " & json(n.path) & " " & json(n.text)
    of nkSourceFileClosed: "  closed " & json(n.path)
    of nkSourceFileSaved: "  saved " & json(n.path)
    of nkConfigFileChanged: "  config changed " & json(n.path)
    of nkCompilePlease: "  compile please"

proc drain(client: Connection, output: var string) =
  let queue = client.memoryQueues.incoming
  while queue.messages.len > 0:
    let s = newStringStream()
    queue.messages.popFirst.write(s)
    output.add "sent " & json(s.data) & "\n"

proc trace*(bytes: string): string =
  ## What port_trace.rs prints for a script, by the port.
  var output = ""
  let input = newStringStream(bytes)
  var bursts: seq[seq[Message]] = @[@[]]
  while true:
    try:
      let m = read(input)
      if m.isNone: break
      let message = m.get
      if message.kind == mkNotification and message.vNotification.`method` == "$/port/pause":
        bursts.add @[]
      else:
        bursts[^1].add message
    except IOError:
      output.add "read error\n"
      break
  let (server, client) = Connection.memory
  var buffer = initMessageBuffer()
  var reporter: ConnectionProgressReporter = nil
  block bursting:
    for burst in bursts:
      for m in burst:
        if m.kind == mkNotification and m.vNotification.`method` == "$/port/progress":
          case m.vNotification.params.getStr
          of "new": reporter = newConnectionProgressReporter(server, newJObject())
          of "begin": reporter.dependencyDownloadingStarted()
          of "end": reporter.dependencyDownloadingFinished()
          else:
            reporter.compilationStarted()
            reporter.compilationFinished()
        else:
          client.sender.send m
      while true:
        if server.memoryQueues.incoming.messages.len == 0 and buffer.messages.len == 0:
          break
        try:
          let next = buffer.receive(server)
          case next.kind
          of nxMorePlease: output.add "more\n"
          of nxStop:
            output.add "stop\n"
            break bursting
          of nxHandle:
            output.add "handle\n"
            for m in next.messages:
              output.add messageLine(m) & "\n"
        except CompileFailure:
          output.add "error\n"
          break bursting
        except UrlError, LspCastFailure:
          output.add "panic\n"
          break bursting
      drain(client, output)
  drain(client, output)
  output

proc urlLine*(url: string): string =
  ## What port_trace_urls prints for a URL: its path as JSON, or `panic`;
  ## `not ported` for a host this port does not parse.
  try: json(fileUrlToPath(url))
  except UrlNotPorted: "not ported"
  except UrlError: "panic"

let messagesDir* = getEnv("MESSAGES_DIR",
  currentSourcePath.parentDir.parentDir / "tests" / "golden" / "lsp" / "messages")
  ## The recorded streams; MESSAGES_DIR for streams recorded elsewhere
  ## (capture_messages.sh with OUT).

proc scripts*(): seq[string] =
  ## The recorded streams, in order.
  for path in walkFiles(messagesDir / "*.lsp"): result.add path
  result.sort()
