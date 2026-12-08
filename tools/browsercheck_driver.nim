## browsercheck_driver: compiles packages through the compiler in the browser and
## writes everything it answers to one text file. The same source builds with
## the C backend and with the JavaScript one; `tools/browsercheck.nim` builds
## and runs both and compares the files.
##
##   browsercheck_driver INPUT.json LIBRARY.json OUTPUT.txt
##
## INPUT is a list of cases `{"id": ..., "via": "wasm" | "playground",
## "modules": [[name, code], ...]}`. A `wasm` case goes through upstream's API
## (`src/gleam_in_nim/wasm.nim`), a `playground` case through
## `tools/playground.nim`, against the library of LIBRARY.json.
import std/[json, options]
import ../src/gleam_in_nim/[build, wasm]
import ./playground

when defined(js):
  proc readFileJs(path: cstring): cstring {.importjs: "require('fs').readFileSync(#, 'utf8')".}
  proc writeFileJs(path, content: cstring) {.importjs: "require('fs').writeFileSync(#, #)".}
  proc argv(i: int): cstring {.importjs: "process.argv[#]".}
  proc arg(i: int): string = $argv(i + 1)
  proc readText(path: string): string = $readFileJs(cstring(path))
  proc writeText(path, text: string) = writeFileJs(cstring(path), cstring(text))
else:
  import std/os
  proc arg(i: int): string = paramStr(i)
  proc readText(path: string): string = readFile(path)
  proc writeText(path, text: string) = writeFile(path, text)

proc viaWasm(id: string, modules: JsonNode, report: var string) =
  for target in ["erlang", "javascript"]:
    # Each target starts from the sources alone, as the playground does.
    resetFilesystem(0)
    resetWarnings(0)
    for m in modules: writeModule(0, m[0].getStr, m[1].getStr)
    report.add "=== " & id & " " & target & "\n"
    let compiled = compilePackage(0, target)
    if compiled.isOk: report.add "ok\n"
    else: report.add "error\n" & compiled.error & "\n"
    var warning = popWarning(0)
    while warning.isSome:
      report.add "--- warning\n" & warning.get
      warning = popWarning(0)
    for m in modules:
      let name = m[0].getStr
      let code =
        if target == "erlang": readCompiledErlang(0, name)
        else: readCompiledJavascript(0, name)
      if code.isSome: report.add "--- " & name & "\n" & code.get

proc viaPlayground(playground: Playground, id: string, modules: JsonNode,
                   report: var string) =
  var sources: seq[(string, string)]
  for m in modules: sources.add (m[0].getStr, m[1].getStr)
  for target in [tgErlang, tgJavaScript]:
    report.add "=== " & id & " " & (if target == tgErlang: "erlang" else: "javascript") & "\n"
    let compiled = playground.compile(sources, target)
    if compiled.ok: report.add "ok\n"
    else: report.add "error\n" & compiled.error & "\n"
    for w in compiled.warnings: report.add "--- warning\n" & w
    for (name, code) in compiled.modules: report.add "--- " & name & "\n" & code

proc main() =
  let playground = newPlayground(parseLibrary(readText(arg(2))))
  var report = ""
  for c in parseJson(readText(arg(1))):
    if c["via"].getStr == "wasm": viaWasm(c["id"].getStr, c["modules"], report)
    else: playground.viaPlayground(c["id"].getStr, c["modules"], report)
  writeText(arg(3), report)

main()
