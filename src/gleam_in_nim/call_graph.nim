## port-of: compiler-core/src/call_graph.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/call_graph.rs.
#
# `tarjanScc` below is ported from the Rust crate petgraph 0.8.3 (the version
# in the lock file of the reference compiler), src/algo/scc/tarjan_scc.rs,
# MIT OR Apache-2.0, by the petgraph contributors, used here under Apache-2.0.

## Graphs that represent the relationships between entities in a Gleam module,
## such as module functions or constants.
##
## How this differs from the Rust:
##
## - Upstream's graph is a `petgraph::StableGraph` with no data on its nodes
##   or edges. Here a node is its index and the graph is each node's list of
##   outgoing edges, in the order they were added. petgraph walks a node's
##   neighbours newest first, and so does `tarjanScc`: the order of the
##   strongly connected components, and of the nodes inside each, is the order
##   in which the type checker analyses the definitions, so it must match.
## - `names` is an `imbl::HashMap` upstream, cloned to undo the definitions of
##   a scope: a clone that costs nothing. A `Table` copy costs a copy of every
##   module function's name, so here a scope remembers how long the `undo` log
##   was (`mark`), and `restore` puts back what each `define` since replaced.
##   Only `define` changes `names` while walking the bodies.

import std/[options, tables]
import ./[ast, rust_enum, src_span]
import ./typ/error

type
  CallGraphNodeKind* = enum
    cgnFunction
    cgnModuleConstant

  CallGraphNode* = object
    case kind*: CallGraphNodeKind
    of cgnFunction: vFunction*: UntypedFunction
    of cgnModuleConstant: vModuleConstant*: UntypedModuleConstant

  CallGraphBuilder = object
    names: Table[string, Option[(int, SrcSpan)]]
    undo: seq[(string, Option[Option[(int, SrcSpan)]])]
      ## What each `define` replaced: the previous value, none if the name was new.
    graph: seq[seq[int]] ## The outgoing edges of each node, oldest first.
    currentFunction: int

# -- petgraph ------------------------------------------------------------------

proc tarjanScc(graph: seq[seq[int]]): seq[seq[int]] =
  ## petgraph's `tarjan_scc` (Pearce's iterative variant, written
  ## recursively as in the crate), on a graph whose neighbours are visited
  ## newest edge first, as `StableGraph::neighbors` does.
  ##
  ## Upstream keeps `rootindex: Option<NonZeroUsize>` per node: 0 here is
  ## `None`, which compares lower than every `Some`, as in Rust.
  var index = 1
  var componentCount = high(int)
  var rootIndex = newSeq[int](graph.len)
  var stack: seq[int]
  var components: seq[seq[int]]

  proc visit(v: int) =
    var vIsLocalRoot = true
    let vIndex = index
    rootIndex[v] = vIndex
    inc index
    for i in countdown(graph[v].high, 0):
      let w = graph[v][i]
      if rootIndex[w] == 0:
        visit(w)
      if rootIndex[w] < rootIndex[v]:
        rootIndex[v] = rootIndex[w]
        vIsLocalRoot = false

    if vIsLocalRoot:
      # Pop the stack and generate an SCC.
      var indexAdjustment = 1
      let c = componentCount
      var start = 0
      var position = stack.high
      while position >= 0:
        let w = stack[position]
        if rootIndex[v] > rootIndex[w]:
          start = position + 1
          break
        rootIndex[w] = c
        inc indexAdjustment
        dec position
      rootIndex[v] = c
      # Pushing the component root to the back right before getting rid of
      # it is somewhat ugly, but it lets it be included in the component.
      stack.add v
      components.add stack[start .. ^1]
      stack.setLen start
      # Backtrack index back to where it was before we ever encountered the component.
      index -= indexAdjustment
      dec componentCount
    else:
      # Stack is filled up when backtracking, unlike in Tarjan's original algorithm.
      stack.add v

  for n in 0 ..< graph.len:
    if rootIndex[n] == 0:
      visit(n)
  doAssert stack.len == 0
  components

# -- The builder ---------------------------------------------------------------

proc addNode(self: var CallGraphBuilder): int =
  self.graph.add @[]
  self.graph.high

proc registerModuleFunctionExistence(self: var CallGraphBuilder, function: UntypedFunction) =
  ## Add each function to the graph, storing the index of the node under the
  ## name of the function. Raises `TypeFailure`.
  doAssert function.name.isSome, "A module's function must be named"
  let name = function.name.get[1]
  let location = function.location

  let index = self.addNode()
  let previous = self.names.getOrDefault(name)
  let hadPrevious = name in self.names
  self.names[name] = some((index, location))

  if hadPrevious and previous.isSome:
    fail variant(Error, er, DuplicateName,
      locationA = location, locationB = previous.get[1], name = name)

proc registerModuleConstExistence(self: var CallGraphBuilder, constant: UntypedModuleConstant) =
  ## Add each constant to the graph, storing the index of the node under the
  ## name of the constant. Raises `TypeFailure`.
  let name = constant.name
  let location = constant.location

  let index = self.addNode()
  let previous = self.names.getOrDefault(name)
  let hadPrevious = name in self.names
  self.names[name] = some((index, location))

  if hadPrevious and previous.isSome:
    fail variant(Error, er, DuplicateName,
      locationA = location, locationB = previous.get[1], name = name)

proc define(self: var CallGraphBuilder, name: string) =
  let previous =
    if name in self.names: some(self.names[name]) else: none(Option[(int, SrcSpan)])
  self.undo.add (name, previous)
  self.names[name] = none((int, SrcSpan))

proc mark(self: CallGraphBuilder): int =
  ## Upstream's `let names = self.names.clone()`.
  self.undo.len

proc restore(self: var CallGraphBuilder, mark: int) =
  ## Upstream's `self.names = names`.
  while self.undo.len > mark:
    let (name, previous) = self.undo.pop
    if previous.isSome: self.names[name] = previous.get
    else: self.names.del name

proc referenced(self: var CallGraphBuilder, name: string) =
  # If we don't know what the target is then it's either a programmer
  # error to be detected later, or it's not a module function and as such
  # is not a value we are tracking.
  if name notin self.names:
    return
  # If the target is known but registered as None then it's local value
  # that shadows a module function.
  let target = self.names[name]
  if target.isNone:
    return
  self.graph[self.currentFunction].add target.get[0]

proc expression(self: var CallGraphBuilder, expression: UntypedExpr)
proc pattern(self: var CallGraphBuilder, pattern: UntypedPattern)
proc guard(self: var CallGraphBuilder, guard: UntypedClauseGuard)
proc constant(self: var CallGraphBuilder, constant: UntypedConstant)

proc statement(self: var CallGraphBuilder, statement: UntypedStatement) =
  case statement.kind
  of stExpression:
    self.expression(statement.vExpression)
  of stAssignment:
    template assignment: untyped = statement.vAssignment  # `let` would copy
    self.expression(assignment.value)
    self.pattern(assignment.pattern)
    if assignment.kind.kind == akAssert and assignment.kind.vAssert.message.isSome:
      self.expression(assignment.kind.vAssert.message.get)
  of stUse:
    template use: untyped = statement.vUse  # `let` would copy
    self.expression(use.call[])
    for assignment in use.assignments:
      self.pattern(assignment.pattern)
  of stAssert:
    template assertion: untyped = statement.vAssert  # `let` would copy
    self.expression(assertion.value)
    if assertion.message.isSome:
      self.expression(assertion.message.get)

proc statements(self: var CallGraphBuilder, statements: seq[UntypedStatement]) =
  let names = self.mark
  for statement in statements:
    self.statement(statement)
  self.restore names

proc bitArraySize(self: var CallGraphBuilder, size: BitArraySize[Unit]) =
  case size.kind
  of bsInt: discard
  of bsVariable: self.referenced(size.vVariable.name)
  of bsBinaryOperator:
    self.bitArraySize(size.vBinaryOperator.left[])
    self.bitArraySize(size.vBinaryOperator.right[])
  of bsBlock: self.bitArraySize(size.vBlock.inner[])

proc expression(self: var CallGraphBuilder, expression: UntypedExpr) =
  case expression.kind
  of ueInt, ueFloat, ueString: discard

  of ueTodo:
    if expression.vTodo.message.isSome:
      self.expression(expression.vTodo.message.get[])

  of uePanic:
    if expression.vPanic.message.isSome:
      self.expression(expression.vPanic.message.get[])

  of ueEcho:
    template v: untyped = expression.vEcho  # `let` would copy
    if v.expression.isSome:
      self.expression(v.expression.get[])
    if v.message.isSome:
      self.expression(v.message.get[])

  # Aha! A variable is being referenced.
  of ueVar:
    self.referenced(expression.vVar.name)

  of ueCall:
    self.expression(expression.vCall.fun[])
    for argument in expression.vCall.arguments:
      self.expression(argument.value)

  of uePipeline:
    for e in expression.vPipeline.expressions:
      self.expression(e)

  of ueTuple:
    for e in expression.vTuple.elements:
      self.expression(e)

  of ueBlock:
    let names = self.mark
    self.statements(expression.vBlock.statements)
    self.restore names

  of ueBinOp:
    self.expression(expression.vBinOp.left[])
    self.expression(expression.vBinOp.right[])

  of ueList:
    for element in expression.vList.elements:
      self.expression(element)
    if expression.vList.tail.isSome:
      self.expression(expression.vList.tail.get[])

  of ueNegateInt: self.expression(expression.vNegateInt.value[])
  of ueNegateBool: self.expression(expression.vNegateBool.value[])
  of ueTupleIndex: self.expression(expression.vTupleIndex.tupl[])
  of ueFieldAccess: self.expression(expression.vFieldAccess.container[])

  of ueBitArray:
    for segment in expression.vBitArray.segments:
      self.expression(segment.value[])
      for option in segment.options:
        if option.kind == baSize:
          self.expression(option.vSize.value[])

  of ueRecordUpdate:
    self.expression(expression.vRecordUpdate.record.base[])
    for argument in expression.vRecordUpdate.arguments:
      self.expression(argument.value)

  of ueFn:
    let names = self.mark
    for argument in expression.vFn.arguments:
      let name = argument.names.getVariableName
      if name.isSome:
        self.define(name.get)
    self.statements(expression.vFn.body)
    self.restore names

  of ueCase:
    template v: untyped = expression.vCase  # `let` would copy the whole case
    for subject in v.subjects:
      self.expression(subject)
    if v.clauses.isSome:
      for clause in v.clauses.get:
        let names = self.mark
        for pattern in clause.pattern:
          self.pattern(pattern)
        if clause.guard.isSome:
          self.guard(clause.guard.get)
        self.expression(clause.then)
        self.restore names

proc pattern(self: var CallGraphBuilder, pattern: UntypedPattern) =
  case pattern.kind
  of paDiscard, paInt, paFloat, paString, paInvalid: discard

  of paStringPrefix:
    let assignment = pattern.vStringPrefix.rightSideAssignment
    if assignment.kind == anVariable:
      self.define(assignment.vVariable)

  of paVariable:
    self.define(pattern.vVariable.name)

  of paTuple:
    for element in pattern.vTuple.elements:
      self.pattern(element)

  of paList:
    for element in pattern.vList.elements:
      self.pattern(element)
    if pattern.vList.tail.isSome:
      self.pattern(pattern.vList.tail.get.pattern)

  of paBitArraySize:
    self.bitArraySize(pattern.vBitArraySize)

  of paAssign:
    self.define(pattern.vAssign.name)
    self.pattern(pattern.vAssign.pattern[])

  of paConstructor:
    for argument in pattern.vConstructor.arguments:
      self.pattern(argument.value)

  of paBitArray:
    for segment in pattern.vBitArray.segments:
      for option in segment.options:
        if option.kind == baSize:
          self.pattern(option.vSize.value[])
      self.pattern(segment.value[])

proc guard(self: var CallGraphBuilder, guard: UntypedClauseGuard) =
  case guard.kind
  of cgInvalid: discard
  of cgBinaryOperator:
    self.guard(guard.vBinaryOperator.left[])
    self.guard(guard.vBinaryOperator.right[])
  of cgBlock: self.guard(guard.vBlock.value[])
  of cgNot: self.guard(guard.vNot.expression[])
  of cgVar: self.referenced(guard.vVar.name)
  of cgTupleIndex: self.guard(guard.vTupleIndex.tupl[])
  of cgFieldAccess: self.guard(guard.vFieldAccess.container[])
  of cgModuleSelect: self.referenced(guard.vModuleSelect.moduleName)
  of cgConstant: self.constant(guard.vConstant)

proc constant(self: var CallGraphBuilder, constant: UntypedConstant) =
  case constant.kind
  of coInt, coFloat, coString, coInvalid: discard

  of coVar:
    if constant.vVar.module.isNone:
      self.referenced(constant.vVar.name)

  of coTodo:
    if constant.vTodo.message.isSome:
      self.constant(constant.vTodo.message.get[])

  of coList:
    for element in constant.vList.elements:
      self.constant(element)
    if constant.vList.tail.isSome:
      self.constant(constant.vList.tail.get[])

  of coTuple:
    for element in constant.vTuple.elements:
      self.constant(element)

  of coRecord:
    if constant.vRecord.arguments.isSome:
      for argument in constant.vRecord.arguments.get:
        self.constant(argument.value)

  of coRecordUpdate:
    self.constant(constant.vRecordUpdate.record.base[])
    for argument in constant.vRecordUpdate.arguments:
      self.constant(argument.value)

  of coBitArray:
    for segment in constant.vBitArray.segments:
      for option in segment.options:
        if option.kind == baSize:
          self.constant(option.vSize.value[])
      self.constant(segment.value[])

  of coBinaryOperator:
    self.constant(constant.vBinaryOperator.left[])
    self.constant(constant.vBinaryOperator.right[])

proc registerReferencesConstant(self: var CallGraphBuilder, constant: UntypedModuleConstant) =
  let found = self.names.getOrDefault(constant.name)
  doAssert constant.name in self.names, "Constant must already have been registered as existing"
  doAssert found.isSome, "Constant must not be shadowed at module level"
  self.currentFunction = found.get[0]
  self.constant(constant.value[])

proc registerReferences(self: var CallGraphBuilder, function: UntypedFunction) =
  let names = self.mark
  doAssert function.name.isSome, "A module's function must be named"
  let name = function.name.get[1]
  doAssert name in self.names, "Function must already have been registered as existing"
  let found = self.names[name]
  doAssert found.isSome, "Function must not be shadowed at module level"
  self.currentFunction = found.get[0]
  for argument in function.arguments:
    let variable = argument.getVariableName
    if variable.isSome:
      self.define(variable.get)

  self.statements(function.body)

  self.restore names

proc intoDependencyOrder*(
    functions: sink seq[UntypedFunction], constants: sink seq[UntypedModuleConstant]
): seq[seq[CallGraphNode]] =
  ## Determine the order in which functions and constants should be compiled and if any
  ## mutually recursive functions need to be compiled together. Raises `TypeFailure`.
  var grapher = CallGraphBuilder()

  for function in functions:
    grapher.registerModuleFunctionExistence(function)

  for constant in constants:
    grapher.registerModuleConstExistence(constant)

  # Build the call graph between the module functions.
  for function in functions:
    grapher.registerReferences(function)

  for constant in constants:
    grapher.registerReferencesConstant(constant)

  # Determine the order in which the functions should be compiled by looking
  # at which other functions they depend on.
  let indices = tarjanScc(grapher.graph)

  # We got node indices back, so we need to map them back to the functions
  # they represent.
  var definitions: seq[CallGraphNode]
  var functions = functions
  var constants = constants
  for function in functions.mitems:
    definitions.add CallGraphNode(kind: cgnFunction, vFunction: move function)
  for constant in constants.mitems:
    definitions.add CallGraphNode(kind: cgnModuleConstant, vModuleConstant: move constant)
  var taken = newSeq[bool](definitions.len)

  for level in indices:
    var nodes: seq[CallGraphNode]
    for index in level:
      doAssert index < definitions.len, "Index out of bounds"
      doAssert not taken[index], "Function already taken"
      taken[index] = true
      nodes.add move definitions[index]
    result.add nodes
