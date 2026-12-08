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

const golden = currentSourcePath().parentDir / "golden" / "new" / "cases.jsonl"
const snapshots = currentSourcePath().parentDir / "golden" / "new"

proc tempDir(): string =
  result = getTempDir() / "gleam-in-nim-new-" & $getCurrentProcessId()
  removeDir(result)
  createDir(result)

proc tree(root: string): OrderedTable[string, JsonNode] =
  ## As record.py's `tree`: directories end in "/", `.git` is listed, not walked.
  var entries: seq[(string, JsonNode)]
  proc walk(dir: string) =
    for kind, path in walkDir(dir):
      let rel = relativePath(path, root)
      if kind in {pcDir, pcLinkToDir}:
        entries.add (rel & "/", newJNull())
        if path.lastPathPart == ".git" and dirExists(path / "objects"): continue
        walk(path)
      else:
        entries.add (rel, newJString(readFile(path)))
  walk(root)
  entries.sort(proc (a, b: (string, JsonNode)): int = cmp(a[0], b[0]))
  for (k, v) in entries: result[k] = v

type Outcome = object
  exit: int
  stdout, stderr: string

proc play(record: JsonNode, tmp: string): Outcome =
  let o = record["options"]
  var options = NewOptions(projectRoot: o["root"].getStr, temp: tErlang,
    skipGit: o{"skip_git"}.getBool, skipGithub: o{"skip_github"}.getBool)
  if o.hasKey("name"): options.name = some(o["name"].getStr)
  if o.hasKey("template"):
    options.temp = if o["template"].getStr.toLowerAscii == "javascript": tJavaScript else: tErlang
  let answer = record["answer"].getStr
  var output = ""
  let confirm = proc (question: string): bool =
    output.add question & " [y/n]: "
    answer in ["y", "yes", "Y", "YES"]
  let previous = getCurrentDir()
  setCurrentDir(tmp / o{"cwd"}.getStr)
  try:
    let creator = newCreatorWithConfirmation(options, "1.19.2", confirm)
    creator.run()
    output.add creator.successMessage(options) & "\n"
    result = Outcome(exit: 0, stdout: output)
  except CompileFailure as failure:
    result = Outcome(exit: 1, stdout: output, stderr: failure.error.prettyString)
  finally:
    setCurrentDir(previous)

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
    var total = 0
    for line in lines(golden):
      let c = parseJson(line)
      inc total
      let tmp = tempDir()
      for m in c["made"]:
        let path = tmp / m[0].getStr
        if m[0].getStr.endsWith("/"): createDir(path)
        else:
          createDir(path.parentDir)
          writeFile(path, m[1].getStr)
      createDir(tmp / c["options"]{"cwd"}.getStr)
      let got = play(c, tmp)
      let files = tree(tmp)
      var want = initOrderedTable[string, JsonNode]()
      for k, v in c["files"]: want[k] = v
      # The version in the CI workflow is the compiler's: the reference is 1.19.2 too.
      let ok = got.exit == c["exit"].getInt and
        got.stdout.replace(tmp, "$TMP") == c["stdout"].getStr and
        got.stderr.replace(tmp, "$TMP") == c["stderr"].getStr and files == want
      if ok: inc same
      else:
        echo "  DIFFERENT: ", c["label"].getStr
        if got.stdout.replace(tmp, "$TMP") != c["stdout"].getStr:
          echo "    stdout: ", got.stdout.escape, "\n    want:   ", c["stdout"].getStr.escape
        if got.stderr.replace(tmp, "$TMP") != c["stderr"].getStr:
          echo "    stderr: ", got.stderr.escape, "\n    want:   ", c["stderr"].getStr.escape
        if files != want:
          for k, v in want:
            if k notin files or files[k] != v: echo "    file differs or missing: ", k
          for k, _ in files:
            if k notin want: echo "    file not expected: ", k
      removeDir(tmp)
    echo "  new: ", same, " of ", total, " cases identical"
    check same == total
