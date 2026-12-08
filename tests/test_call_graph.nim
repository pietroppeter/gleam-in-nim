## port-of: compiler-core/src/call_graph/into_dependency_order_tests.rs
## port-status: verified
##
## Upstream's tests of `into_dependency_order`, replayed: their inputs and
## expected orders were read from the Rust file by
## tests/differential/call_graph/record.py into tests/golden/call_graph/cases.json.
## Each case builds functions and constants as upstream's `parse_and_order`
## builds them, orders them, and compares the names level by level.

import std/[json, options, os, unittest]
import ../src/gleam_in_nim/[ast, call_graph, parse, src_span, rust_enum]
import ../src/gleam_in_nim/typ/error

const cases = currentSourcePath().parentDir / "golden" / "call_graph" / "cases.json"

proc function(name: string, arguments: seq[string], src: string): UntypedFunction =
  let body = parseStatementSequence(src)
  doAssert body.isOk, "syntax error in " & src
  result.name = some((SrcSpan(), name))
  for argument in arguments:
    result.arguments.add Arg[Unit](names: variant(ArgNames, ag, Named,
      name = argument, location = SrcSpan()))
  result.body = body.value
  result.publicity = Publicity(kind: pbPublic)
  result.endPosition = src.len

proc constant(name, src: string): UntypedModuleConstant =
  let value = parseConstValue(src)
  doAssert value.isOk, "syntax error in " & src
  result.name = name
  result.publicity = Publicity(kind: pbPublic)
  result.value = box(value.value)

proc order(test: JsonNode): JsonNode =
  var functions: seq[UntypedFunction]
  var constants: seq[UntypedModuleConstant]
  for f in test["functions"]:
    var arguments: seq[string]
    for a in f[1]: arguments.add a.getStr
    functions.add function(f[0].getStr, arguments, f[2].getStr)
  for c in test["constants"]:
    constants.add constant(c[0].getStr, c[1].getStr)
  try:
    result = newJArray()
    for level in intoDependencyOrder(functions, constants):
      var names = newJArray()
      for node in level:
        case node.kind
        of cgnFunction: names.add %node.vFunction.name.get[1]
        of cgnModuleConstant: names.add %node.vModuleConstant.name
      result.add names
  except TypeFailure:
    result = %"error"

suite "call graph: into_dependency_order, upstream's tests":
  for example in parseFile(cases):
    test example["test"].getStr:
      let got = order(example)
      if got != example["expected"]:
        checkpoint "expected " & $example["expected"]
        checkpoint "got      " & $got
      check got == example["expected"]
