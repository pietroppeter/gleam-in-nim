## The playground of the post *The compiler in the browser*: the port, built with
## Nim's JavaScript backend, compiling Gleam in the page, and running it.
##
##   nim js -d:danger -d:libraryJson=LIBRARY.json -o:app.js app.nim
##
## LIBRARY.json is gleam_stdlib compiled ahead of time by the C build of the
## port (`tools/playground.nim`, `compileLibrary`); the post writes it. The
## page holds the elements of the block `nbPlayground` (`docs/blocks.nim`),
## found here by their `data-gin` attribute.
##
## Running: the program's JavaScript imports gleam_stdlib's modules and the
## prelude. Each of those becomes a blob URL; an import map, added once, maps
## the address each module is imported by to its blob. The program itself is
## imported from a fresh blob at each run, its `main` called, and what it
## prints shown under it.

import std/[dom, jsffi, strutils, tables]
import ../../../../tools/playground
import ../../../../src/gleam_in_nim/build

const
  libraryJson {.strdefine.} = ""
  libraryText = staticRead(libraryJson)
  preludeText = staticRead("../../../../src/gleam_in_nim/templates/prelude.mjs")
  base = "https://gleam-in-nim.invalid/" ## never fetched: every address is mapped

var
  compiler: Playground
  mapped = false

proc epochTime(): float {.importjs: "(Date.now() / 1000)".}
proc toJsonString(x: JsObject): cstring {.importjs: "JSON.stringify(#)".}
proc blobUrl(code: cstring): cstring {.importjs:
  "URL.createObjectURL(new Blob([#], {type: 'text/javascript'}))".}
proc addImportMap(json: cstring) {.importjs: """
  (() => { const s = document.createElement('script'); s.type = 'importmap';
           s.textContent = #; document.head.appendChild(s); })()""".}
proc runMain(url: cstring, onLine: proc (line: cstring), onDone: proc (error: cstring)) {.importjs: """
  ((url, onLine, onDone) => {
    const log = console.log, err = console.error;
    const show = (...xs) => onLine(xs.map(String).join(' '));
    console.log = show; console.error = show;
    const restore = () => { console.log = log; console.error = err; };
    import(url).then(m => {
      try { if (typeof m.main === 'function') m.main(); else onDone('no pub fn main()'); }
      catch (e) { restore(); onDone(String(e && e.message || e)); return; }
      restore(); onDone(null);
    }, e => { restore(); onDone(String(e && e.message || e)); });
  })(#, #, #)""".}

proc resolve(fromPath, spec: string): string =
  ## A relative import, from the module at `fromPath`, as a path under the build.
  if not spec.startsWith("."): return spec
  var parts = fromPath.split('/')
  parts.setLen parts.len - 1
  for p in spec.split('/'):
    case p
    of ".": discard
    of "..": parts.setLen parts.len - 1
    else: parts.add p
  parts.join("/")

proc absolute(fromPath, code: string): string =
  ## The module with each `from "./x.mjs"` made an address under `base`.
  var i = 0
  while true:
    let j = code.find("from \"", i)
    if j < 0:
      result.add code[i .. ^1]
      break
    let k = code.find('"', j + 6)
    result.add code[i ..< j + 6]
    result.add base & resolve(fromPath, code[j + 6 ..< k])
    i = k

proc ensureImportMap() =
  if mapped: return
  var imports = newJsObject()
  var files = initTable[string, string]()
  files["prelude.mjs"] = preludeText
  for (path, code) in parseLibrary(libraryText).javascript:
    files["gleam_stdlib/" & path] = code
  files["playground/gleam.mjs"] = "export * from \"../prelude.mjs\";\n"
  for path, code in files:
    imports[cstring(base & path)] = blobUrl(cstring(absolute(path, code)))
  var map = newJsObject()
  map["imports"] = imports
  addImportMap(toJsonString(map))
  mapped = true

proc element(root: Element, name: string): Element =
  root.querySelector(cstring("[data-gin=\"" & name & "\"]"))

proc setText(e: Element, text: string) = e.textContent = cstring(text)

proc compileShown(root: Element, target: Target): Compiled {.discardable.} =
  let status = root.element("status")
  if compiler == nil:
    status.setText "Loading the standard library's interfaces…"
    compiler = newPlayground(parseLibrary(libraryText))
  let source = $root.element("source").value
  let started = epochTime()
  let compiled = compiler.compile([("main", source)], target)
  result = compiled
  let ms = int((epochTime() - started) * 1000)
  var text = ""
  for w in compiled.warnings: text.add w & "\n"
  if compiled.ok:
    for (_, code) in compiled.modules: text.add code
    status.setText "Compiled to " & (if target == tgErlang: "Erlang" else: "JavaScript") &
      " in " & $ms & " ms, in this page."
  else:
    text.add compiled.error
    status.setText "The compiler found an error (" & $ms & " ms)."
  root.element("output").setText text
  root.element("console").setText ""

proc run(root: Element) =
  let compiled = root.compileShown(tgJavaScript)
  if not compiled.ok or compiled.modules.len == 0: return
  ensureImportMap()
  let console = root.element("console")
  console.setText ""
  let code = absolute("playground/main.mjs", compiled.modules[0][1])
  runMain(blobUrl(cstring(code)),
    proc (line: cstring) = console.textContent = console.textContent & line & "\n",
    proc (error: cstring) =
      if not error.isNil: console.textContent = console.textContent & "Error: " & error & "\n")

proc setup(root: Element) =
  root.element("js").addEventListener("click", proc (e: Event) = root.compileShown(tgJavaScript))
  root.element("erlang").addEventListener("click", proc (e: Event) = root.compileShown(tgErlang))
  root.element("run").addEventListener("click", proc (e: Event) = root.run())
  root.element("status").setText "Ready: the compiler is loaded."

for root in document.querySelectorAll("[data-gin=\"playground\"]"):
  setup(root)
