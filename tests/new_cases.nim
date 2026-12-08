## The cases of `tests/golden/new/cases.jsonl` (the reference `gleam new`,
## recorded by `tests/differential/new/record.py`) and how to play one in
## process: used by tests/test_new.nim and by the post *gleam new and gleam fix*.
import std/[algorithm, json, options, os, strutils, tables]
import gleam_in_nim/error
import gleam_in_nim/cli/new

const golden* = currentSourcePath().parentDir / "golden" / "new" / "cases.jsonl"
const snapshots* = currentSourcePath().parentDir / "golden" / "new"

proc tempDir*(): string =
  result = getTempDir() / "gleam-in-nim-new-" & $getCurrentProcessId()
  removeDir(result)
  createDir(result)

proc tree*(root: string): OrderedTable[string, JsonNode] =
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

type Outcome* = object
  exit*: int
  stdout*, stderr*: string

proc play*(record: JsonNode, tmp: string): Outcome =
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

proc replay*(c: JsonNode): bool =
  ## Plays a recorded case in a fresh directory: true when the exit code, the
  ## output, the error and every file are the reference's.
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
  result = got.exit == c["exit"].getInt and
    got.stdout.replace(tmp, "$TMP") == c["stdout"].getStr and
    got.stderr.replace(tmp, "$TMP") == c["stderr"].getStr and files == want
  removeDir(tmp)

proc readCases*(): seq[JsonNode] =
  for line in lines(golden): result.add parseJson(line)
