## Records the string literals of upstream tests that the other recorders do
## not see (their inputs are `let` statements, a helper's argument or code), so
## the port's tests replay them without retyping: one JSON line per test, with
## `file`, `test` and `strings` (every string literal of the test's body, in
## order), in tests/golden/leftovers/cases.jsonl.
##
##   nim r tests/differential/leftovers/record.nim [--ref:PATH]

import std/[json, os, strutils]
import ../../../tools/[common, harvest]

const tests = {
  "compiler-core/src/parse/tests.rs": @[
    "bare_expression",
    "doc_comment_before_comment_is_not_attached_to_following_function",
    "doc_comment_before_comment_is_not_attached_to_following_type",
    "doc_comment_before_comment_is_not_attached_to_following_type_alias",
    "doc_comment_before_comment_is_not_attached_to_following_constant"],
  "format/src/tests.rs": @[
    "empty_lines_work_with_trailing_space",
    "empty_lines_work_with_eol_normalisation",
    "empty_lines_work_with_trailing_space_and_eol_normalisation",
    "can_format_big_list_without_stack_overflowing"]}

var arg = ""
for a in commandLineParams():
  if a.startsWith("--ref:"): arg = a[6 .. ^1]
let refDir = refDirFrom(arg)
var lines: seq[string]
for (file, names) in tests:
  let src = readFile(refDir / file)
  for name in names:
    let strings = stringLiterals(rustFunctionBody(src, name))
    lines.add $(%*{"file": file, "test": name, "strings": strings})
let output = currentSourcePath().parentDir / ".." / ".." / "golden" / "leftovers" / "cases.jsonl"
writeFile(output, lines.join("\n") & "\n")
echo lines.len, " tests recorded in ", output.relativePath(getCurrentDir())
