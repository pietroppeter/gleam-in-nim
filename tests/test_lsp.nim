## The language server (hover, definitions, references, highlight, signature help,
## completion, rename, code actions, folding ranges, document symbols)
## (src/gleam_in_nim/language_server/engine.nim): upstream's language server
## tests, replayed on the projects they build (tests/golden/lsp, made by
## tests/differential/lsp/capture.sh) and compiled by the engine, against
## upstream's snapshots.

import std/[algorithm, options, strutils, unittest]
import gleam_in_nim/language_server/engine
import ../tools/lspcheck
import lsp_test_io

suite "language server":
  test "the language server answers as upstream's tests":
    var identical, total = 0
    for c in readCases():
      if not c.isChecked: continue
      inc total
      let (got, want, errors) = run(c)
      if got == want: inc identical
      else: checkpoint c.test & " differs " & errors.join("; ")
    echo "  lsp: ", identical, " of ", total, " upstream tests identical"
    check identical == total

  test "completions for an unqualified import without braces":
    # Upstream tests/completion.rs, which the recorder does not see: it
    # compiles one source, then asks for completions in another, so the
    # engine answers from the last compile that worked
    # (https://github.com/gleam-lang/gleam/issues/6167).
    let code = "import dep."
    let dep = "\npub const wibble = \"wibble\"\n\npub fn wobble() {\n  todo\n}\n\n" &
      "pub type Wibble {\n  Wibble\n}"
    let position = Position(line: 0, character: 11)
    let tester = TestProject(src: "import dep", rootPackageModules: @[("dep", dep)])
    let io = newLanguageServerTestIO()
    let engine = tester.buildEngine(io)
    # Pass a valid source to compile once
    discard io.srcModule("app", tester.src)
    discard engine.compilePlease()
    # Update source to the one we want to test
    discard io.srcModule("app", code)
    let completions = engine.project.completion("app", position, code).get(@[])
      .sortedByIt(it.label)
    let output = showComplete(code, position) & "\n\n----- Completion content -----\n" &
      formatCompletionResults(completions)
    # The snapshot of upstream's test.
    check output == """import dep.|


----- Completion content -----
Wibble
  kind:   Class
  detail: Type
  sort:   4_Wibble
  edits:
    [0:11-0:11]: "{type Wibble}"
Wibble
  kind:   EnumMember
  detail: Wibble
  sort:   4_Wibble
  desc:   dep
  edits:
    [0:11-0:11]: "{Wibble}"
wibble
  kind:   Constant
  detail: String
  sort:   4_wibble
  desc:   dep
  edits:
    [0:11-0:11]: "{wibble}"
wobble
  kind:   Function
  detail: fn() -> a
  sort:   4_wobble
  desc:   dep
  edits:
    [0:11-0:11]: "{wobble}"
"""

  test "completions_for_type_import_completions_without_brackets":
    # Upstream tests/completion.rs, of the same shape as the test above (one
    # compile, then completions on a newer source): an opaque type offers only
    # itself, as `type Wibble`, and not its constructor.
    let code = "import dep."
    let dep = "\npub opaque type Wibble {\n  Wibble(wibble: String, wobble: Int)\n}\n"
    let position = Position(line: 0, character: 11)
    let tester = TestProject(src: "import dep", rootPackageModules: @[("dep", dep)])
    let io = newLanguageServerTestIO()
    let engine = tester.buildEngine(io)
    discard io.srcModule("app", tester.src)
    discard engine.compilePlease()
    discard io.srcModule("app", code)
    let completions = engine.project.completion("app", position, code).get(@[])
      .sortedByIt(it.label)
    let output = showComplete(code, position) & "\n\n----- Completion content -----\n" &
      formatCompletionResults(completions)
    # The snapshot of upstream's test.
    check output == """import dep.|


----- Completion content -----
Wibble
  kind:   Class
  detail: Type
  sort:   4_Wibble
  edits:
    [0:11-0:11]: "{type Wibble}"
"""
