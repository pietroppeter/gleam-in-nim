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
  FileRow = object
    file: string
    tests: seq[string]
    replayed: seq[string]
    missing: seq[string]

proc upstreamTests(refDir: string): seq[UpTest] =
  ## Every `#[test]` function, by file. Attributes between `#[test]` and `fn` are skipped.
  for path in walkDirRec(refDir, relative = true):
    let p = path.unixPath
    if not p.endsWith(".rs") or p.startsWith("target/") or "/target/" in p: continue
    let src = readFile(refDir / path)
    if "#[test]" notin src: continue
    var i = 0
    while true:
      i = src.find("#[test]", i)
      if i < 0: break
      let f = src.find(re"\bfn\s+([A-Za-z0-9_]+)", i + 7)
      if f < 0: break
      var j = f + 2
      while src[j] in Whitespace: inc j
      var k = j
      while k < src.len and src[k] in IdentChars: inc k
      result.add UpTest(file: p, name: src[j ..< k])
      i = k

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
          let first = line.split('\t', maxsplit = 1)[0]
          if first.len > 0 and first.len < 200 and ' ' notin first: result.incl lastName(first)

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
  for t in tests:
    let short = if t.name.startsWith("test_"): t.name[5 .. ^1] else: t.name
    var hit = (t.file, t.name) in read or (t.file, short) in read or
      t.name in readAnyFile or t.name in golden or short in golden
    if not hit:
      for src in sources.getOrDefault((t.file, t.name)):
        if src in strs: (hit = true; break)
    if t.file notin rows: rows[t.file] = FileRow(file: t.file)
    rows[t.file].tests.add t.name
    if hit: rows[t.file].replayed.add t.name else: rows[t.file].missing.add t.name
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
  var res = %*{"pin": pinOf(refDir), "tests": total, "replayed": replayed,
               "crates": newJObject(), "files": newJArray()}
  for crate, c in byCrate: res["crates"][crate] = %*{"tests": c[0], "replayed": c[1]}
  for r in files:
    res["files"].add %*{"file": r.file, "tests": r.tests.len, "replayed": r.replayed.len,
                        "missing": r.missing}
  for crate, c in byCrate:
    echo crate.alignLeft(24), ($c[1]).align(6), " of ", ($c[0]).align(5)
  if args.len > 1:
    writeFile(args[1], res.pretty & "\n")
    echo "wrote ", args[1]
  echo replayed, " of ", total, " upstream tests read by a replay of the port"

main()
