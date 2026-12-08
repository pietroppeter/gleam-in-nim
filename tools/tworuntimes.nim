## The port's two code generators on the same programs, for the side quest
## "One typed tree, two runtimes" (docs/devlog/two_runtimes.nim).
##
##   nim r tools/tworuntimes.nim cases PROGRAMS_DIR > CASES
##       one case per `.gleam` file, in the oracles' format
##   nim r tools/tworuntimes.nim write CASES ERLANG_ORACLE JS_ORACLE OUT_DIR
##       read the typed trees the oracles print (tests/differential/erlang and
##       tests/differential/javascript) and write, for each program, the
##       port's Erlang (`OUT_DIR/NAME/my@mod.erl`, and its abstract format
##       `my@mod.abstr`) and JavaScript (`OUT_DIR/NAME/my/mod.mjs`), and
##       count those identical to what the oracles printed
##   nim r tools/tworuntimes.nim trees ORACLE
##       print an oracle's output with only the typed trees, for the post
##
## tools/tworuntimes.sh runs it all and then the programs.
import std/[algorithm, os, strutils, tables]
import gleam_in_nim/javascript
import erlgencheck, jsgencheck, lexdump

when isMainModule:
  let args = commandLineParams()
  if args.len == 2 and args[0] == "cases":
    var files: seq[string]
    for path in walkFiles(args[1] / "*.gleam"): files.add path
    for path in files.sorted:
      echo escapeBytes(path.splitFile.name) & "\t" & escapeBytes(readFile(path))
  elif args.len == 5 and args[0] == "write":
    let sources = readSources(args[1])
    var sameErlang, sameJs = 0
    for c in readOracle(args[2]):
      if not c.ok: quit "ERROR " & c.name & ": the Erlang oracle could not compile it", 1
      let generated = generate(c, sources[c.name])
      if differences(c, generated).len == 0: inc sameErlang
      let dir = args[4] / c.name
      createDir(dir / "my")
      # Every program is the module `my/mod`: `my@mod.erl` for Erlang, and its
      # abstract format, the bytes `gleam build` gives the Erlang compiler.
      writeFile(dir / "my@mod.erl", generated.erlang)
      writeFile(dir / "my@mod.abstr", parseHexStr(generated.abstr.replace("\n", "")))
    for c in readJsOracle(args[3]):
      if not c.ok: quit "ERROR " & c.name & ": the JavaScript oracle could not compile it", 1
      if generateJs(c, sources[c.name]) == c.javascript: inc sameJs
      # No standard library here, as in a project that does not depend on it.
      writeFile(args[4] / c.name / "my" / "mod.mjs", generateJs(c, sources[c.name], spMissing))
    echo "write: ", sources.len, " programs; the same as upstream's generators: ",
      sameErlang, " in Erlang, ", sameJs, " in JavaScript"
  elif args.len == 2 and args[0] == "trees":
    var keep = true
    for line in lines(args[1]):
      if line.startsWith("-- "): keep = line == "-- module"
      if line.startsWith("== ") or line == "ok" or line == "failed": keep = true
      if keep: echo line
  else:
    quit "usage: tworuntimes cases PROGRAMS_DIR | write CASES ERLANG_ORACLE JS_ORACLE OUT_DIR", 1
