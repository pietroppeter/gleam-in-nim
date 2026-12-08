## port-part-of: compiler-wasm/src/lib.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-wasm/src/lib.rs.

## What `wasm-bindgen` does for upstream: the functions of `wasm.nim`, under
## their Rust names, for JavaScript. Built with
##
##   nim js -d:danger -o:gleam_in_nim.js src/gleam_in_nim/wasm/js_api.nim
##
## the file defines one global object, `gleamInNim`, whose functions take and
## give JavaScript values: strings, numbers, `Uint8Array`s, and `undefined`
## for Rust's `None`. A Rust `Err(message)` is thrown, as wasm-bindgen throws
## it.

import std/[jsffi, options]
import ../wasm

when not defined(js):
  {.error: "js_api.nim is for the JavaScript backend: nim js ...".}

proc toJs(s: Option[string]): JsObject =
  if s.isSome: toJs(cstring(s.get)) else: jsUndefined

proc fail(message: string) =
  {.emit: "throw toJSStr(`message`);".}

proc unwrap[T](r: WasmResult[T]) =
  if not r.isOk: fail(r.error)

proc initialisePanicHook(debug: bool) =
  ## Upstream installs `console_error_panic_hook` and, when `debug`, a tracing
  ## subscriber. A Nim defect already reaches the console: nothing to do.
  discard

proc resetFilesystemJs(projectId: int) = resetFilesystem(projectId)
proc deleteProjectJs(projectId: int) = deleteProject(projectId)
proc writeModuleJs(projectId: int, moduleName, code: cstring) =
  writeModule(projectId, $moduleName, $code)
proc writeFileJs(projectId: int, path, content: cstring) =
  writeFile(projectId, $path, $content)
proc writeFileBytesJs(projectId: int, path: cstring, content: seq[byte]) =
  writeFileBytes(projectId, $path, content)
proc readFileBytesJs(projectId: int, path: cstring): JsObject =
  let bytes = readFileBytes(projectId, $path)
  if bytes.isNone: return jsUndefined
  let data = bytes.get
  {.emit: "`result` = new Uint8Array(`data`);".}
proc compilePackageJs(projectId: int, target: cstring) =
  unwrap compilePackage(projectId, $target)
proc readCompiledJavascriptJs(projectId: int, moduleName: cstring): JsObject =
  toJs(readCompiledJavascript(projectId, $moduleName))
proc readCompiledErlangJs(projectId: int, moduleName: cstring): JsObject =
  toJs(readCompiledErlang(projectId, $moduleName))
proc resetWarningsJs(projectId: int) = resetWarnings(projectId)
proc popWarningJs(projectId: int): JsObject = toJs(popWarning(projectId))
proc formatSourceJs(source: cstring): cstring =
  let r = formatSource($source)
  if not r.isOk: fail(r.error)
  cstring(r.value)

var api {.exportc: "gleamInNim".} = newJsObject()
api["initialise_panic_hook"] = initialisePanicHook
api["reset_filesystem"] = resetFilesystemJs
api["delete_project"] = deleteProjectJs
api["write_module"] = writeModuleJs
api["write_file"] = writeFileJs
api["write_file_bytes"] = writeFileBytesJs
api["read_file_bytes"] = readFileBytesJs
api["compile_package"] = compilePackageJs
api["read_compiled_javascript"] = readCompiledJavascriptJs
api["read_compiled_erlang"] = readCompiledErlangJs
api["reset_warnings"] = resetWarningsJs
api["pop_warning"] = popWarningJs
api["format_source"] = formatSourceJs
{.emit: "if (typeof globalThis !== 'undefined') { globalThis.gleamInNim = `api`; }".}
