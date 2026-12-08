## The inputs of the errors oracle (tests/differential/errors): every test of
## upstream's type checker tests that prints an error or a warning, with the
## modules it imports, one JSON line each.
##
##   nim r tools/errorcases.nim [--ref:PATH] > build/errors/cases.jsonl
##
## A line is `{"name", "kind", "src", "deps"}`. The kind says how the test runs
## its source (see tests/differential/errors/src/main.rs): `module`,
## `js_module`, `internal_module` or `statements`. A test of a module gives its
## last string as the module and its other arguments, `("name", "src")` or
## `("package", "name", "src")`, as the modules it imports, as in
## tools/exhaustcases.nim. A test with a Gleam version range
## (`assert_warnings_with_gleam_version!`) gives it as `gleam_version`, the V of
## `Range::higher_than(Version::new(V))`. Tests whose arguments are not all
## strings and modules (the two-argument `assert_error!`) are counted as
## skipped.
import std/[json, os, parseopt, re, strutils, tables]
import common, harvest

const kinds = {
  "assert_module_error": "module",
  "assert_warning": "module",
  "assert_js_module_error": "js_module",
  "assert_js_warning": "js_module",
  "assert_internal_module_error": "internal_module",
  "assert_error": "statements",
  "assert_warnings_with_gleam_version": "module",
  "assert_js_warnings_with_gleam_version": "js_module",
}.toTable

proc dependency(code: string): seq[string] =
  ## `("name", "src")` as strings, by reading it as the arguments of a call.
  var inner = code.strip
  if not (inner.startsWith("(") and inner.endsWith(")")):
    return
  inner = inner[1 .. ^2]
  for c in harvestSource("assert_dep!(" & inner & ")"):
    for arg in c.args:
      if arg.kind != akString:
        return @[]
      result.add arg.text

when isMainModule:
  var refArg = ""
  for kind, key, val in getopt():
    if kind in {cmdLongOption, cmdShortOption} and key == "ref":
      refArg = val
  let refDir = refDirFrom(refArg)
  var count, skipped = 0
  for file in rustFiles(refDir, "compiler-core/src/type_"):
    for c in harvestFile(refDir, file):
      if c.macroName notin kinds:
        continue
      let kind = kinds[c.macroName]
      var src = ""
      var deps: seq[seq[string]]
      var args = c.args
      var gleamVersion = ""
      if c.macroName.endsWith("_with_gleam_version"):
        var parts: array[3, string]
        if args.len == 0 or not args[0].text.strip.match(
            re"^Range::higher_than\(Version::new\((\d+), (\d+), (\d+)\)\)$", parts):
          inc skipped
          continue
        gleamVersion = parts.join(".")
        args = args[1 .. ^1]
      var ok = args.len > 0
      if kind == "statements":
        ok = args.len == 1 and args[0].kind == akString
        if ok: src = args[0].text
      else:
        var strings: seq[string]
        for arg in args:
          if arg.kind == akString:
            strings.add arg.text
          else:
            let dep = dependency(arg.text)
            case dep.len
            of 2: deps.add @["thepackage", dep[0], dep[1]]
            of 3: deps.add dep
            else: ok = false
        if strings.len == 0: ok = false
        else: src = strings[^1]
      if not ok:
        inc skipped
        continue
      let name = file.extractFilename.changeFileExt("") & ":" & $c.line & " " & c.test
      var line = %*{"name": name, "kind": kind, "src": src, "deps": deps}
      if gleamVersion.len > 0: line["gleam_version"] = %gleamVersion
      echo $line
      inc count
  stderr.writeLine "errorcases: " & $count & " tests, " & $skipped & " skipped"
