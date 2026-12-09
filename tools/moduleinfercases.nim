## The `assert_module_infer!` tests of upstream's type checker that load other
## modules first, and its `assert_js_module_infer!` tests, one JSON line each, for tests/test_module_infer_deps.nim:
##
##   nim r tools/moduleinfercases.nim > tests/golden/types/module_infer_deps.jsonl
##
## A line is `{"file", "test", "target", "deps": [[package, name, src]], "src",
## "expected": [[name, type]]}`; the expected types are the test's own
## `vec![("name", "type"), ..]`. The tests that need no other module are in
## tests/golden/infer, with what the reference makes of them.
import std/[json, os, parseopt, strutils]
import common, harvest

proc dependency(code: string): seq[string] =
  ## `("name", "src")` or `("package", "name", "src")`, read as a call's arguments.
  var inner = code.strip
  if not (inner.startsWith("(") and inner.endsWith(")")): return
  for c in harvestSource("assert_dep!(" & inner[1 .. ^2] & ")"):
    for arg in c.args:
      if arg.kind != akString: return @[]
      result.add arg.text

when isMainModule:
  var refArg = ""
  for kind, key, val in getopt():
    if kind in {cmdLongOption, cmdShortOption} and key == "ref": refArg = val
  let refDir = refDirFrom(refArg)
  var count = 0
  for file in rustFiles(refDir, "compiler-core/src/type_"):
    for c in harvestFile(refDir, file):
      # with other modules first, or for JavaScript (the goldens of
      # tests/golden/infer are typed for Erlang only)
      let js = c.macroName == "assert_js_module_infer"
      if not (c.macroName == "assert_module_infer" and c.args.len >= 3 or js and c.args.len == 2): continue
      var deps = newJArray()
      var ok = true
      for arg in c.args[0 .. ^3]:
        let dep = if arg.kind == akCode: dependency(arg.text) else: @[]
        case dep.len
        of 2: deps.add %*["thepackage", dep[0], dep[1]]
        of 3: deps.add %dep
        else: ok = false
      let src = c.args[^2]
      if not ok or src.kind != akString or c.args[^1].kind != akCode: continue
      var expectedCode = c.args[^1].text.strip
      if expectedCode.endsWith(".clone()"): expectedCode = expectedCode[0 ..< ^".clone()".len]
      if expectedCode.validIdentifier:
        # `let expected = vec![..];` earlier in the test
        let body = rustFunctionBody(readFile(refDir / file), c.test)
        let at = body.find("let " & expectedCode & " = vec![")
        if at < 0: continue
        expectedCode = body[at ..< body.find("];", at) + 1]
      elif not expectedCode.startsWith("vec!["): continue
      let literals = stringLiterals(expectedCode)
      if literals.len mod 2 != 0: continue
      var expected = newJArray()
      for i in countup(0, literals.len - 1, 2): expected.add %*[literals[i], literals[i + 1]]
      echo $(%*{"file": file, "test": c.test, "target": (if js: "javascript" else: "erlang"),
                "deps": deps, "src": src.text, "expected": expected})
      inc count
  stderr.writeLine "moduleinfercases: " & $count & " tests"
