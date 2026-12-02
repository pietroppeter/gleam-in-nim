## Barlume's functions, callees first: the order Gleam writes them in, so both of Barlume's
## code generators use it. It is ours, not a port.
import std/[tables, sets]
import ast

func uses(e: Expr, found: var seq[string]) =
  ## The names an expression uses.
  case e.kind
  of ekInt, ekString: discard
  of ekVar: found.add e.text
  of ekBinary: (uses(e.left, found); uses(e.right, found))
  of ekCall:
    uses(e.callee, found)
    for arg in e.args: uses(arg, found)
  of ekBlock:
    for s in e.statements: uses(s.value, found)
  of ekCase:
    uses(e.subject, found)
    for clause in e.clauses: uses(clause.then, found)

proc calleesFirst*(module: Module): seq[Function] =
  ## The functions of a module, each after the ones it calls.
  var byName: Table[string, Function]
  for f in module.functions: byName[f.name] = f
  var done: HashSet[string]
  var ordered: seq[Function]
  proc visit(f: Function) =
    if f.name in done: return
    done.incl f.name
    var used: seq[string]
    uses(f.body, used)
    for name in used:
      if name in byName: visit(byName[name])
    ordered.add f
  for f in module.functions: visit(f)
  ordered
