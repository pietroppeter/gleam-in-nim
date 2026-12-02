## How tidy is real Gleam? Runs the port's formatter over every .gleam file of
## the corpus and writes tidy.json next to this file: per repository, how many
## files `gleam format` would leave alone, and for the others what kind of
## change it makes, hunk by hunk.
##
##   nim r tools/corpus.nim fetch
##   nim r -d:release docs/devlog/data/how_tidy_is_gleam/count.nim
##
## A hunk is one block of `diff -U0` between the file and its formatted text.
## It is put in the first class that fits:
##   trailing   only spaces at the end of lines differ
##   blank      only empty lines were added or removed
##   indent     the same lines, indented differently
##   breaks     the same text, split over lines differently
##   other      something else changed (a comma, brackets, a comment moved...)

import std/[algorithm, json, os, osproc, strutils, tables]
import gleam_in_nim/format
import gleam_in_nim/parse/error as parse_error

const here = currentSourcePath().parentDir
const root = here.parentDir.parentDir.parentDir.parentDir
const cache = root / ".corpus-cache"

type Classes = OrderedTable[string, int]

proc squeeze(lines: seq[string]): string =
  for line in lines:
    for c in line:
      if c notin Whitespace: result.add c

proc classify(removed, added: seq[string]): string =
  proc stripEnds(xs: seq[string]): seq[string] =
    for x in xs: result.add x.strip(leading = false)
  proc nonEmpty(xs: seq[string]): seq[string] =
    for x in xs:
      if x.strip.len > 0: result.add x
  proc stripAll(xs: seq[string]): seq[string] =
    for x in xs: result.add x.strip
  if removed.len == added.len and removed.stripEnds == added.stripEnds: "trailing"
  elif removed.nonEmpty.len == 0 and added.nonEmpty.len == 0: "blank"
  elif removed.nonEmpty.stripAll == added.nonEmpty.stripAll: "indent"
  elif removed.squeeze == added.squeeze: "breaks"
  else: "other"

proc hunks(before, after: string, classes: var Classes): int =
  let a = getTempDir() / "tidy_before.gleam"
  let b = getTempDir() / "tidy_after.gleam"
  writeFile(a, before)
  writeFile(b, after)
  let (output, _) = execCmdEx("diff -U0 " & quoteShell(a) & " " & quoteShell(b))
  var removed, added: seq[string]
  var open = false
  template flush() =
    if open:
      let c = classify(removed, added)
      classes[c] = classes.getOrDefault(c) + 1
      inc result
    removed.setLen 0
    added.setLen 0
  for line in output.splitLines:
    if line.startsWith("@@"):
      flush()
      open = true
    elif line.startsWith("---") or line.startsWith("+++"): discard
    elif line.startsWith("-"): removed.add line[1 .. ^1]
    elif line.startsWith("+"): added.add line[1 .. ^1]
  flush()

proc main() =
  var repos = newJArray()
  var total = initOrderedTable[string, int]()
  for c in ["trailing", "blank", "indent", "breaks", "other"]: total[c] = 0
  var files, tidy, refused = 0
  var untidyFiles = newJArray()
  var refusedFiles = newJArray()
  var dirs: seq[string]
  for kind, dir in walkDir(cache):
    if kind == pcDir: dirs.add dir
  dirs.sort
  for dir in dirs:
    var rFiles, rTidy, rRefused, rLines = 0
    var classes = initOrderedTable[string, int]()
    for c in ["trailing", "blank", "indent", "breaks", "other"]: classes[c] = 0
    for path in walkDirRec(dir):
      if not path.endsWith(".gleam") or "/build/" in path or "/.git/" in path: continue
      let source = readFile(path)
      inc rFiles
      rLines += source.countLines
      var output = ""
      let rel = path.relativePath(cache)
      let formatted = pretty(output, source)
      if not formatted.isOk:
        inc rRefused
        refusedFiles.add %*{"file": rel, "kind": ($formatted.error.error.kind)[2 .. ^1]}
      elif output == source:
        inc rTidy
      else:
        let n = hunks(source, output, classes)
        untidyFiles.add %*{"file": rel, "lines": source.countLines, "hunks": n}
    files += rFiles
    tidy += rTidy
    refused += rRefused
    for c, n in classes: total[c] += n
    var cls = newJObject()
    for c, n in classes: cls[c] = %n
    repos.add %*{"repo": dir.extractFilename.replace("__", "/"), "files": rFiles,
                 "lines": rLines, "tidy": rTidy, "refused": rRefused, "hunks": cls}
  var tot = newJObject()
  for c, n in total: tot[c] = %n
  let data = %*{"date": "2026-12-02", "files": files, "tidy": tidy, "refused": refused,
                "hunks": tot, "repos": repos, "untidy_files": untidyFiles,
                "refused_files": refusedFiles}
  writeFile(here / "tidy.json", data.pretty & "\n")
  echo files, " files, ", tidy, " tidy, ", refused, " refused, hunks ", tot

main()
