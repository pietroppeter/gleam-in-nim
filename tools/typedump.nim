## The Nim half of the differential test of the functions on types
## (`src/gleam_in_nim/typ.nim`): reads cases of types and prints what the port
## answers, in the format of the Rust driver
## (`tests/differential/types/src/main.rs`, which documents the format).
##
##   typedump gen COUNT SEED     COUNT random cases on stdout
##   typedump answer CASES OUT   the port's answers to the cases of CASES
##
## `tools/typecheck.sh` runs both programs on the same cases and compares;
## `tests/test_typ.nim` replays a golden file of cases with `answers`.
import std/[options, os, random, strutils]
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error]
import gleam_in_nim/error/edit_distance

type Reader = object
  tokens: seq[string]
  at: int

proc next(r: var Reader): string =
  result = r.tokens[r.at]
  inc r.at

proc number(r: var Reader): int = parseInt(r.next())

proc readType(r: var Reader, cells: seq[TypeVar]): Type =
  case r.next()
  of "named":
    let publicity =
      case (let p = r.next(); p)
      of "pub": Publicity(kind: pbPublic)
      of "priv": Publicity(kind: pbPrivate)
      of "int": Publicity(kind: pbInternal)
      else:
        let span = p["int@".len .. ^1].split('-')
        Publicity(
          kind: pbInternal,
          vInternal: PublicityInternal(
            attributeLocation: some(SrcSpan(start: parseInt(span[0]), stop: parseInt(span[1])))
          ),
        )
    let package = (let p = r.next(); if p == "-": "" else: p)
    let module = r.next()
    let name = r.next()
    let inferredVariant = (let v = r.next(); if v == "-": none(int) else: some(parseInt(v)))
    var arguments: seq[Type]
    for _ in 1 .. r.number():
      arguments.add r.readType(cells)
    Type(
      kind: tpNamed,
      vNamed: TypeNamed(
        publicity: publicity,
        package: package,
        module: module,
        name: name,
        arguments: arguments,
        inferredVariant: inferredVariant,
      ),
    )
  of "fn":
    var arguments: seq[Type]
    for _ in 1 .. r.number():
      arguments.add r.readType(cells)
    fnType(arguments, r.readType(cells))
  of "tuple":
    var elements: seq[Type]
    for _ in 1 .. r.number():
      elements.add r.readType(cells)
    tupleType(elements)
  of "var":
    Type(kind: tpVar, vVar: TypeVarFields(typ: cells[r.number()]))
  else:
    raiseAssert "unknown type " & r.tokens[r.at - 1]

proc showPublicity(p: Publicity): string =
  case p.kind
  of pbPublic: "pub"
  of pbPrivate: "priv"
  of pbInternal:
    let span = p.vInternal.attributeLocation
    if span.isNone: "int" else: "int@" & $span.get.start & "-" & $span.get.stop

proc show*(t: Type): string

proc shows(types: seq[Type]): string =
  for i, t in types:
    if i > 0: result.add ", "
    result.add show(t)

proc show*(t: Type): string =
  case t.kind
  of tpNamed:
    let n = t.vNamed
    let variant = if n.inferredVariant.isNone: "-" else: $n.inferredVariant.get
    n.package & "." & n.module & "." & n.name & "<" & showPublicity(n.publicity) & "," &
      variant & ">(" & shows(n.arguments) & ")"
  of tpFn:
    "fn(" & shows(t.vFn.arguments) & ") -> " & show(t.vFn.returns)
  of tpTuple:
    "#(" & shows(t.vTuple.elements) & ")"
  of tpVar:
    let v = t.vVar.typ
    case v.kind
    of tvUnbound: "?" & $v.vUnbound.id
    of tvGeneric: "g" & $v.vGeneric.id
    of tvLink: "^" & show(v.vLink.typ)

proc opt[T](value: Option[T], f: proc(x: T): string): string =
  if value.isNone: "none" else: f(value.get)

proc showUnify(unified: Option[UnifyError]): string =
  if unified.isNone:
    return "ok"
  let e = unified.get
  case e.kind
  of uniRecursiveType:
    "recursive"
  of uniCouldNotUnify:
    let v = e.vCouldNotUnify
    let situation =
      if v.situation.isNone:
        "none"
      elif v.situation.get.kind == uesFunctionsMismatch:
        let reason = v.situation.get.vFunctionsMismatch.reason
        case reason.kind
        of fmrResults:
          "results " & show(reason.vResults.expected) & " / " & show(reason.vResults.given)
        of fmrArity:
          "arity " & $reason.vArity.expected & " / " & $reason.vArity.given
        of fmrArgument:
          "argument " & show(reason.vArgument.expected) & " / " & show(reason.vArgument.given) &
            " / " & $reason.vArgument.position
      else:
        "other " & $v.situation.get.kind
    "could not unify " & show(v.expected) & " / " & show(v.given) & " / " & situation
  else:
    "other " & $e.kind

proc answer*(line: string): string =
  ## The port's answers to one case, as the Rust driver prints them.
  let parts = line.split(" ; ")
  var cells: seq[TypeVar]
  for cell in parts[0].split(" , "):
    if cell.len == 0: continue
    var r = Reader(tokens: cell.split(' '))
    let variable = TypeVar()
    case r.next()
    of "unbound": variable[] = TypeVarObj(kind: tvUnbound, vUnbound: TypeVarUnbound(id: uint64(r.number())))
    of "generic": variable[] = TypeVarObj(kind: tvGeneric, vGeneric: TypeVarGeneric(id: uint64(r.number())))
    of "link": variable[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: r.readType(cells)))
    else: raiseAssert "unknown cell " & cell
    cells.add variable
  proc read(text: string): Type =
    var r = Reader(tokens: text.split(' '))
    r.readType(cells)
  let a = read(parts[1])
  let b = read(parts[2])
  let index = parseInt(parts[3])

  var answers: seq[string]
  answers.add $a.isResultConstructor
  answers.add $a.isResult
  answers.add $a.isNamed
  answers.add opt(a.resultOkType, show)
  answers.add opt(a.resultTypes, proc(x: (Type, Type)): string = show(x[0]) & " / " & show(x[1]))
  answers.add $a.isUnbound
  answers.add $a.isVariable
  answers.add opt(a.returnType, show)
  answers.add opt(a.fnTypes, proc(x: (seq[Type], Type)): string = shows(x[0]) & " -> " & show(x[1]))
  answers.add opt(a.tupleTypes, shows)
  answers.add opt(a.constructorTypes, shows)
  answers.add opt(a.listInnerType, show)
  answers.add $a.isNilType
  answers.add $a.isBitArray
  answers.add $a.isUtfCodepoint
  answers.add $a.isBool
  answers.add $a.isInt
  answers.add $a.isFloat
  answers.add $a.isString
  answers.add $a.isList
  answers.add opt(a.namedTypeName, proc(x: (string, string)): string = x[0] & "." & x[1])
  answers.add opt(
    a.namedTypeInformation,
    proc(x: (string, string, seq[Type])): string = x[0] & "." & x[1] & "(" & shows(x[2]) & ")",
  )
  answers.add opt(
    a.namedTypeNameAndPackage,
    proc(x: (string, string, string)): string = x[0] & "." & x[1] & "." & x[2],
  )
  answers.add opt(a.customTypeInferredVariant, proc(x: int): string = $x)
  answers.add opt(a.findPrivateType, show)
  answers.add opt(a.findInternalType, show)
  answers.add opt(a.fnArity, proc(x: int): string = $x)
  answers.add opt(a.namedTypePublicity, showPublicity)
  answers.add $a.sameAs(b)
  answers.add $b.sameAs(a)
  answers.add $a.sameAs(a)
  answers.add show(collapseLinks(a))
  answers.add show(generalise(a))

  var setOne = a
  setOne.setCustomTypeVariant(index)
  answers.add show(setOne) & " / " & show(a) & " / " & show(b)
  var general = b
  general.generaliseCustomTypeVariant()
  answers.add show(general) & " / " & show(a) & " / " & show(b)
  # Unification changes the variables: last.
  let unified = unify(a, b)
  answers.add showUnify(unified) & " / " & show(a) & " / " & show(b)
  answers.join(" | ")

# ---------------------------------------------------------------------------
# Random cases. Names and modules come from small pools, so that the prelude's
# types turn up often, and so do two types that are the same.

var rng: Rand

proc pick[T](items: openArray[T]): T = items[rng.rand(items.high)]
proc chance(percent: int): bool = rng.rand(99) < percent

proc genType(depth, cells: int): string =
  let roll = rng.rand(99)
  if cells > 0 and (roll < 25 or depth <= 0 and roll < 50):
    return "var " & $rng.rand(cells - 1)
  if depth <= 0 or roll < 65:
    let publicity = pick(["pub", "pub", "pub", "priv", "int", "int@3-12"])
    let package = if chance(70): "-" else: pick(["wibble", "gleam_stdlib"])
    let module = if chance(70): "gleam" else: pick(["wibble", "gleam/list"])
    let name = pick(["Int", "Float", "String", "Bool", "Nil", "BitArray", "UtfCodepoint",
      "List", "List", "Result", "Result", "Wibble"])
    let variant = if chance(70): "-" else: $rng.rand(2)
    let count =
      if depth <= 0: 0
      elif name == "List" and chance(85): 1
      elif name == "Result" and chance(85): 2
      else: pick([0, 0, 1, 2, 3])
    result = "named " & publicity & " " & package & " " & module & " " & name & " " & variant &
      " " & $count
    for _ in 1 .. count:
      result.add " " & genType(depth - 1, cells)
  elif roll < 85:
    let count = rng.rand(3)
    result = "fn " & $count
    for _ in 1 .. count:
      result.add " " & genType(depth - 1, cells)
    result.add " " & genType(depth - 1, cells)
  else:
    let count = rng.rand(3)
    result = "tuple " & $count
    for _ in 1 .. count:
      result.add " " & genType(depth - 1, cells)

proc genCase*(): string =
  var cells: seq[string]
  for k in 0 ..< rng.rand(4):
    let roll = rng.rand(99)
    cells.add(
      if roll < 35: "unbound " & $rng.rand(5)
      elif roll < 60: "generic " & $rng.rand(5)
      else: "link " & genType(rng.rand(2), k)
    )
  let a = genType(rng.rand(4), cells.len)
  # B is often A itself, or A with a part changed, so that `same_as` is not
  # always false.
  let b = if chance(30): a else: genType(rng.rand(4), cells.len)
  cells.join(" , ") & " ; " & a & " ; " & b & " ; " & $rng.rand(3)

proc genEditCase*(): string =
  ## A case of `edit_distance`: two names, often close to each other (a
  ## letter changed, dropped, added or swapped), and a limit.
  const letters = ["a", "b", "c", "_", "/", "é", "ß", "💜"]
  proc word(): seq[string] =
    for _ in 0 ..< rng.rand(7):
      result.add letters[rng.rand(letters.high)]
  let a = word()
  var b = a
  for _ in 0 ..< rng.rand(3):
    let i = if b.len == 0: 0 else: rng.rand(b.len - 1)
    case rng.rand(3)
    of 0: b.insert(letters[rng.rand(letters.high)], i)
    of 1: (if b.len > 0: b.delete(i))
    of 2: (if b.len > 0: b[i] = letters[rng.rand(letters.high)])
    else: (if i + 1 < b.len: swap(b[i], b[i + 1]))
  if chance(15): b = word()
  a.join("") & "\t" & b.join("") & "\t" & $rng.rand(5)

proc answerEdit*(line: string): string =
  let parts = line.split('\t')
  let distance = editDistance(parts[0], parts[1], parseInt(parts[2]))
  if distance.isSome: $distance.get else: "-"

when isMainModule:
  let args = commandLineParams()
  if args.len == 3 and args[0] == "gen-edit":
    rng = initRand(parseInt(args[2]))
    for _ in 1 .. parseInt(args[1]):
      echo genEditCase()
  elif args.len == 3 and args[0] == "answer-edit":
    var output = ""
    for line in lines(args[1]):
      output.add answerEdit(line) & "\n"
    writeFile(args[2], output)
  elif args.len == 3 and args[0] == "gen":
    rng = initRand(parseInt(args[2]))
    for _ in 1 .. parseInt(args[1]):
      echo genCase()
  elif args.len == 3 and args[0] == "answer":
    var output = ""
    for line in lines(args[1]):
      output.add answer(line) & "\n"
    writeFile(args[2], output)
  else:
    quit "usage: typedump gen COUNT SEED | typedump answer CASES OUT", 1
