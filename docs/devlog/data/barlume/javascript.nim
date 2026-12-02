## Barlume's JavaScript generator: a checked tree and the decision trees of its `case`s in,
## the text of a JavaScript module out, laid out the way Gleam lays it out. It is ours, not a
## port: the real one will be src/gleam_in_nim/javascript.nim. The `#--- name` lines mark the
## parts the posts show.
import std/[strutils, tables, sequtils]
import lexer, ast, types, cases, order

#--- state
type
  JavaScript = object
    typed: Typed
    # the tree of each `case`, by where it is
    trees: Table[int, Decision]
    # a constructor -> its type and its fields
    typeOf: Table[string, string]
    fields: Table[string, int]
    # what the module needs from the prelude
    usesDivide, usesEqual: bool
    # in the function being written:
    # a symbol -> its name in JavaScript,
    names: Table[string, string]
    # a name -> how often it is taken here,
    taken: Table[string, int]
    # and the variables we made up
    blocks, subjects: int
#--- end

const operators = block:
  var names: array[TokenKind, string]
  names[tkPlus] = "+"; names[tkMinus] = "-"; names[tkStar] = "*"
  names[tkLess] = "<"; names[tkGreater] = ">"
  names

func indented(lines: seq[string]): seq[string] =
  ## Two spaces in front of every line.
  for line in lines:
    for physical in line.splitLines:
      result.add "  " & physical

func single(e: Expr): Expr =
  ## `{ a + b }` is only brackets: what is inside.
  result = e
  while result.kind == ekBlock and result.statements.len == 1 and
      result.statements[0].name.len == 0:
    result = result.statements[0].value

func isStatement(e: Expr): bool =
  ## Would this be a statement in JavaScript?
  single(e).kind in {ekCase, ekBlock}

#--- declare
proc declare(g: var JavaScript,
             symbol: string): string =
  ## total.1 becomes total, or total$1 if a
  ## total can already be seen from here.
  let name = symbol.split('.')[0]
  result = name
  if name in g.taken:
    g.taken[name] = g.taken[name] + 1
    result.add "$" & $g.taken[name]
  else:
    g.taken[name] = 0
  g.names[symbol] = result
#--- end

proc expr(g: var JavaScript, e: Expr): string
proc give(g: var JavaScript, e: Expr, into: string): seq[string]

proc operand(g: var JavaScript, e: Expr): string =
  ## One side of an operator: in brackets when it is an operation itself. Gleam leaves
  ## them out for a multiplication.
  let e = single(e)
  result = g.expr(e)
  if e.kind == ekBinary and e.op != tkStar:
    result = "(" & result & ")"

func isScalar(t: Type): bool =
  let t = prune(t)
  t.kind == tyNamed and t.name in ["Int", "String", "Bool"]

#--- expr
proc expr(g: var JavaScript, e: Expr): string =
  let e = single(e)
  case e.kind
  of ekInt, ekString: e.text
  of ekVar:
    if '.' in e.text: g.names[e.text]
    elif e.text in g.typeOf:
      # a constructor without fields is made
      # once, and has a name
      g.typeOf[e.text] & "$" & e.text & "$const"
    else: e.text
  of ekCall:
    let args = e.args.mapIt(g.expr(it)).join(", ")
    let callee = e.callee
    if callee.kind == ekVar and
        callee.text in g.typeOf:
      "new " & callee.text & "(" & args & ")"
    else:
      g.expr(callee) & "(" & args & ")"
  of ekBinary:
    let left = g.operand(e.left)
    let right = g.operand(e.right)
    case e.op
    of tkEqualEqual:
      if isScalar(g.typed.of_expr[e.left]):
        left & " === " & right
      else:
        # two values of a custom type: compare
        # what is inside, not which object
        g.usesEqual = true
        "isEqual(" & left & ", " & right & ")"
    of tkSlash:
      let by = single(e.right)
      if by.kind == ekInt and
          by.text.strip(chars = {'0'}).len > 0:
        # JavaScript's numbers have fractions
        "globalThis.Math.trunc(" & left &
          " / " & right & ")"
      else:
        # divided by zero is zero: the prelude
        # has a function that knows
        g.usesDivide = true
        "divideInt(" & left & ", " & right & ")"
    else:
      left & " " & operators[e.op] & " " & right
  of ekCase, ekBlock:
    # a statement where JavaScript wants an
    # expression: wrap it in a function and
    # call it at once
    "(() => {\n" &
      indented(g.give(e, "return")).join("\n") &
      "\n})()"
#--- end

#--- decision
proc decision(g: var JavaScript, d: Decision,
              e: Expr, paths: Table[string, string],
              into: string): seq[string] =
  ## `paths` says how to reach each variable of
  ## the tree: shape, or shape[0].
  case d.kind
  of dkFail:
    doAssert false, "the case was checked"
  of dkLeaf:
    # a clause won: name what its pattern
    # named, then do what it says
    let outside = g.taken
    for (name, variable) in d.bindings:
      result.add "let " & g.declare(name) &
        " = " & paths[variable] & ";"
    result.add g.give(e.clauses[d.clause].then, into)
    g.taken = outside
  of dkSwitch:
    let subject = paths[d.variable]
    let custom = d.otherwise == nil
    for i, branch in d.branches:
      # the fields are reached through the
      # value they are in
      var inside = paths
      for j, field in branch.fields:
        inside[field] = subject & "[" & $j & "]"
      let then = g.decision(
        branch.then, e, inside, into)
      if custom and d.branches.len == 1:
        # one constructor: nothing to ask
        return then
      let question =
        if custom:
          subject & " instanceof " & branch.constructor
        else:
          subject & " === " & branch.constructor
      if i == 0:
        result.add "if (" & question & ") {"
      elif custom and i == d.branches.high:
        # the last constructor: what else?
        result.add "} else {"
      else:
        result.add "} else if (" & question & ") {"
      result.add indented(then)
    if not custom:
      result.add "} else {"
      result.add indented(g.decision(
        d.otherwise, e, paths, into))
    result.add "}"
#--- end

#--- case
proc caseOf(g: var JavaScript, e: Expr,
            into: string): seq[string] =
  var paths: Table[string, string]
  let subject = single(e.subject)
  if subject.kind == ekVar and '.' in subject.text:
    paths[subject.text] = g.names[subject.text]
  else:
    # not a variable: compute it once
    var name = "$"
    if g.subjects > 0: name.add $g.subjects
    inc g.subjects
    result.add "let " & name & " = " &
      g.expr(subject) & ";"
    paths["$subject"] = name
  result.add g.decision(
    g.trees[e.start], e, paths, into)
#--- end

#--- statements
proc statements(g: var JavaScript, e: Expr,
                into: string): seq[string] =
  ## The statements of a block. The value of
  ## the last one goes `into`: "return", or the
  ## name of a variable.
  let outside = g.taken
  for i, s in e.statements:
    if s.name.len > 0:
      if isStatement(s.value):
        # `let y = case ...`: JavaScript cannot
        # say that. Declare a variable, let the
        # `case` fill it, then name it y.
        var temp = "_block"
        if g.blocks > 0: temp.add "$" & $g.blocks
        inc g.blocks
        result.add "let " & temp & ";"
        result.add g.give(s.value, temp)
        result.add "let " & g.declare(s.name) &
          " = " & temp & ";"
      else:
        let value = g.expr(s.value)
        result.add "let " & g.declare(s.name) &
          " = " & value & ";"
      if i == e.statements.high:
        result.add g.give(
          Expr(kind: ekVar, text: s.name), into)
    elif i == e.statements.high:
      result.add g.give(s.value, into)
    else:
      result.add g.expr(s.value) & ";"
  g.taken = outside

proc give(g: var JavaScript, e: Expr,
          into: string): seq[string] =
  ## Write `e` so that its value goes `into`.
  let e = single(e)
  case e.kind
  of ekCase: g.caseOf(e, into)
  of ekBlock:
    if into == "return": g.statements(e, into)
    else: @["{"] & indented(g.statements(e, into)) & @["}"]
  elif into == "return":
    @["return " & g.expr(e) & ";"]
  else:
    @[into & " = " & g.expr(e) & ";"]
#--- end

#--- module
proc generateJavaScript*(module: Module, typed: Typed,
    reports: seq[CaseReport]): string =
  ## Give it a module that passed every check,
  ## and what cases.checkCases said about it.
  var g = JavaScript(typed: typed)
  for report in reports:
    g.trees[report.at] = report.tree

  # a class for every constructor
  var classes: seq[string]
  for t in module.types:
    for c in t.constructors:
      g.typeOf[c.name] = t.name
      g.fields[c.name] = c.fields.len
      var class = "class " & c.name &
        " extends $CustomType {"
      if c.fields.len == 0:
        class.add "}\nconst " & t.name & "$" &
          c.name & "$const = new " & c.name & "();"
      else:
        let params = toSeq(0 ..< c.fields.len).mapIt(
          "$" & $it)
        class.add "\n  constructor(" &
          params.join(", ") & ") {\n    super();\n"
        for i, param in params:
          class.add "    this[" & $i & "] = " &
            param & ";\n"
        class.add "  }\n}"
      classes.add class

  var functions: seq[string]
  for f in calleesFirst(module):
    g.names.clear
    g.taken.clear
    g.blocks = 0
    g.subjects = 0
    var params: seq[string]
    for param in f.params: params.add g.declare(param)
    var lines = @[
      (if f.public: "export " else: "") &
      "function " & f.name & "(" &
      params.join(", ") & ") {"]
    lines.add indented(g.statements(f.body, "return"))
    lines.add "}"
    functions.add lines.join("\n")

  # the prelude: the little JavaScript every
  # Gleam program brings along
  var prelude: seq[string]
  if classes.len > 0:
    prelude.add "CustomType as $CustomType"
  if g.usesDivide: prelude.add "divideInt"
  if g.usesEqual: prelude.add "isEqual"
  if prelude.len > 0:
    result = "import { " & prelude.join(", ") &
      " } from \"./gleam.mjs\";\n\n"
  result.add (classes & functions).join("\n\n") & "\n"
#--- end
