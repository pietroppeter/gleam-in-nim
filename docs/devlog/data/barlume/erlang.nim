## Barlume's Erlang generator: a checked tree in, the text of an Erlang module out, laid out
## the way Gleam lays it out. It is ours, not a port: the real one will be
## src/gleam_in_nim/erlang.nim. The `#--- name` lines mark the parts the posts show.
import std/[strutils, tables, sequtils]
import lexer, ast, types, order

type
  Erlang = object
    typed: Typed
    # constructors and functions: how many
    # values each one takes
    arity: Table[string, int]
    isConstructor: Table[string, bool]
    # variables we made up, in this function
    made: int

#--- names
func atom(name: string): string =
  ## BigBox becomes big_box.
  for i, c in name:
    if c.isUpperAscii and i > 0: result.add '_'
    result.add c.toLowerAscii

func variable(symbol: string): string =
  ## total.0 becomes Total,
  ## total.2 becomes Total@2.
  let parts = symbol.split('.')
  result = parts[0].capitalizeAscii
  if parts[1] != "0":
    result.add "@" & parts[1]
#--- end

const operators = block:
  var names: array[TokenKind, string]
  names[tkPlus] = "+"; names[tkMinus] = "-"; names[tkStar] = "*"
  names[tkLess] = "<"; names[tkGreater] = ">"; names[tkEqualEqual] = "=:="
  names

func pad(indent: int): string = repeat(' ', indent)

func single(e: Expr): Expr =
  ## `{ a + b }` is only brackets: what is inside.
  result = e
  while result.kind == ekBlock and result.statements.len == 1 and
      result.statements[0].name.len == 0:
    result = result.statements[0].value

#--- pattern
func pattern(p: Pattern): string =
  case p.kind
  of pkInt: p.text
  of pkString: "~" & p.text
  of pkVar: variable(p.text)
  of pkDiscard: "_"
  of pkConstructor:
    if p.args.len == 0: atom(p.text)
    else: "{" & atom(p.text) & ", " &
      p.args.map(pattern).join(", ") & "}"
#--- end

proc expr(g: var Erlang, e: Expr, indent: int): string
proc sequence(g: var Erlang, e: Expr, indent: int): string

proc operand(g: var Erlang, e: Expr, indent: int): string =
  ## One side of an operator: in brackets when it is an operation itself.
  let e = single(e)
  result = g.expr(e, indent)
  if e.kind == ekBinary and not result.startsWith("case "):
    result = "(" & result & ")"

#--- division
proc division(g: var Erlang, e: Expr,
              indent: int): string =
  let left = g.operand(e.left, indent + 8)
  let right = single(e.right)
  if right.kind == ekInt and
      right.text.strip(chars = {'0'}).len > 0:
    # by a number that is not zero: safe
    return left & " div " & right.text
  # otherwise look first: in Gleam, anything
  # divided by zero is zero
  var value = "_value"
  if g.made > 0: value.add "@" & $g.made
  inc g.made
  let p = pad(indent)
  "case " & g.expr(right, indent) & " of\n" &
    p & "    0 ->\n" &
    p & "        0;\n\n" &
    p & "    " & value & " ->\n" &
    p & "        " & left & " div " & value &
    "\n" & p & "end"
#--- end

#--- case
proc caseOf(g: var Erlang, e: Expr,
            indent: int): string =
  var clauses: seq[string]
  for clause in e.clauses:
    clauses.add pad(indent + 4) &
      pattern(clause.pattern) & " ->\n" &
      g.sequence(clause.then, indent + 8)
  "case " & g.expr(e.subject, indent) & " of\n" &
    clauses.join(";\n\n") & "\n" &
    pad(indent) & "end"
#--- end

#--- expr
proc expr(g: var Erlang, e: Expr,
          indent: int): string =
  ## `indent` is where the line this is on
  ## starts: a `case` needs it for its clauses.
  let e = single(e)
  case e.kind
  of ekInt: e.text
  of ekString: "~" & e.text
  of ekVar:
    if '.' in e.text: variable(e.text)
    elif g.isConstructor[e.text]: atom(e.text)
    else: "fun " & e.text & "/" & $g.arity[e.text]
  of ekCall:
    let args = e.args.mapIt(g.expr(it, indent))
    let callee = e.callee
    if callee.kind == ekVar and '.' notin callee.text:
      if g.isConstructor[callee.text]:
        # a value of a custom type is a tuple
        # that starts with its name
        "{" & atom(callee.text) & ", " &
          args.join(", ") & "}"
      else:
        callee.text & "(" & args.join(", ") & ")"
    else:
      g.operand(callee, indent) &
        "(" & args.join(", ") & ")"
  of ekBinary:
    if e.op == tkSlash: g.division(e, indent)
    else:
      g.operand(e.left, indent) & " " &
        operators[e.op] & " " &
        g.operand(e.right, indent)
  of ekCase: g.caseOf(e, indent)
  of ekBlock:
    "begin\n" & g.sequence(e, indent + 4) &
      "\n" & pad(indent) & "end"
#--- end

#--- sequence
proc sequence(g: var Erlang, e: Expr,
              indent: int): string =
  ## Statements, one per line, with a comma
  ## between them. The value of the last one is
  ## the value of the whole.
  let e = single(e)
  if e.kind != ekBlock:
    return pad(indent) & g.expr(e, indent)
  var lines: seq[string]
  for s in e.statements:
    var line = pad(indent)
    if s.name.len > 0:
      line.add variable(s.name) & " = "
    line.add g.expr(s.value, indent)
    lines.add line
  lines.join(",\n")
#--- end

#--- types
func erlangType(t: Type): string =
  let t = prune(t)
  case t.kind
  of tyNamed:
    case t.name
    of "Int": "integer()"
    of "String": "binary()"
    of "Bool": "boolean()"
    else: atom(t.name) & "()"
  of tyFn:
    "fun((" & t.params.map(erlangType).join(", ") &
      ") -> " & erlangType(t.ret) & ")"
  of tyVar:
    # a type that may be anything: a letter
    $chr(ord('A') + t.id mod 26)
#--- end

#--- module
proc generateErlang*(module: Module, typed: Typed,
                     name: string): string =
  ## Give it a module that passed every check.
  var g = Erlang(typed: typed)
  for t in module.types:
    for c in t.constructors:
      g.arity[c.name] = c.fields.len
      g.isConstructor[c.name] = true
  for f in module.functions:
    g.arity[f.name] = f.params.len
    g.isConstructor[f.name] = false

  var exports, typeExports: seq[string]
  for f in module.functions:
    if f.public:
      exports.add f.name & "/" & $f.params.len
  for t in module.types:
    typeExports.add atom(t.name) & "/0"

  result = "-module(" & name & ").\n"
  result.add "-compile([no_auto_import, " &
    "nowarn_ignored, nowarn_unused_vars, " &
    "nowarn_unused_function, nowarn_nomatch, " &
    "inline]).\n"
  result.add "-export([" & exports.join(", ") &
    "]).\n"
  if typeExports.len > 0:
    result.add "-export_type([" &
      typeExports.join(", ") & "]).\n"

  # the types, for the people and the tools
  # that read the Erlang
  for t in module.types:
    var shapes: seq[string]
    for c in t.constructors:
      if c.fields.len == 0: shapes.add atom(c.name)
      else: shapes.add "{" & atom(c.name) & ", " &
        c.fields.mapIt(erlangType(
          Type(kind: tyNamed, name: it))).join(", ") &
        "}"
    result.add "\n-type " & atom(t.name) &
      "() :: " & shapes.join(" | ") & ".\n"

  for f in calleesFirst(module):
    g.made = 0
    let signature = prune(typed.functions[f.name])
    result.add "\n-spec " & f.name & "(" &
      signature.params.map(erlangType).join(", ") &
      ") -> " & erlangType(signature.ret) & ".\n"
    result.add f.name & "(" &
      f.params.map(variable).join(", ") & ") ->\n"
    result.add g.sequence(f.body, 4) & ".\n"
  # Gleam ends the file with an empty line
  result.add "\n"
#--- end
