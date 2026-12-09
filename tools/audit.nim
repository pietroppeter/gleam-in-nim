## The ledger of upstream's tests, for the final audit: every `#[test]` function of the
## reference checkout, and whether a replay of the port reads it.
##
##   GLEAM_AUDIT_LOG=build/audit.log nim r -d:release tests/all.nim     (and the Smoke-only tests)
##   nim r tools/audit.nim build/audit.log [OUT.json] [--evidence:DIR ...]
##
## `--evidence:DIR` adds the case lists of a comparison tool that passed (for example
## `build/erlang` after `tools/erlgen.sh`), read like the goldens.
##
## A test counts as replayed when
## - a replay read its snapshot or its `assert_*!` calls (`tools/snapshots.nim` and
##   `tools/harvest.nim` note them in `$GLEAM_AUDIT_LOG`), or
## - one of its Gleam sources (a string argument of its `assert_*!` calls, or the `SOURCE CODE`
##   of its snapshot) is an input recorded in the port's goldens, or
## - its name is a test's name in the test file of the port that ports its Rust file
##   (`## port-of:`; `block byteIndexTest:` counts for `byte_index`), or
## - its name is the name of a unit test of the port (`test \"name\":`), or in the port's goldens (`tests/golden/`, `tests/data/`), the outputs recorded
##   from the reference by patched copies of upstream's tests: a `"test"` or `"name"` field, the
##   first field of a line, a file or folder name.
## Reading is not passing: the tests that read them must pass too (they do when `tests/all`
## does). A test that nothing reads is certainly not replayed; that list is the useful part.
import std/[os, strutils, json, tables, sets, algorithm, re]
import common, harvest, snapshots
from lexdump import unescapeBytes

type
  UpTest = object
    file, name: string
    windows: bool   ## `#[cfg(windows)]`: upstream runs it on Windows only
  FileRow = object
    file: string
    tests: seq[string]
    replayed: seq[string]
    missing: seq[string]
    windows: seq[string]
    repository: seq[string]

const repositoryChecks = [
  ## Upstream tests of Gleam's own repository, not of the compiler: they read its `deny.toml`,
  ## its `licences/` folder and the SPDX header of every file it holds. The port has no Cargo
  ## dependencies to licence, and its own files say where they come from with `## port-of:`
  ## headers (tools/portmap.nim), so there is nothing of these to replay.
  ("compiler-core/src/tests.rs", "licence_files_exist_in_repo"),
  ("compiler-core/src/tests.rs", "rust_advisories_ignore_deadlines"),
  ("compiler-core/src/tests.rs", "all_files_have_copyright_notice")]

proc upstreamTests(refDir: string): seq[UpTest] =
  ## Every `#[test]` function, by file. Attributes between `#[test]` and `fn` are skipped.
  for path in walkDirRec(refDir, relative = true):
    let p = path.unixPath
    if not p.endsWith(".rs") or p.startsWith("target/") or "/target/" in p: continue
    let src = readFile(refDir / path)
    if "#[test]" notin src: continue
    # Block comments that start a line (`/* TODO ... */`) hide tests that
    # never run; a `/*` elsewhere may be inside a string, so only these count.
    var comments: seq[(int, int)]
    var c = 0
    while true:
      let b = src.find(re"(?m)^[ \t]*/\*", c)
      if b < 0: break
      let e = src.find("*/", b + 2)
      if e < 0: break
      comments.add (b, e)
      c = e + 2
    proc commented(at: int): bool =
      for (b, e) in comments:
        if at > b and at < e: return true
    var i = 0
    while true:
      i = src.find("#[test]", i)
      if i < 0: break
      if commented(i):
        i += 7
        continue
      let f = src.find(re"\bfn\s+([$A-Za-z0-9_]+)", i + 7)
      if f < 0: break
      if src[f + 2 .. ^1].strip(trailing = false).startsWith("$"):
        i = f + 2   # a test inside `macro_rules!`: counted at each use, below
        continue
      var j = f + 2
      while src[j] in Whitespace: inc j
      var k = j
      while k < src.len and src[k] in IdentChars: inc k
      # the attributes around `#[test]`, up to the `fn`
      let before = src[max(0, i - 80) ..< i]
      let attrs = before[(before.rfind('\n', before.len - 2) + 1) .. ^1] & src[i ..< f]
      let windows = "cfg(windows)" in attrs or "target_os = \"windows\"" in attrs or
        "cfg(windows)" in before.splitLines[^2 .. ^1].join("\n")
      result.add UpTest(file: p, name: src[j ..< k], windows: windows)
      i = k
    # macros that write a test: each use `name!(test_name, ...)` is one test
    var m = 0
    while true:
      m = src.find("macro_rules!", m)
      if m < 0: break
      var a = m + "macro_rules!".len
      while src[a] in Whitespace: inc a
      var b = a
      while src[b] in IdentChars: inc b
      let macroName = src[a ..< b]
      let stop = src.find("\n}\n", b)
      let body = if stop < 0: src[b .. ^1] else: src[b .. stop]
      m = b
      if "#[test]" notin body: continue
      for use in src.findAll(re("(?m)^\\s*" & macroName & "!\\(\\s*[A-Za-z0-9_]+")):
        let name = use[use.find('(') + 1 .. ^1].strip
        result.add UpTest(file: p, name: name)

proc lastName(s: string): string =
  ## "tests:2121 some_test" -> "some_test"; "tests::action::x" -> "x"; "a:b:c" -> "c".
  result = s.strip
  if ' ' in result and ':' notin result: return result.replace(' ', '_')
  let sp = result.rfind({' ', '\t'})
  if sp >= 0: result = result[sp + 1 .. ^1]
  let c = result.rfind(':')
  if c >= 0: result = result[c + 1 .. ^1]

proc addNames(names: var HashSet[string], node: JsonNode) =
  case node.kind
  of JObject:
    for k, v in node:
      if k in ["test", "name"] and v.kind == JString: names.incl lastName(v.getStr)
      else: names.addNames(v)
  of JArray:
    for v in node: names.addNames(v)
  else: discard

proc snakeCase(s: string): string =
  ## `byteIndexTest` -> `byte_index_test`; `compile please` -> `compile_please`.
  for i, c in s:
    if c in {'A'..'Z'}:
      if i > 0 and result.len > 0 and result[^1] != '_': result.add '_'
      result.add c.toLowerAscii
    elif c in {' ', '-'}: result.add '_'
    else: result.add c

proc portedTestNames(): Table[string, HashSet[string]] =
  ## The names of the tests in each test file of the port that ports a Rust file
  ## (`## port-of:` or `## port-part-of:`): `block x:`, `test "x":`, `proc x`,
  ## `template x`, in snake case, with and without a `_test` at the end.
  for path in walkDirRec(repoDir / "tests", relative = true):
    if not path.endsWith(".nim"): continue
    let src = readFile(repoDir / "tests" / path)
    var files: seq[string]
    for line in src.splitLines:
      for mark in ["## port-of: ", "## port-part-of: "]:
        if line.startsWith(mark): files.add line[mark.len .. ^1].strip
    if files.len == 0: continue
    var names = initHashSet[string]()
    for m in src.findAll(re"""\b(block|proc|template|func)\s+[A-Za-z0-9_]+|\btest\s+"[A-Za-z0-9_: ]+""""):
      var name = m.split(Whitespace, maxsplit = 1)[1].strip(chars = {'"', ' ', ':'})
      name = snakeCase(lastName(name))
      names.incl name
      if name.endsWith("_test"): names.incl name[0 ..< name.len - 5]
    # names in a table of cases: `("invalid_module_name", "/src/One.gleam")`
    for m in src.findAll(re"""\("[a-z0-9_]+"[,)]"""):
      names.incl m[2 ..< m.len - 2]
    for f in files:
      result.mgetOrPut(f, initHashSet[string]()).incl names

proc goldenNames(extra: seq[string]): HashSet[string] =
  # the names of the port's own unit tests, `test "name":`, when they are upstream's names
  for path in walkDirRec(repoDir / "tests", relative = true):
    if path.endsWith(".nim"):
      # spaces stand for underscores: `test "compile please":` is `compile_please`
      for m in readFile(repoDir / "tests" / path).findAll(re"""\btest\s+"[A-Za-z0-9_: ]+""""):
        result.incl lastName(m[m.find('"') + 1 ..< m.len - 1].strip.replace(' ', '_'))
  for top in @[repoDir / "tests/golden", repoDir / "tests/data"] & extra:
    for path in walkDirRec(top, yieldFilter = {pcFile, pcDir}, relative = true):
      for part in path.unixPath.split('/'):
        let stem = part.changeFileExt("")
        result.incl stem
        result.incl stem.rsplit("__", maxsplit = 1)[^1]
      let full = top / path
      if not fileExists(full) or getFileSize(full) > 50_000_000: continue
      let ext = path.splitFile.ext
      if ext in [".jsonl", ".json"]:
        for line in lines(full):
          if line.len == 0 or line[0] notin {'{', '['}: continue
          try: result.addNames(parseJson(line))
          except CatchableError: discard
        if ext == ".json":
          try: result.addNames(parseFile(full))
          except CatchableError: discard
      elif ext in [".txt", ".expected", ""]:
        for line in lines(full):
          # a name is the first field, or a later one written `group:name`
          let fields = line.split('\t', maxsplit = 3)
          for n, field in fields:
            if n == 3: break
            if field.len > 0 and field.len < 200 and ' ' notin field and
                (n == 0 or ':' in field):
              result.incl lastName(field)

proc addStrings(strs: var HashSet[string], node: JsonNode) =
  case node.kind
  of JString:
    if node.getStr.len >= 3: strs.incl node.getStr.strip
  of JObject:
    for _, v in node: strs.addStrings(v)
  of JArray:
    for v in node: strs.addStrings(v)
  else: discard

proc goldenStrings(extra: seq[string]): HashSet[string] =
  ## Every recorded input of the goldens, stripped: the tab-separated fields of a line
  ## (unescaped), the string values of JSON, and whole small files.
  for top in @[repoDir / "tests/golden", repoDir / "tests/data"] & extra:
    for path in walkDirRec(top, relative = true):
      let full = top / path
      if getFileSize(full) > 50_000_000: continue
      let content = readFile(full)
      if content.len < 20_000: result.incl content.strip
      for line in content.splitLines:
        if line.len == 0: continue
        if line[0] in {'{', '['}:
          try:
            result.addStrings(parseJson(line))
            continue
          except CatchableError: discard
        for field in line.split('\t'):
          if field.len >= 3:
            result.incl field.strip
            if "\\x" in field:
              try: result.incl unescapeBytes(field).strip
              except ValueError: discard

proc upstreamSources(refDir: string, files: HashSet[string]): Table[(string, string), seq[string]] =
  ## The Gleam sources of each test: string arguments of its macro calls, and the
  ## `SOURCE CODE` of its snapshots.
  for file in files:
    for c in harvestSource(readFile(refDir / file), file):
      for a in c.args:
        if a.kind == akString and a.text.strip.len >= 3:
          result.mgetOrPut((file, c.test), @[]).add a.text.strip
  for path in snapPaths(refDir):
    let snap = parseSnap(readFile(refDir / path), path)
    let src = snap.section("SOURCE CODE").strip
    if src.len > 0 and snap.source in files:
      result.mgetOrPut((snap.source, snap.name), @[]).add src
      result.mgetOrPut((snap.source, "test_" & snap.name), @[]).add src

proc main() =
  var args, extra: seq[string]
  for a in commandLineParams():
    if a.startsWith("--evidence:"): extra.add a["--evidence:".len .. ^1].absolutePath
    else: args.add a
  if args.len < 1: quit "usage: audit LOG [OUT.json]", 2
  let refDir = refDirFrom("")
  var read = initHashSet[(string, string)]()   # (file, name) from the log
  var readAnyFile = initHashSet[string]()      # names noted without a file
  for line in lines(args[0]):
    let parts = line.split('\t')
    if parts.len < 3: continue
    var name = parts[2]
    if parts[0] == "snap":
      # insta: `test_` dropped, `-2` for a second snapshot of one test
      let dash = name.rfind('-')
      if dash > 0 and name[dash + 1 .. ^1].allCharsInSet(Digits): name = name[0 ..< dash]
    if parts[1].len > 0: read.incl (parts[1].unixPath, name) else: readAnyFile.incl name
  let golden = goldenNames(extra)
  let strs = goldenStrings(extra)
  var rows = initOrderedTable[string, FileRow]()
  let tests = upstreamTests(refDir)
  var testFiles = initHashSet[string]()
  for t in tests: testFiles.incl t.file
  let sources = upstreamSources(refDir, testFiles)
  let ported = portedTestNames()
  for t in tests:
    let short = if t.name.startsWith("test_"): t.name[5 .. ^1] else: t.name
    let own = ported.getOrDefault(t.file)
    var hit = (t.file, t.name) in read or (t.file, short) in read or
      t.name in readAnyFile or t.name in golden or short in golden or
      t.name in own or short in own
    if not hit:
      for src in sources.getOrDefault((t.file, t.name)):
        if src in strs: (hit = true; break)
    if t.file notin rows: rows[t.file] = FileRow(file: t.file)
    rows[t.file].tests.add t.name
    if hit: rows[t.file].replayed.add t.name
    elif t.windows: rows[t.file].windows.add t.name
    elif (t.file, t.name) in repositoryChecks: rows[t.file].repository.add t.name
    else: rows[t.file].missing.add t.name
  var files: seq[FileRow]
  for r in rows.values: files.add r
  files.sort(proc (a, b: FileRow): int = cmp(a.file, b.file))
  var total, replayed = 0
  var byCrate = initOrderedTable[string, (int, int)]()
  for r in files:
    total += r.tests.len
    replayed += r.replayed.len
    let crate = r.file.split('/')[0]
    var c = byCrate.getOrDefault(crate)
    byCrate[crate] = (c[0] + r.tests.len, c[1] + r.replayed.len)
  var windowsOnly = 0
  var repositoryOnly = 0
  for r in files:
    windowsOnly += r.windows.len
    repositoryOnly += r.repository.len
  var res = %*{"pin": pinOf(refDir), "tests": total, "replayed": replayed, "windows": windowsOnly,
               "repository": repositoryOnly, "crates": newJObject(), "files": newJArray()}
  for crate, c in byCrate: res["crates"][crate] = %*{"tests": c[0], "replayed": c[1]}
  for r in files:
    res["files"].add %*{"file": r.file, "tests": r.tests.len, "replayed": r.replayed.len,
                        "missing": r.missing, "windows": r.windows, "repository": r.repository}
  for crate, c in byCrate:
    echo crate.alignLeft(24), ($c[1]).align(6), " of ", ($c[0]).align(5)
  if args.len > 1:
    writeFile(args[1], res.pretty & "\n")
    echo "wrote ", args[1]
  echo replayed, " of ", total, " upstream tests read by a replay of the port; ", windowsOnly,
    " more run on Windows only, ", repositoryOnly, " check Gleam's own repository"

main()
