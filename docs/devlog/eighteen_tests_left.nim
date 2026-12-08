## devlog: 8 Dec 2026 ZZE | Eighteen tests left | The audit's ledger listed eighteen upstream tests in the language server, the parser, the docs and the formatter that nothing in the port replayed. Fourteen are now replayed and pass, and four are commented out upstream.
## kind: tooling
import nimib
import ../blocks

nbInit
nb.usePost()

nbText: """
## The short version

- The final audit keeps a ledger of upstream's `#[test]` functions and of which ones a test
  of the port reads ([The audit, part one](../final-audit-part-one/)). After its third part,
  eighteen tests in the files this thread ported were still unread. The audit thread handed
  them over so that no test would be done twice.
- **Fourteen are replayed now, and all pass:** one completion test, five parser tests, four
  docs tests and four formatter tests. None of them found a bug.
- **Four need nothing.** The four `test_remove_unused_qualified_*` tests in the language
  server's `action.rs` sit inside a `/* TODO: implement qualified unused location */`
  comment. Upstream does not run them, so there is nothing to replay.

## Why the recorders missed them

The port's replays read upstream's inputs where upstream writes them: the arguments of an
`assert_*!` macro, a snapshot, or a test project. These tests put their input somewhere
else:

| Tests | Where the input is | Now read by |
|---|---|---|
| `completions_for_type_import_completions_without_brackets` | a source compiled once, then a second source asked for completions | `tests/test_lsp.nim`, written out like its sibling test |
| `bare_expression` | `assert_parse!("1")`: one byte, too short for the ledger to match against the goldens | `tests/test_parse.nim`, against the reference parser's tree |
| `doc_comment_before_comment_is_not_attached_to_following_*` (4) | the argument of a helper, `first_parsed_docstring` | `tests/test_parse.nim` |
| `doc_for_commented_definitions_is_not_included_in_next_*` (4) | `let` statements and `assert!(!...contains(...))` | `tests/test_docs.nim`, from the copy of `tests.rs` it already has |
| `empty_lines_work_with_*` (3), `can_format_big_list_without_stack_overflowing` | a `let` source changed by code (`src.replace('\\n', "\\r\\n")`, `repeat_n(...).join`) | `tests/test_format.nim` |
"""

nbNote("""
The inputs are not retyped. `tests/differential/leftovers/record.nim` takes the string
literals of each test's body from the reference checkout, in order, and writes them to
`tests/golden/leftovers/cases.jsonl`. The tests apply upstream's code to them: the same line
endings, the same 10,000 list items. The docs tests read the copy of `tests.rs` that
`tests/test_docs.nim` already uses.
""", nkNim, "Read, not retyped")

nbText: """
Two of the tests check something the port could easily get wrong. In the doc comment
tests, a `///` comment followed by a commented-out definition must not attach to the
next definition. In the big list test, a list of 10,000 items must not overflow the stack
of the formatter's document printer. The port passes both, as upstream does.

## What this changes for the port

- The ledger's next run should count these fourteen as replayed. The four commented-out
  tests are better left out of the count than marked as missing: that is the audit
  thread's call.
- The recorders now have a fallback for tests whose input is not in a macro. Record the
  string literals of the test's body, then replay them with upstream's code.

## Sources

- Upstream's tests, in the [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2), v1.19.2:
  `language-server/src/tests/action.rs` and `completion.rs`, `compiler-core/src/parse/tests.rs`,
  `compiler-core/src/docs/tests.rs`, `format/src/tests.rs`.
- The ledger: [The audit, part one](../final-audit-part-one/) and its data in
  [`docs/devlog/data/final_audit/`](https://github.com/pietroppeter/gleam-in-nim/tree/main/docs/devlog/data/final_audit).
"""

nbSave
