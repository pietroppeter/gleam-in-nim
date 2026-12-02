## Random `case` expressions for the exhaustiveness oracle: modules of
## made-up cases over ints, floats, strings, bit arrays, lists, tuples and a
## few custom types, so the port and the reference compiler can be compared
## where upstream's tests do not go.
##
##   nim r tools/exhaustfuzz.nim [--seed:N] [--modules:N] > build/exhaustiveness/fuzz-cases.jsonl
##
## Then run the driver on it and `tools/exhaustcheck.nim` on its output
## (`bash tools/exhaustoracle.sh --fuzz:N` does all of it). Not every
## generated case type checks; the ones that do not are still compiled by the
## reference type checker, with `Invalid` patterns, and compared all the same.
import std/[json, parseopt, random, sequtils, strutils]

const header = """
pub type Shape { Circle(Float) Square(size: Int) Empty }
pub type Pair(a, b) { Pair(first: a, second: b) }
"""

type
  Ty = object
    name: string        ## `Int`, `List`, `Tuple`, ...
    args: seq[Ty]

var rng: Rand
var fresh = 0

proc pick[T](items: openArray[T]): T = items[rng.rand(items.high)]
proc chance(percent: int): bool = rng.rand(99) < percent

proc gen(depth: int): Ty =
  let simple = ["Int", "Float", "String", "BitArray", "Bool", "Nil", "Shape"]
  if depth <= 0 or chance(45):
    return Ty(name: pick(simple))
  case rng.rand(3)
  of 0: Ty(name: "List", args: @[gen(depth - 1)])
  of 1: Ty(name: "Result", args: @[gen(depth - 1), gen(depth - 1)])
  of 2: Ty(name: "Pair", args: @[gen(depth - 1), gen(depth - 1)])
  else:
    var t = Ty(name: "Tuple")
    for _ in 0 .. rng.rand(2): t.args.add gen(depth - 1)
    t

proc `$`(t: Ty): string =
  case t.name
  of "List", "Result", "Pair": t.name & "(" & t.args.mapIt($it).join(", ") & ")"
  of "Tuple": "#(" & t.args.mapIt($it).join(", ") & ")"
  else: t.name

proc name(binds: bool): string =
  ## A fresh variable when the pattern may bind, a discard otherwise.
  inc fresh
  (if binds: "v" else: "_d") & $fresh

proc segment(binds: bool, sizes: var seq[string], last: bool): string =
  case rng.rand(11)
  of 0: $rng.rand(-2 .. 300)
  of 1: $rng.rand(0 .. 20) & ":" & pick(["1", "3", "4", "8", "12", "16"])
  of 2: $rng.rand(-9 .. 9) & ":" & pick(["4", "8", "16"]) & "-" & pick(["signed", "unsigned", "little", "big", "little-signed"])
  of 3:
    let n = name(binds)
    if binds: sizes.add n
    n & ":" & pick(["4", "8", "2"])
  of 4:
    let size = if sizes.len > 0 and chance(70): pick(sizes) else: $rng.rand(1 .. 9)
    name(binds) & ":size(" & size & ")"
  of 5:
    if sizes.len > 0: "_:size(" & pick(sizes) & " * 2)" else: "_:size(3)"
  of 6: "\"" & pick(["a", "ab", "", "é"]) & "\"" & pick(["", ":utf8", ":utf16", ":utf32", ":utf16-little"])
  of 7: pick(["1.0", "2.5", "0.0"]) & pick(["", ":float", ":32-float", ":float-little"])
  of 8: name(binds) & pick([":float", ":64-float", ":32-float"])
  of 9: (if last: name(binds) & pick([":bits", ":bytes"]) else: name(binds) & ":bytes-size(2)")
  of 10: $rng.rand(0 .. 3) & ":size(2)-unit(" & pick(["1", "3", "8"]) & ")"
  else: name(binds) & ":bits-size(" & $rng.rand(1 .. 12) & ")"

proc pattern(t: Ty, depth: int, binds: bool): string =
  if depth <= 0 or chance(15):
    return if binds and chance(40): name(true) else: "_"
  if binds and chance(6):
    return pattern(t, depth - 1, binds) & " as " & name(true)
  case t.name
  of "Int": $pick([0, 1, 2, -1, 3, 255, 256, 99999999999999999])
  of "Float": pick(["1.0", "0.0", "-0.0", "2.5", "1.0e3"])
  of "String":
    if chance(35):
      let left = "\"" & pick(["a", "ab", "b", "", "abc"]) & "\""
      let rest = if binds: name(true) else: "_"
      if binds and chance(30): left & " as " & name(true) & " <> " & rest
      else: left & " <> " & rest
    else: "\"" & pick(["a", "ab", "b", "", "abc"]) & "\""
  of "BitArray":
    var sizes: seq[string]
    var parts: seq[string]
    let count = rng.rand(0 .. 3)
    for i in 0 ..< count:
      parts.add segment(binds, sizes, i == count - 1)
    "<<" & parts.join(", ") & ">>"
  of "Bool": pick(["True", "False"])
  of "Nil": "Nil"
  of "Shape":
    case rng.rand(3)
    of 0: "Circle(" & pattern(Ty(name: "Float"), depth - 1, binds) & ")"
    of 1: "Square(" & pattern(Ty(name: "Int"), depth - 1, binds) & ")"
    of 2: "Square(size: " & pattern(Ty(name: "Int"), depth - 1, binds) & ")"
    else: "Empty"
  of "Result":
    if chance(50): "Ok(" & pattern(t.args[0], depth - 1, binds) & ")"
    else: "Error(" & pattern(t.args[1], depth - 1, binds) & ")"
  of "Pair":
    if chance(20): "Pair(first: " & pattern(t.args[0], depth - 1, binds) & ", ..)"
    else: "Pair(" & pattern(t.args[0], depth - 1, binds) & ", " & pattern(t.args[1], depth - 1, binds) & ")"
  of "List":
    case rng.rand(4)
    of 0: "[]"
    of 1: "[" & pattern(t.args[0], depth - 1, binds) & "]"
    of 2: "[" & pattern(t.args[0], depth - 1, binds) & ", .." & (if binds and chance(50): name(true) else: "") & "]"
    of 3: "[" & pattern(t.args[0], depth - 1, binds) & ", " & pattern(t.args[0], depth - 1, binds) & "]"
    else: "[" & pattern(t.args[0], depth - 1, binds) & ", " & pattern(t.args[0], depth - 1, binds) & ", ..]"
  of "Tuple":
    var parts: seq[string]
    for arg in t.args: parts.add pattern(arg, depth - 1, binds)
    "#(" & parts.join(", ") & ")"
  else: "_"

proc caseFunction(index: int): string =
  let subjects = rng.rand(1 .. 2)
  var types: seq[Ty]
  var params: seq[string]
  for i in 0 ..< subjects:
    types.add gen(2)
    params.add "s" & $i & ": " & $types[^1]
  result = "pub fn f" & $index & "(" & params.join(", ") & ") {\n"
  if subjects == 1 and chance(15):
    result.add "  let assert " & pattern(types[0], 3, true) & " = s0\n  0\n}\n"
    return
  var subjectNames: seq[string]
  for i in 0 ..< subjects: subjectNames.add "s" & $i
  result.add "  case " & subjectNames.join(", ") & " {\n"
  for _ in 0 .. rng.rand(5):
    let alternatives = if chance(20): 2 else: 1
    var multis: seq[string]
    for a in 0 ..< alternatives:
      var parts: seq[string]
      for t in types: parts.add pattern(t, 3, alternatives == 1)
      multis.add parts.join(", ")
    let guard = if chance(15): " if True" else: ""
    result.add "    " & multis.join(" | ") & guard & " -> 0\n"
  result.add "  }\n}\n"

when isMainModule:
  var seed = 1
  var modules = 200
  for kind, key, val in getopt():
    if kind in {cmdLongOption, cmdShortOption}:
      case key
      of "seed": seed = parseInt(val)
      of "modules": modules = parseInt(val)
      else: discard
  rng = initRand(seed)
  for m in 0 ..< modules:
    var src = header
    for f in 0 ..< 10:
      src.add "\n" & caseFunction(f)
    echo $(%*{"name": "fuzz " & $seed & ":" & $m, "src": src, "deps": []})
