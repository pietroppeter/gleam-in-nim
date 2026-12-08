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
  proc templateSnapshots(temp: Template) =
    # upstream's snapshots of the modules of a template
    let label = if temp == tErlang: "default" else: "javascript"
    let tmp = tempDir()
    let creator = newCreator(NewOptions(projectRoot: tmp / "my_project", temp: temp,
                                        skipGithub: true), "1.0.0-gleam")
    creator.run()
    for (file, snap) in [("src/my_project.gleam", "src__my_project.gleam"),
                         ("test/my_project_test.gleam", "test__my_project_test.gleam")]:
      let want = readFile(snapshots / "new_with_" & label & "_template@" & snap & ".snap")
      let body = want.split("\n---\n", 1)[1]
      check readFile(tmp / "my_project" / file) == body
    removeDir(tmp)

  test "new_with_default_template": templateSnapshots(tErlang)
  test "new_with_javascript_template": templateSnapshots(tJavaScript)

  proc options(path: string, skipGit, skipGithub: bool, name = none(string)): NewOptions =
    NewOptions(projectRoot: path, temp: tErlang, name: name, skipGit: skipGit,
               skipGithub: skipGithub)

  proc fails(options: NewOptions): bool =
    try:
      discard newCreator(options, "1.0.0-gleam")
      false
    except CompileFailure:
      true

  test "new_with_skip_git":
    let tmp = tempDir()
    let path = tmp / "my_project"
    newCreator(options(path, true, false), "1.0.0-gleam").run()
    check not dirExists(path / ".git")
    check not dirExists(path / ".github")
    removeDir(tmp)

  test "new_with_skip_github":
    let tmp = tempDir()
    let path = tmp / "my_project"
    newCreator(options(path, false, true), "1.0.0-gleam").run()
    check dirExists(path / ".git")
    check not dirExists(path / ".github")
    check not fileExists(path / ".github/workflows/test.yml")
    removeDir(tmp)

  test "new_with_skip_git_and_github":
    let tmp = tempDir()
    let path = tmp / "my_project"
    newCreator(options(path, true, true), "1.0.0-gleam").run()
    check not dirExists(path / ".git")
    check not dirExists(path / ".github")
    check not fileExists(path / ".github/workflows/test.yml")
    removeDir(tmp)

  test "invalid_path":
    let tmp = tempDir()
    check fails(options(tmp / "-------", false, false))
    removeDir(tmp)

  test "invalid_name":
    let tmp = tempDir()
    check fails(options(tmp / "projec", false, false, some("-")))
    removeDir(tmp)

  test "existing_directory_no_files":
    let tmp = tempDir()
    let path = tmp / "my_project"
    createDir(path)
    newCreator(options(path, true, true), "1.0.0-gleam").run()
    check fileExists(path / "README.md")
    removeDir(tmp)

  test "existing_directory_with_one_existing_file":
    let tmp = tempDir()
    let path = tmp / "my_project"
    createDir(path)
    writeFile(path / "README.md", "")
    writeFile(path / "my_project.gleam", "")
    check fails(options(path, true, true))
    removeDir(tmp)

  test "existing_directory_with_non_generated_file":
    let tmp = tempDir()
    let path = tmp / "my_project"
    createDir(path)
    writeFile(path / "some_fake_thing_that_is_not_generated.md", "")
    newCreator(options(path, true, true), "1.0.0-gleam").run()
    check fileExists(path / "README.md")
    check fileExists(path / "some_fake_thing_that_is_not_generated.md")
    removeDir(tmp)

  test "conflict_with_existing_files":
    let tmp = tempDir()
    let path = tmp / "my_project"
    createDir(path)
    writeFile(path / "README.md", "")
    var error: Error
    try:
      discard newCreator(options(path, true, true), "1.0.0-gleam")
    except CompileFailure as e:
      error = e.error
    check error.kind == ekOutputFilesAlreadyExist
    check error.vOutputFilesAlreadyExist == @[path / "README.md"]
    removeDir(tmp)

  test "skip_existing_git_files_when_skip_git_is_true":
    let tmp = tempDir()
    let path = tmp / "my_project"
    createDir(path)
    writeFile(path / ".gitignore", "")
    newCreator(options(path, true, true), "1.0.0-gleam").run()
    check fileExists(path / "README.md")
    check fileExists(path / ".gitignore")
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
