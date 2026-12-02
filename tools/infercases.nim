## The inputs of upstream's type checker tests, one escaped source per line, for the analysis
## oracle (tests/differential/analyse) and tools/infercheck.sh.
##
##   nim r tools/infercases.nim statements   the sources of `assert_infer!` and `assert_error!`
##   nim r tools/infercases.nim modules      the sources of `assert_module_infer!`,
##                                           `assert_module_error!`, `assert_warning!` and
##                                           `assert_no_warnings!` that need no other module
##
## Only cases whose source is a string literal are taken: a case that first defines other
## modules (a `code` argument before the source) needs a dependency, which the oracle does not
## load yet. Each source appears once, in the order of the Rust files.
import std/[json, os, osproc, sets, strutils]
import ./lexdump

proc harvest(macroName: string): JsonNode =
  let (output, code) = execCmdEx("nim r --hints:off --verbosity:0 " &
    quoteShell(currentSourcePath().parentDir / "harvest.nim") &
    " cases compiler-core/src/type_ --macro:" & macroName, options = {poUsePath})
  doAssert code == 0, output
  parseJson(output[output.find('[') .. ^1])

proc main() =
  let mode = if paramCount() == 1: paramStr(1) else: quit "usage: infercases statements|modules"
  let macros = case mode
    of "statements": @["assert_infer", "assert_error"]
    of "modules": @["assert_module_infer", "assert_module_error", "assert_warning", "assert_no_warnings"]
    else: quit "unknown mode: " & mode
  var seen: HashSet[string]
  for name in macros:
    for c in harvest(name):
      let first = c["args"][0]
      if not first.hasKey("string"): continue
      let source = first["string"].getStr
      if seen.containsOrIncl(source): continue
      echo escapeBytes(source)

main()
