## Hover, go to definition, go to type definition, find references and document highlight
## (src/gleam_in_nim/language_server/engine.nim): upstream's language server
## tests, replayed on the projects they build (tests/golden/lsp, made by
## tests/differential/lsp/capture.sh), against upstream's snapshots.

import std/[strutils, unittest]
import ../tools/lspcheck

suite "language server":
  test "the read only features answer as upstream's tests":
    var identical, total = 0
    for c in readCases():
      if c.kind notin checkedKinds: continue
      inc total
      let (got, want, errors) = run(c)
      if got == want: inc identical
      else: checkpoint c.test & " differs " & errors.join("; ")
    echo "  lsp: ", identical, " of ", total, " upstream tests identical"
    check identical == total
