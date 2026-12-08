## Editor sessions recorded on the reference `gleam lsp`
## (tests/differential/lsp/sessions.py, tests/golden/lsp/sessions.jsonl),
## replayed on the port's server (src/gleam_in_nim/language_server/server.nim)
## in the same directories. Used by tests/test_lsp_sessions.nim and the post
## *The server, whole*.
##
## Upstream's server keeps some answers in a `HashMap` or `HashSet`, so their
## order changes from run to run: the diagnostics of several files, and the
## items of a completion, of references, of highlights and the text edits of
## one file. Before comparing, both sides put those in a fixed order. Every
## other message must be the same, byte for byte.

import std/[algorithm, deques, json, os, sequtils, tables]
import gleam_in_nim/lsp_server
import gleam_in_nim/language_server/server
import gleam_in_nim/cli/lsp

const sessionsFile* = currentSourcePath().parentDir / "golden" / "lsp" / "sessions.jsonl"

const unordered = ["textDocument/completion", "textDocument/references",
                   "textDocument/documentHighlight"]

proc sortedArray(node: JsonNode): JsonNode =
  var items = node.elems
  items.sort(proc (a, b: JsonNode): int = cmp(serdeValue(a), serdeValue(b)))
  result = newJArray()
  for item in items: result.add item

proc sortChanges(node: JsonNode): bool =
  ## Puts the text edits of every file of every `changes` in order; whether
  ## any was there.
  case node.kind
  of JObject:
    for key in toSeq(node.keys):
      let value = node[key]
      if key == "changes" and value.kind == JObject:
        for uri in toSeq(value.keys):
          value[uri] = sortedArray(value[uri])
          result = true
      elif sortChanges(value): result = true
  of JArray:
    for item in node.elems:
      if sortChanges(item): result = true
  else: discard

proc normalise*(output: seq[string], methods: Table[string, string]): seq[string] =
  ## The messages, with what upstream sends in no fixed order put in order.
  var run: seq[(string, string)] ## publishDiagnostics: (uri, text)
  proc flush(into: var seq[string]) =
    run.sort(proc (a, b: (string, string)): int = cmp(a[0], b[0]))
    for (_, text) in run: into.add text
    run.setLen 0
  for text in output:
    let node = parseJson(text)
    if node{"method"}.getStr == "textDocument/publishDiagnostics":
      run.add (node["params"]["uri"].getStr, text)
      continue
    result.flush()
    var changed = false
    if node.hasKey("result"):
      let id = $node["id"]
      if methods.getOrDefault(id) in unordered and node["result"].kind == JArray:
        node["result"] = sortedArray(node["result"])
        changed = true
      if sortChanges(node["result"]): changed = true
    result.add(if changed: serdeValue(node) else: text)
  result.flush()

type Session* = object
  test*, root*: string
  files*: seq[(string, string)]
  input*: seq[JsonNode]
  output*: seq[string]

proc readSessions*(path = sessionsFile): seq[Session] =
  for line in lines(path):
    if line.len == 0: continue
    let d = parseJson(line)
    var s = Session(test: d["test"].getStr, root: d["root"].getStr)
    for name, content in d["files"]: s.files.add (name, content.getStr)
    s.input = d["input"].elems
    s.output = d["output"].elems.mapIt(it.getStr)
    result.add s

proc methodsOf*(s: Session): Table[string, string] =
  for m in s.input:
    if m.hasKey("id"): result[$m["id"]] = m["method"].getStr

proc replay*(s: Session): seq[string] =
  ## What the port's server sends back in the session, as text.
  removeDir(s.root)
  for (name, content) in s.files:
    createDir(parentDir(s.root / name))
    writeFile(s.root / name, content)
  let (serverSide, clientSide) = Connection.memory()
  let incoming = memoryQueues(serverSide).incoming
  for m in s.input: incoming.messages.addLast messageFromJson(m)
  try:
    newLanguageServer(serverSide, newLspProjectIO()).run()
  finally:
    removeDir(s.root)
  let outgoing = memoryQueues(clientSide).incoming
  while outgoing.messages.len > 0:
    result.add outgoing.messages.popFirst.toText

