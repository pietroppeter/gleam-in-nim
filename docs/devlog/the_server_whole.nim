## devlog: 8 Dec 2026 ZO | The server, whole | The last file of the language server is ported: the loop that reads what the editor sends and answers it. Four hundred editor sessions, recorded on the reference `gleam lsp`, get the same messages back from the port. On the way, the sessions found a warning the port gave and Gleam does not.
## kind: port
import std/[json, sequtils, strutils, tables]
import nimib
import ../blocks
import ../../tests/lsp_sessions

nbInit
nb.usePost()

nbText: """
## The short version

- `server.rs` is ported, and with it `gleam lsp`: the port's `gleamc lsp` is a language server
  an editor can start. Every file of upstream's `language-server` crate now has its Nim
  counterpart, and the roadmap step *Language server: the server loop* is done.
- The test is the strongest one this series had: **whole editor sessions**. Real projects on
  disk, the editor's messages played to the reference `gleam lsp`, and everything it sends back
  recorded. The port's server then plays the same sessions in the same directories. All 400
  sessions get the same messages back, byte for byte, once a few lists that upstream keeps in
  no fixed order are sorted.
- The sessions found one bug, and it was not in the server. The port's type checker warned
  "Match on a literal value" on `case wibble.Wobble { ... }`, where Gleam says nothing.
- `gleamc lsp` does not download dependencies yet: that is the step of the Hex client, and a
  small stand-in covers projects whose packages are already there.

## What the server does

An editor and a language server talk in JSON messages over standard input and output
([Talking to the editor](../talking-to-the-editor/) took that part apart). Two kinds matter
here:

- A **request** wants an answer: *what is under the cursor?* (hover), *where is this defined?*,
  *what can I type here?* (completion), *what fixes are there?* (code actions), *format this
  file*. The server answers each one exactly once, with the request's `id`.
- A **notification** wants nothing back: *I opened this file*, *its text is now this*,
  *I saved it*, *I closed it*. The server remembers the unsaved text
  ([What the editor is told](../what-the-editor-is-told/)) and, when the editor pauses,
  compiles the project again.

The server's own messages go the other way without being asked: *these are the errors and
warnings of this file now* (`publishDiagnostics`), *I am downloading dependencies* (progress),
*please tell me when `gleam.toml` changes*.

`server.rs` is the switchboard between all of this and the parts ported before it. For a
request it finds the file's project ([One engine per project](../one-engine-per-project/)),
asks that project's engine, writes the answer as JSON, and sends the diagnostics the engine's
last compile left. That makes it short (under 800 lines upstream) and the end of a long chain:
a wrong answer anywhere before it shows up here.

## Four hundred editor sessions

Upstream has no tests of `server.rs`. So the sessions come from the tests that exist: each of
the recorded language server tests whose project has no dependencies becomes a real project
on disk, and a session:
"""

nbCode:
  let sessions = readSessions()
  let first = sessions[0]
  echo "sessions: ", sessions.len
  echo "files of the first one: ", first.files.mapIt(it[0]).join(", ")
  for message in first.input:
    echo "  -> ", message["method"].getStr, (if message.hasKey("id"): " (request)" else: "")

nbText: """
The test's own request comes after the file is opened; then every session formats the file,
changes it in memory (adding a function nobody uses, so a new warning must appear), asks for
its symbols, saves and closes it. `tests/differential/lsp/sessions.py` plays each session to
the reference `gleam lsp` and records every message it sends back. Here is what came back for
the first one:
"""

nbCode:
  for text in first.output:
    let message = parseJson(text)
    if message.hasKey("method"): echo "  <- ", message["method"].getStr
    else: echo "  <- the answer to request ", message["id"]

nbText: """
The port then plays the same session through its own server, in the same directory (the
answers carry the path of each file in their URIs), on a connection in memory, and compares:
"""

nbCode:
  var same = 0
  var messages = 0
  for s in sessions:
    let methods = s.methodsOf
    let got = normalise(replay(s), methods)
    messages += s.output.len
    if got == normalise(s.output, methods): inc same
  echo same, " of ", sessions.len, " sessions identical (", messages, " messages from the reference)"

nbNote("""
Played four times, the reference itself does not send the same bytes. The diagnostics of
several files come in a different order, and so do completion items, references, highlights
and the text edits of one file: upstream keeps them in a `HashMap` or a `HashSet`, whose
order changes from run to run. LSP gives the order of those lists no meaning, so both sides
are sorted before they are compared. Every other message must match exactly. After sorting,
four runs of the reference agree with each other.
""", nkGleam, "Gleam's own order is not fixed")

nbText: """
## What the sessions found

On the first run, 397 of 400 sessions matched. Two code actions that create a file lacked
`"options": {"overwrite": false, "ignoreIfExists": true}`, a detail of the server's JSON. The
third difference was more interesting: after opening this module, the port published a
warning that the reference does not:
"""

nbCode:
  for s in sessions:
    if s.test.endsWith("rename_file_changes_all_correct_ast_nodes"):
      for (name, code) in s.files:
        if name == "src/app.gleam": echo code

nbText: """
The port said *"Match on a literal value: there's no need to pattern match on this value"*
about `case wibble.Wobble`. `wibble.Wobble` is a constructor without fields, so it can look
like a constant. But Gleam warns only when the subject is written as a literal or as a plain
name of a constructor (`Wobble`); a constructor through its module (`wibble.Wobble`) never
counts. The function deciding this, `record_constructor_arity`, had gained an extra case in
the port, for a module select. One line came out, and all 400 sessions match.

The recorded language server tests did not catch it, because they never look at warnings,
and the type checker's tests did not either. The session did, because it shows everything the
server would show an editor.

## What this changes for the port

- New: `language_server/server.nim` (all of `server.rs`), `cli/lsp.nim` (`gleam lsp`, with
  `ProjectIO`'s locker), and `gleamc lsp` in `tools/gleamc.nim`. The server writes the port's
  answers as `lsp_types` serialises them: camelCase names, absent fields left out, kinds as
  numbers.
- New test: `tests/test_lsp_sessions.nim` replays `tests/golden/lsp/sessions.jsonl`, recorded
  by `tests/differential/lsp/sessions.py`, which needs the reference binary.
- Fixed: `recordConstructorArity` (`ast/typed_functions.nim`) is upstream's again, so
  `case module.Constructor` no longer warns.
- Two new entries in the [divergences](../../decisions/#divergences): the order of those
  unordered lists, and dependencies. Until the Hex client step ports downloading,
  `gleamc lsp` reads `manifest.toml` as it is, or writes upstream's empty manifest for a
  project without dependencies, and says so clearly for any other project.
- The step *Language server: the server loop* is done, and with it every file of upstream's
  `language-server` crate has its Nim counterpart.

## Sources

- [`language-server/src/server.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/server.rs)
  and [`compiler-cli/src/lsp.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/lsp.rs),
  Gleam v1.19.2.
- `record_constructor_arity` in
  [`compiler-core/src/ast/typed.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/ast/typed.rs)
  and `check_subject_for_redundant_match` in
  [`compiler-core/src/type_/expression.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/expression.rs).
- The [Language Server Protocol specification](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/),
  version 3.17.
"""

nbSave
