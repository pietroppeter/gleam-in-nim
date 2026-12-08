## How long the compiler takes in this post's three ways, on the backend it is built
## with. `regenerate.sh` builds it with the C backend and with the JavaScript one
## (run on Node) and keeps both answers in `speed.json`.
##
##   speed STDLIB.json LIBRARY.json
##
## STDLIB.json is gleam_stdlib's modules, `[[name, code], ...]`; LIBRARY.json is
## gleam_stdlib compiled ahead of time (`tools/playground.nim`).
import std/[json, options]
import ../../../../src/gleam_in_nim/[build, wasm]
import ../../../../tools/playground

when defined(js):
  proc readFileJs(path: cstring): cstring {.importjs: "require('fs').readFileSync(#, 'utf8')".}
  proc argv(i: int): cstring {.importjs: "process.argv[#]".}
  proc now(): float {.importjs: "(performance.now() / 1000)".}
  proc arg(i: int): string = $argv(i + 1)
  proc readText(path: string): string = $readFileJs(cstring(path))
  const backend = "javascript"
else:
  import std/[monotimes, os, times]
  proc now(): float = getMonoTime().ticks.float / 1e9
  proc arg(i: int): string = paramStr(i)
  proc readText(path: string): string = readFile(path)
  const backend = "c"

const hello = """import gleam/io
import gleam/list

pub fn main() {
  [1, 2, 3]
  |> list.map(fn(x) { x * 2 })
  |> echo
  io.println("Hello from Gleam, compiled by Nim, in JavaScript!")
}
"""

proc main() =
  var answer = %*{"backend": backend}
  let stdlib = parseJson(readText(arg(1)))

  # Upstream's way: every module of gleam_stdlib, then the program, each time.
  for target in ["javascript", "erlang"]:
    resetFilesystem(0)
    for m in stdlib: writeModule(0, m[0].getStr, m[1].getStr)
    writeModule(0, "main", hello)
    let start = now()
    doAssert compilePackage(0, target).isOk
    answer["wasm_" & target] = %(now() - start)

  # The playground's way: the interfaces once, then the program alone.
  let library = parseLibrary(readText(arg(2)))
  var start = now()
  let playground = newPlayground(library)
  answer["playground_load"] = %(now() - start)
  for (key, target) in [("javascript", tgJavaScript), ("erlang", tgErlang)]:
    start = now()
    doAssert playground.compile([("main", hello)], target).ok
    answer["playground_" & key] = %(now() - start)
  echo answer

main()
