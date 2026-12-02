## The inputs of the exhaustiveness oracle (tests/differential/exhaustiveness):
## every Gleam module of upstream's type checker tests, with the modules it
## imports, one JSON line each.
##
##   nim r tools/exhaustcases.nim [--ref:PATH] > build/exhaustiveness/cases.jsonl
##
## A test of a module (`assert_module_error!`, `assert_warning!`, ...) gives its
## last string as the module and its other arguments, `("name", "src")` or
## `("package", "name", "src")`, as the modules it imports. A test of
## statements (`assert_error!`, `assert_infer!`) is wrapped in `pub fn main()`.
## Sources with neither `case` nor `let` are left out: they compile nothing.
import std/[json, os, parseopt, strutils]
import common, harvest

const
  moduleMacros = ["assert_module_error", "assert_warning", "assert_no_warnings",
    "assert_js_module_error", "assert_js_warning", "assert_js_no_warnings",
    "assert_internal_module_error", "assert_module_infer", "assert_js_module_infer",
    "assert_with_module_error"]
  statementMacros = ["assert_error", "assert_infer"]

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
  for file in rustFiles(refDir, "compiler-core/src/type_/tests"):
    for c in harvestFile(refDir, file):
      var src = ""
      var deps: seq[seq[string]]
      if c.macroName in moduleMacros:
        var strings: seq[string]
        var ok = true
        for arg in c.args:
          if arg.kind == akString:
            strings.add arg.text
          else:
            let dep = dependency(arg.text)
            case dep.len
            of 2: deps.add @["thepackage", dep[0], dep[1]]
            of 3: deps.add dep
            else:
              # `assert_module_infer!(src, vec![...])` and the like: the
              # expected values are not modules.
              if c.macroName notin ["assert_module_infer", "assert_js_module_infer"]:
                ok = false
        if not ok or strings.len == 0:
          inc skipped
          continue
        src = if c.macroName.endsWith("_infer"): strings[0] else: strings[^1]
      elif c.macroName in statementMacros:
        if c.args.len == 0 or c.args[0].kind != akString:
          inc skipped
          continue
        src = "pub fn main() {\n" & c.args[0].text & "\n}\n"
      else:
        continue
      if "case" notin src and "let" notin src:
        continue
      let name = file.extractFilename.changeFileExt("") & ":" & $c.line & " " & c.test
      echo $(%*{"name": name, "src": src, "deps": deps})
      inc count
  stderr.writeLine "exhaustcases: " & $count & " modules, " & $skipped & " tests skipped"
