## devlog: 8 Dec 2026 L | The signature as you type | Signature help, the first part of the step that brings completion, rename and signature help: the signature of the function being called, with the argument being written underlined. All 26 of upstream's tests answer as upstream does.
## kind: port
import std/[options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

var byName = initTable[string, Case]()
var counts = initOrderedTable[string, int]()
var total, identical = 0
for c in readCases():
  byName[c.test] = c
  counts.mgetOrPut(c.kind, 0) += 1
  if c.kind == "signature_help":
    inc total
    let (got, want, _) = run(c)
    if got == want: inc identical

proc replay(test: string) =
  let (got, want, _) = run(byName["tests::signature_help::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- While a call is being written, the editor shows the called function's signature and
  underlines the argument the cursor is at. That is **signature help**, and it is the
  smallest of the three features of the roadmap step *lsp-completion* (completion, rename,
  signature help), so it goes first.
- The port answers all **""" & $identical & " of " & $total & """** of upstream's signature
  help tests as upstream does.
- The recorder that replays upstream's language server tests learned to write down the
  arguments a test passes that its snapshot does not show: the name to rename to, the
  completion to apply, the text typed before the code. The tests of completion and rename
  are now recorded too, for the next parts.

## Which argument is being written

The interesting part is not printing the signature (the type printer does that) but deciding
which argument to underline. Positional arguments fill the unlabelled parameters in order;
labelled ones can come in any order, after the positional ones. So the answer is: the next
unlabelled parameter if some are still missing, otherwise the first labelled parameter whose
label has not been used. Here every parameter is labelled, only `c` has been given, and the
cursor is after the comma, so the first label not used yet, `a`, is underlined:
"""

nbCode:
  replay("help_shows_first_missing_labelled_argument_if_out_of_order")

nbText: """
Two details change the answer. In a `use` expression, the last argument is the callback the
rest of the block becomes, so when that is the one left, there is nothing to underline. And
once a labelled argument has appeared, a positional one after it is an error: the help gives
up underlining rather than guess.

## What was recorded

`tests/differential/lsp/patch_tests.py` now also patches three helpers of upstream's tests
(in a copy of the pinned checkout, as before): `completion_with_prefix` and
`apply_completion` in `tests/completion.rs`, and `rename` in `tests/rename.rs`. Each writes
its argument as an extra line, which `tools/lspcheck.nim join` adds to the test's case.
`tests/golden/lsp/cases.jsonl` now holds these tests:
"""

nbCode:
  for kind, n in counts:
    echo kind.alignLeft(20), n

nbText: """
## What this changes for the port

- New: `src/gleam_in_nim/language_server/signature_help.nim`, a port of the whole of
  `signature_help.rs`, and `signatureHelp` in `engine.nim`.
- The recorder records the arguments of the completion and rename helpers; completion and
  rename are the next parts of *lsp-completion*.

## Sources

- [`language-server/src/signature_help.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/signature_help.rs)
  and its tests,
  [`tests/signature_help.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/signature_help.rs),
  Gleam v1.19.2.
"""

nbSave
