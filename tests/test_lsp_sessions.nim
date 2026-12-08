## The language server, whole (src/gleam_in_nim/language_server/server.nim):
## editor sessions recorded on the reference `gleam lsp`, replayed on the
## port's server (tests/lsp_sessions.nim), with what the two servers send back
## compared message by message.
##
##   nim r tests/test_lsp_sessions.nim [FILTER]   # the sessions that differ

import std/[os, strutils]
when not isMainModule: import std/unittest
import lsp_sessions

when isMainModule:
  # nim r tests/test_lsp_sessions.nim [FILTER]: the sessions that differ, with
  # the first message that does.
  let filter = if paramCount() > 0: paramStr(1) else: ""
  var same, total = 0
  for s in readSessions():
    if filter notin s.test: continue
    inc total
    let methods = s.methodsOf
    let want = normalise(s.output, methods)
    var got: seq[string]
    try: got = normalise(replay(s), methods)
    except CatchableError, Defect:
      echo "ERROR ", s.test, " raised ", getCurrentExceptionMsg().splitLines[0]
      continue
    if got == want:
      inc same
      continue
    echo "ERROR ", s.test, " (", got.len, " messages, want ", want.len, ")"
    for i in 0 ..< max(got.len, want.len):
      let g = if i < got.len: got[i] else: "(none)"
      let w = if i < want.len: want[i] else: "(none)"
      if g != w:
        echo "  want ", w[0 ..< min(w.len, 600)]
        echo "  got  ", g[0 ..< min(g.len, 600)]
        break
  echo same, " of ", total, " sessions identical"
else:
  suite "lsp: whole sessions":
    test "the server answers recorded editor sessions as upstream's":
      var same, total = 0
      for s in readSessions():
        inc total
        let methods = s.methodsOf
        let got = try: normalise(replay(s), methods)
                  except CatchableError: @[getCurrentExceptionMsg()]
        if got == normalise(s.output, methods): inc same
        else: checkpoint s.test & " differs"
      echo "  lsp sessions: ", same, " of ", total, " identical"
      check same == total
