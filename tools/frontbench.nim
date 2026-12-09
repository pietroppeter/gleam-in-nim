## frontbench: how long the port's front end (lexer and parser) takes on the corpus, and
## what it makes of it.
##
##   nim r -d:release tools/frontbench.nim [--runs:N] [--fast:N] [--digest] [--out:FILE]
##
## Reads every `.gleam` source of `.corpus-cache` (outside `build/` folders, so each package
## is read once), then times, over all of them, the lexer alone (every token) and the
## parser (`parseModule`, which runs its own lexer). Each is run N times (default 5) and
## the fastest run is kept: on a busy machine the fastest is the least disturbed.
## `--digest` also prints a hash of every token and tree, the way `parsedump` writes them:
## a change meant to make the front end faster must leave it unchanged.
## The step *perf-front-end* of the performance phase made it.
import std/[algorithm, hashes, json, monotimes, os, strutils, times, unicode]
import gleam_in_nim/[parse, rust_debug]
import gleam_in_nim/parse/lexer

proc sources(fast: int): seq[string] =
  let root = currentSourcePath().parentDir.parentDir / ".corpus-cache"
  var paths: seq[string]
  for path in walkDirRec(root):
    if path.endsWith(".gleam") and "/build/" notin path:
      paths.add path
  paths.sort
  for i, path in paths:
    if (i * fast) mod 100 >= fast: continue
    let source = readFile(path)
    if validateUtf8(source) == -1:
      result.add source

proc lexAll(sources: seq[string]): int =
  for source in sources:
    var lexer = makeTokenizer(source)
    for item in lexer:
      inc result
      if not item.isOk: break  # some errors repeat forever; the parser stops at the first

proc parseAll(sources: seq[string]): int =
  for source in sources:
    var warnings: ParserWarnings
    if parseModule(source, warnings).isOk: inc result

proc digest(sources: seq[string]): Hash =
  var h: Hash = 0
  for source in sources:
    var lexer = makeTokenizer(source)
    for item in lexer:
      h = h !& hash(debugRepr(item))
      if not item.isOk: break
    var warnings: ParserWarnings
    let parsed = parseModule(source, warnings)
    h = h !& hash(if parsed.isOk: debugRepr(parsed.value) else: debugRepr(parsed.error))
    for warning in warnings.deprecatedSyntax:
      h = h !& hash(debugRepr(warning))
    for location in warnings.detachedDocComments:
      h = h !& hash(debugRepr(location))
  !$h

template best(runs: int, body: untyped): float =
  var fastest = Inf
  for _ in 1 .. runs:
    let start = getMonoTime()
    body
    fastest = min(fastest, (getMonoTime() - start).inNanoseconds.float / 1e9)
  fastest

proc main() =
  var runs = 5
  var fast = 100
  var withDigest = false
  var outFile = ""
  for arg in commandLineParams():
    if arg.startsWith("--runs:"): runs = parseInt(arg[7 .. ^1])
    elif arg.startsWith("--fast:"): fast = parseInt(arg[7 .. ^1])
    elif arg == "--digest": withDigest = true
    elif arg.startsWith("--out:"): outFile = arg[6 .. ^1]
    else: quit "usage: frontbench [--runs:N] [--fast:N] [--digest] [--out:FILE]"
  let all = sources(fast)
  var bytes = 0
  for source in all: bytes += source.len
  echo "sources: ", all.len, " (", bytes div 1024, " KiB)"
  var tokens, parsed: int
  let lexTime = best(runs): tokens = lexAll(all)
  echo "lexer:  ", tokens, " tokens in ", lexTime.formatFloat(ffDecimal, 3), "s"
  let parseTime = best(runs): parsed = parseAll(all)
  echo "parser: ", parsed, " modules parsed in ", parseTime.formatFloat(ffDecimal, 3), "s"
  var result = %*{"sources": all.len, "bytes": bytes, "tokens": tokens, "parsed": parsed,
                  "lexer": lexTime, "parser": parseTime}
  if withDigest:
    let d = digest(all)
    echo "digest: ", d
    result["digest"] = %d
  if outFile.len > 0:
    writeFile(outFile, result.pretty & "\n")

when isMainModule:
  main()
