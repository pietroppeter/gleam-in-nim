## port-of: compiler-cli/src/new/tests.rs
## port-status: verified
##
## Upstream's tests of `gleam new`, and the cases of `tests/golden/new/cases.jsonl`:
## the reference `gleam new` recorded by `tests/differential/new/record.py`
## (options, the answer to the question about an invalid name, files made
## first; then exit code, output, error and every file written). Each case is
## played here in process, in a fresh temporary directory.
import std/[algorithm, json, options, os, strutils, tables, unittest]
import gleam_in_nim/error
import gleam_in_nim/cli/new
import ./new_cases

suite "gleam new":
  test "upstream's snapshots: the modules of both templates":
    for temp in [tErlang, tJavaScript]:
      let tmp = tempDir()
      let creator = newCreator(NewOptions(projectRoot: tmp / "my_project", temp: temp,
                                          skipGithub: true), "1.0.0-gleam")
      creator.run()
      let label = if temp == tErlang: "default" else: "javascript"
      for (file, snap) in [("src/my_project.gleam", "src__my_project.gleam"),
                           ("test/my_project_test.gleam", "test__my_project_test.gleam")]:
        let want = readFile(snapshots / "new_with_" & label & "_template@" & snap & ".snap")
        let body = want.split("\n---\n", 1)[1]
        check readFile(tmp / "my_project" / file) == body
      removeDir(tmp)

  test "validate_name_format":
    for name in ["project", "project_name", "project2"]:
      validateName(name)
    for (names, reason) in [(@["Project", "PROJECT", "Project_Name"], ipnFormatNotLowercase),
                            (@["0project", "_project", "project-name"], ipnFormat)]:
      for name in names:
        try:
          validateName(name)
          check false
        except CompileFailure as failure:
          check failure.error.kind == ekInvalidProjectName
          check failure.error.vInvalidProjectName.reason == reason

  test "suggest_valid_names":
    check suggestValidName("gleam_", ipnGleamPrefix) == none(string)
    check suggestValidName("gleam_project", ipnGleamPrefix) == some("project")
    check suggestValidName("try", ipnErlangReservedWord) == some("try_app")
    check suggestValidName("erl_eval", ipnErlangStandardLibraryModule) == some("erl_eval_app")
    check suggestValidName("assert", ipnGleamReservedWord) == some("assert_app")
    check suggestValidName("gleam", ipnGleamReservedModule) == some("app_gleam")
    check suggestValidName("Project_Name", ipnFormatNotLowercase) == some("project_name")
    check suggestValidName("Pr0ject-n4me!", ipnFormat) == some("pr0ject_n4me_")
    check suggestValidName("Pr0ject--n4me!", ipnFormat) == some("pr0ject_n4me_")
    check suggestValidName("_pr0ject-name", ipnFormat) == none(string)

  test "suggested_project_name_updates_directory":
    let tmp = tempDir()
    let creator = newCreatorWithConfirmation(NewOptions(projectRoot: tmp / "gleam_testproject",
      temp: tErlang, skipGit: true, skipGithub: true), "1.0.0-gleam",
      proc (question: string): bool = true)
    check creator.projectName == "testproject"
    check creator.options.projectRoot == tmp / "testproject"
    creator.run()
    check dirExists(tmp / "testproject")
    check not dirExists(tmp / "gleam_testproject")
    removeDir(tmp)

  test "the reference's gleam new, case by case":
    var same = 0
    let cases = readCases()
    for c in cases:
      if replay(c): inc same
      else: echo "  DIFFERENT: ", c["label"].getStr
    echo "  new: ", same, " of ", cases.len, " cases identical"
    check same == cases.len
