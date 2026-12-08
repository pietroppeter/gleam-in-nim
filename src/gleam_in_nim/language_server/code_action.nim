## port-of: language-server/src/code_action.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/code_action.rs.

## Code actions: the fixes and refactors the editor offers for the code under
## the cursor or the selection.
##
## The port goes family by family (see the roadmap step *lsp-code-actions*).
## This file holds the shared parts and the actions ported so far; the
## engine's `codeActions` lists them in upstream's order.
##
## How this differs from the Rust:
##
## - A code action's changes are keyed by the module's path in the project
##   (upstream a file URI), as for rename.
## - The `assign unused Result` and `add extra parentheses` actions, which
##   upstream writes in `engine.rs`, are here with the others.

import std/[algorithm, options, sequtils, sets, strutils, tables, unicode]
import pkg/bigints
import ../[ast, located, rust_enum, src_span, strings, typ]
import ../parse/lexer
import ../typ/[fields, printer, type_printer]
import ../ast/visit
import ../typ/[error, module_interface]
import ../analyse/name
import ../build
import ./[edits, lib, reference]

type
  CodeActionKind* = enum
    ## `lsp_types::CodeActionKind`, the ones the actions use.
    cakQuickFix = "quickfix"
    cakRefactor = "refactor"
    cakRefactorExtract = "refactor.extract"
    cakRefactorInline = "refactor.inline"
    cakRefactorRewrite = "refactor.rewrite"

  DocumentChangeKind* = enum
    dcCreateFile
    dcRenameFile
    dcDeleteFile

  DocumentChange* = object
    ## The file operations of `lsp_types::DocumentChange`.
    kind*: DocumentChangeKind
    path*: string
    newPath*: string ## For a rename.

  CodeAction* = object
    ## `lsp_types::CodeAction`, the fields the actions set.
    title*: string
    kind*: Option[CodeActionKind]
    isPreferred*: Option[bool]
    changes*: Option[OrderedTable[string, seq[TextEdit]]] ## By the path of a module.
    documentChanges*: Option[seq[DocumentChange]]

  CodeActionParams* = object
    path*: string ## The module's path in the project (upstream the document's URI).
    range*: Range

  CodeActionBuilder* = object
    action: CodeAction

func newCodeActionBuilder*(title: string): CodeActionBuilder =
  CodeActionBuilder(action: CodeAction(title: title))

func kind*(self: CodeActionBuilder, kind: CodeActionKind): CodeActionBuilder =
  result = self
  result.action.kind = some(kind)

func changes*(self: CodeActionBuilder, path: string, edits: seq[TextEdit]): CodeActionBuilder =
  result = self
  var changes = result.action.changes.get(initOrderedTable[string, seq[TextEdit]]())
  changes[path] = edits
  result.action.changes = some(changes)

func documentChanges*(self: CodeActionBuilder, changes: seq[DocumentChange]): CodeActionBuilder =
  result = self
  result.action.documentChanges = some(changes)

func preferred*(self: CodeActionBuilder, isPreferred: bool): CodeActionBuilder =
  result = self
  result.action.isPreferred = some(isPreferred)

func pushTo*(self: CodeActionBuilder, actions: var seq[CodeAction]) =
  actions.add self.action

# -- Helpers --------------------------------------------------------------------------

func isWhitespace(c: char): bool = c in {' ', '\t', '\n', '\r', '\v', '\f'}

func countIndentation*(code: string, lineNumbers: LineNumbers, line: int): int =
  ## The indentation at the start of a line.
  var i = lineNumbers.lineStarts[line]
  while i < code.len and code[i] == ' ':
    inc result
    inc i

func nextNonwhitespace*(s: string, position: int): int =
  ## If the position points to whitespace, the next position that does not.
  result = position
  while result < s.len and s[result].isWhitespace: inc result

func previousNonwhitespace*(s: string, position: int): int =
  ## If the position points after whitespace, the previous position that does
  ## not.
  result = position
  while result > 0 and s[result - 1].isWhitespace: dec result

# -- Remove unused imports ------------------------------------------------------------

type
  UnusedImportKind = enum
    uiValueOrType
    uiModule
    uiModuleAlias

  UnusedImport = object
    kind: UnusedImportKind
    location: SrcSpan

func `<`(a, b: SrcSpan): bool = (a.start, a.stop) < (b.start, b.stop)

proc removeUnusedImports*(module: LspModule, lines: LineNumbers,
                          params: CodeActionParams): seq[CodeAction] =
  ## Code action to remove the unused imports of a module.
  if module.ast.definitions.imports.len == 0: return
  var edits = initTextEdits(lines)

  var unusedImports: seq[UnusedImport]
  for warning in module.ast.typeInfo.warnings:
    case warning.kind
    of waUnusedImportedValue:
      unusedImports.add UnusedImport(kind: uiValueOrType,
                                     location: warning.vUnusedImportedValue.location)
    of waUnusedType:
      if warning.vUnusedType.imported:
        unusedImports.add UnusedImport(kind: uiValueOrType, location: warning.vUnusedType.location)
    of waUnusedImportedModule:
      unusedImports.add UnusedImport(kind: uiModule,
                                     location: warning.vUnusedImportedModule.location)
    of waUnusedImportedModuleAlias:
      unusedImports.add UnusedImport(kind: uiModuleAlias,
                                     location: warning.vUnusedImportedModuleAlias.location)
    else: discard
  unusedImports.sort(proc (a, b: UnusedImport): int = cmp((a.location.start, a.location.stop),
                                                         (b.location.start, b.location.stop)))

  # Only when the cursor is over one of the unused imports.
  var hovering = false
  for i in unusedImports:
    if overlaps(params.range, edits.srcSpanToLspRange(i.location)): hovering = true
  if not hovering: return

  proc importedValues(importLocation: SrcSpan): seq[SrcSpan] =
    ## The spans of the unqualified values and types of the import, sorted.
    for `import` in module.ast.definitions.imports:
      if `import`.location.contains(importLocation.start):
        for t in `import`.unqualifiedTypes: result.add t.location
        for v in `import`.unqualifiedValues: result.add v.location
        result.sort(proc (a, b: SrcSpan): int = cmp(a.start, b.start))
        return

  proc isUnused(location: SrcSpan): bool =
    for i in unusedImports:
      if i.location == location: return true

  for i in unusedImports:
    case i.kind
    of uiModule, uiModuleAlias:
      # A module spanning a whole line goes with its newline.
      if lines.spansEntireLine(i.location):
        edits.delete(initSrcSpan(i.location.start, i.location.stop + 1))
      else:
        edits.delete(i.location)
    of uiValueOrType:
      # An unused value may be followed or preceded by a comma to remove too.
      let imported = importedValues(i.location)
      let index = imported.find(i.location)
      let isLast = index >= 0 and index == imported.len - 1
      let nextValue = if index >= 0 and index + 1 < imported.len: some(imported[index + 1])
                      else: none(SrcSpan)
      let previousValue = if index >= 1: some(imported[index - 1]) else: none(SrcSpan)
      let previousIsUnused = previousValue.isSome and isUnused(previousValue.get)
      if nextValue.isSome:
        # `import wibble.{unused,    used}`: up to the next one.
        edits.delete(initSrcSpan(i.location.start, nextValue.get.start))
      elif previousValue.isSome and isLast and not previousIsUnused:
        # `import wibble.{used,     unused}`: from the end of the previous one.
        edits.delete(initSrcSpan(previousValue.get.stop, i.location.stop))
      else:
        # The only item: the formatter removes the empty braces.
        edits.delete(i.location)

  newCodeActionBuilder("Remove unused imports").kind(cakRefactorRewrite)
    .changes(params.path, edits.edits).preferred(true).pushTo(result)

# -- Assign an unused Result to `_` (upstream in engine.rs) ---------------------------

proc codeActionUnusedValues*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                             actions: var seq[CodeAction]) =
  var unusedValues: seq[SrcSpan]
  for warning in module.ast.typeInfo.warnings:
    if warning.kind == waImplicitlyDiscardedResult:
      unusedValues.add warning.vImplicitlyDiscardedResult.location
  if unusedValues.len == 0: return
  # By start, longer spans first.
  unusedValues.sort(proc (a, b: SrcSpan): int =
    cmp((a.start, -(a.stop - a.start)), (b.start, -(b.stop - b.start))))

  var processed: seq[Range]
  for unused in unusedValues:
    let hoverRange = srcSpanToLspRange(unused, lines)
    # Not one inside a span already processed.
    var inside = false
    for previous in processed:
      if within(hoverRange, previous): inside = true
    if inside: continue
    if not within(params.range, hoverRange): continue
    let edit = TextEdit(range: srcSpanToLspRange(initSrcSpan(unused.start, unused.start), lines),
                        newText: "let _ = ")
    newCodeActionBuilder("Assign unused Result value to `_`").kind(cakQuickFix)
      .changes(params.path, @[edit]).preferred(true).pushTo(actions)
    processed.add hoverRange

# -- Discard an unused variable -------------------------------------------------------

proc discardUnusedVariable*(module: LspModule, lines: LineNumbers,
                            params: CodeActionParams): seq[CodeAction] =
  var edits = initTextEdits(lines)
  var found = false
  var location: SrcSpan
  var origin: VariableOrigin
  for warning in module.ast.typeInfo.warnings:
    if warning.kind == waUnusedVariable:
      let w = warning.vUnusedVariable
      # No action for generated variables.
      if within(params.range, edits.srcSpanToLspRange(w.location)) and
          not w.origin.isGenerated:
        found = true
        location = w.location
        origin = w.origin
        break
  if not found: return

  proc discardVariable(edits: var TextEdits, origin: VariableOrigin, location: SrcSpan) =
    case origin.syntax.kind
    of vsVariable: edits.insert(location.start, "_")
    of vsLabelShorthand: edits.insert(location.stop, " _")
    of vsAssignmentPattern:
      let l = origin.syntax.vAssignmentPattern.location
      edits.delete(initSrcSpan(l.start, l.stop))
    of vsGenerated: discard

  edits.discardVariable(origin, location)

  # The other alternatives of an alternative pattern (`[0, y] | [1, y]`):
  # the variable is unused, so its references are only those.
  let references = newFindVariableReferences(location, origin.name.get).findInModule(module.ast)
  for reference in references:
    let located = module.ast.findNode(reference.location.start)
    if located.isNone: continue
    let node = located.get
    case node.kind
    of loPattern:
      let pattern = node.vPattern
      case pattern.kind
      of paVariable:
        edits.discardVariable(pattern.vVariable.origin, pattern.vVariable.location)
      of paAssign:
        # `[1, 2] as tail`: from the end of the pattern to the end of the assign.
        edits.delete(initSrcSpan(pattern.vAssign.pattern[].location.stop,
                                 pattern.vAssign.location.stop))
      else: discard
    of loStringPrefixPatternPrefixAlias:
      edits.delete(node.vStringPrefixPatternPrefixAlias.location)
    of loStringPrefixPatternSuffix:
      edits.insert(node.vStringPrefixPatternSuffix.location.start, "_")
    else: discard

  newCodeActionBuilder("Discard unused variable").kind(cakQuickFix)
    .changes(params.path, edits.edits).preferred(true).pushTo(result)

# -- Add extra parentheses (upstream in engine.rs) ------------------------------------

proc codeActionFixDeprecatedPipe*(module: LspModule, lines: LineNumbers,
                                  params: CodeActionParams, actions: var seq[CodeAction]) =
  var deprecatedPipes: seq[SrcSpan]
  for warning in module.ast.typeInfo.warnings:
    if warning.kind == waPipeIntoCallWhichReturnsFunction:
      deprecatedPipes.add warning.vPipeIntoCallWhichReturnsFunction.location
  if deprecatedPipes.len == 0: return
  deprecatedPipes.sort(proc (a, b: SrcSpan): int =
    cmp((a.start, -(a.stop - a.start)), (b.start, -(b.stop - b.start))))
  for location in deprecatedPipes:
    let range = srcSpanToLspRange(location, lines)
    if not within(params.range, range): continue
    let edit = TextEdit(range: Range(start: range.stop, stop: range.stop), newText: "()")
    newCodeActionBuilder("Add extra parentheses").kind(cakQuickFix)
      .changes(params.path, @[edit]).preferred(true).pushTo(actions)

# -- Convert between documentation and regular comments -------------------------------

proc convertBetweenDocAndRegularComment*(module: LspModule, lines: LineNumbers,
                                         params: CodeActionParams): seq[CodeAction] =
  let code = module.code

  proc lineStart(line: int): Option[int] =
    if line >= 0 and line < lines.lineStarts.len: some(lines.lineStarts[line]) else: none(int)

  proc countLeadingSlashes(line: int): Option[int] =
    let start = lineStart(line)
    if start.isNone: return
    var count = 0
    var i = start.get
    while i < code.len:
      let c = code[i]
      if c == '/': inc count
      elif not c.isWhitespace or c == '\n' or count > 0: break
      inc i
    some(count)

  proc findCommentEdge(lineList: seq[int], numSlashes: int): Option[int] =
    ## The last line of the list that is part of the same comment.
    for line in lineList:
      let n = countLeadingSlashes(line)
      if n.isSome and n.get == numSlashes: result = some(line)
      else: break

  proc canBeModuleComment(startLine, endLine: int): bool =
    let start = lineStart(startLine)
    if start.isNone: return false
    let next = lineStart(endLine + 1)
    previousNonwhitespace(code, start.get) == 0 and
      (next.isNone or next.get in module.extra.emptyLines)

  proc canHaveDocComment(endLine: int): bool =
    ## Whether the comment is before something that can be documented.
    let position = lineStart(endLine + 1)
    if position.isNone: return false
    let nextNode = nextNonwhitespace(code, position.get)
    let definitions = module.ast.definitions
    for function in definitions.functions:
      if function.location.contains(nextNode): return true
    for constant in definitions.constants:
      if constant.location.contains(nextNode): return true
    for alias in definitions.typeAliases:
      if alias.location.contains(nextNode): return true
    for customType in definitions.customTypes:
      if customType.location.contains(nextNode): return true
      for constructor in customType.constructors:
        if constructor.location.contains(nextNode): return true
        for argument in constructor.arguments:
          if argument.label.isSome and argument.label.get[0].contains(nextNode): return true
    false

  let line = params.range.start.line
  let numSlashes = countLeadingSlashes(line)
  if numSlashes.isNone: return
  let n = numSlashes.get
  if n notin 2 .. 4: return

  var before: seq[int]
  for l in countdown(line - 1, 0): before.add l
  var after: seq[int]
  for l in line + 1 ..< lines.lineStarts.len + 1: after.add l
  let startLine = findCommentEdge(before, n).get(line)
  let endLine = findCommentEdge(after, n).get(line)
  if params.range.stop.line > endLine: return

  var comment: string
  if n == 2 and canBeModuleComment(startLine, endLine): comment = "////"
  elif n == 2 and canHaveDocComment(endLine): comment = "///"
  elif n in {3, 4}: comment = "//"
  else: return

  var edits = initTextEdits(lines)
  for l in startLine .. endLine:
    let start = lineStart(l)
    if start.isNone: return
    let s = nextNonwhitespace(code, start.get)
    edits.replace(initSrcSpan(s, s + n), comment)

  let actionName = if comment == "//": "Convert to regular comment"
                   else: "Convert to documentation comment"
  newCodeActionBuilder(actionName).kind(cakRefactorRewrite)
    .changes(params.path, edits.edits).pushTo(result)

# -- Convert an Int to a different base -----------------------------------------------

type
  Base = enum
    bBinary
    bOctal
    bDecimal
    bHexadecimal

  ConvertIntToDifferentBase = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    int: Option[(SrcSpan, Base, BigInt)]

func formatIntWithThousandsSeparator(int: BigInt): string =
  let digits = $int
  if int <= initBigInt(9999): return digits
  # Chunks of three digits from the right, joined by `_`.
  var i = digits.len
  var chunks: seq[string]
  while i > 0:
    chunks.insert digits[max(0, i - 3) ..< i]
    i -= 3
  chunks.join("_")

proc insertInt(self: ConvertIntToDifferentBase, stringValue: string, intValue: BigInt,
               location: SrcSpan) =
  let value = stringValue.strip(trailing = false, chars = {'-'})
  let base =
    if value.startsWith("0b"): bBinary
    elif value.startsWith("0o"): bOctal
    elif value.startsWith("0x"): bHexadecimal
    else: bDecimal
  self.int = some((location, base, intValue))

proc hovers(self: ConvertIntToDifferentBase, location: SrcSpan): bool =
  within(self.params.range, self.edits.srcSpanToLspRange(location))

method visitTypedFunction*(self: ConvertIntToDifferentBase, fun: TypedFunction) =
  # Only the function the cursor is in.
  if self.hovers(fun.fullLocation): procCall Visit(self).visitTypedFunction(fun)

method visitTypedExpr*(self: ConvertIntToDifferentBase, expr: TypedExpr) =
  if self.hovers(expr.location): procCall Visit(self).visitTypedExpr(expr)

method visitTypedPattern*(self: ConvertIntToDifferentBase, pattern: TypedPattern) =
  if self.hovers(pattern.location): procCall Visit(self).visitTypedPattern(pattern)

method visitTypedConstant*(self: ConvertIntToDifferentBase, constant: TypedConstant) =
  if self.hovers(constant.location): procCall Visit(self).visitTypedConstant(constant)

method visitTypedExprInt*(self: ConvertIntToDifferentBase, node: TypedExprInt) =
  if self.hovers(node.location): self.insertInt(node.value, node.intValue, node.location)

method visitTypedConstantInt*(self: ConvertIntToDifferentBase, node: ConstantInt) =
  if self.hovers(node.location): self.insertInt(node.value, node.intValue, node.location)

method visitTypedPatternInt*(self: ConvertIntToDifferentBase, node: PatternInt) =
  if self.hovers(node.location): self.insertInt(node.value, node.intValue, node.location)

method visitTypedBitArraySizeInt*(self: ConvertIntToDifferentBase, node: BitArraySizeInt) =
  if self.hovers(node.location): self.insertInt(node.value, node.intValue, node.location)

proc convertIntToDifferentBase*(module: LspModule, lines: LineNumbers,
                                params: CodeActionParams): seq[CodeAction] =
  let self = ConvertIntToDifferentBase(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.int.isNone: return
  let (location, base, value) = self.int.get
  let missingBases =
    case base
    of bBinary: [bDecimal, bOctal, bHexadecimal]
    of bOctal: [bDecimal, bBinary, bHexadecimal]
    of bDecimal: [bBinary, bOctal, bHexadecimal]
    of bHexadecimal: [bDecimal, bBinary, bOctal]
  let isNegative = value < initBigInt(0)
  let int = if isNegative: -value else: value
  for b in missingBases:
    let minus = if isNegative: "-" else: ""
    let converted =
      case b
      of bBinary: minus & "0b" & int.toString(2)
      of bOctal: minus & "0o" & int.toString(8)
      of bHexadecimal: minus & "0x" & int.toString(16).toLowerAscii
      of bDecimal: minus & formatIntWithThousandsSeparator(int)
    self.edits.replace(location, converted)
    newCodeActionBuilder("Convert to `" & converted & "`").kind(cakRefactorRewrite)
      .changes(params.path, self.edits.edits).preferred(false).pushTo(result)
    self.edits.edits = @[]

# -- Remove all echos -----------------------------------------------------------------

type RemoveEchos = ref object of Visit
  module: LspModule
  edits: TextEdits
  params: CodeActionParams
  isHoveringEcho: bool
  echoSpansToDelete: seq[SrcSpan]
  # The two latest pipeline steps, to delete an echo inside a pipeline.
  latestPipeStep: Option[SrcSpan]
  secondToLatestPipeStep: Option[SrcSpan]

proc visitFunctionStatements(self: RemoveEchos, statements: seq[TypedStatement]) =
  for i, statement in statements:
    let isLast = i == statements.len - 1
    # An echo used as a statement to print a literal or a variable goes with
    # what it prints, unless it is the last statement (that would change the
    # function's type).
    if statement.kind == stExpression and statement.vExpression.kind == teEcho and not isLast:
      let echo = statement.vExpression.vEcho
      if echo.expression.isSome and
          (echo.expression.get[].isLiteral or echo.expression.get[].isVar):
        if within(self.params.range, self.edits.srcSpanToLspRange(echo.location)):
          self.isHoveringEcho = true
        # Up to the next statement, or to the first comment before it (for a
        # comment the start of its content is recorded: 2 back for the `//`).
        let nextStart = statements[i + 1].location.start
        let comment = self.module.extra.firstCommentBetween(echo.location.stop, nextStart)
        let stop = if comment.isSome: comment.get.start - 2 else: nextStart
        self.echoSpansToDelete.add initSrcSpan(echo.location.start, stop)
        continue
    self.visitTypedStatement(statement)

method visitTypedFunction*(self: RemoveEchos, fun: TypedFunction) =
  self.visitFunctionStatements(fun.body)

method visitTypedExprFn*(self: RemoveEchos, node: TypedExprFn) =
  self.visitFunctionStatements(node.body)

method visitTypedExprEcho*(self: RemoveEchos, node: TypedExprEcho) =
  # Hovering the expression printed counts too: `location` covers it.
  if within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    self.isHoveringEcho = true

  # The message goes too.
  if node.message.isSome:
    let start = if node.expression.isSome: node.expression.get[].location.stop
                else: node.location.start + 4
    self.echoSpansToDelete.add initSrcSpan(start, node.location.stop)

  if node.expression.isSome:
    # Everything up to the expression.
    self.echoSpansToDelete.add initSrcSpan(node.location.start,
                                           node.expression.get[].location.start)
  else:
    # In a pipeline: from the end of the step before the echo to the end of
    # the keyword (`wibble |> echo |> wobble`).
    var preceding = self.latestPipeStep
    if preceding.isSome and preceding.get == node.location: preceding = none(SrcSpan)
    if preceding.isNone: preceding = self.secondToLatestPipeStep
    if preceding.isSome:
      self.echoSpansToDelete.add initSrcSpan(preceding.get.stop, node.location.start + 4)

  procCall Visit(self).visitTypedExprEcho(node)

method visitTypedPipelineAssignment*(self: RemoveEchos, assignment: TypedPipelineAssignment) =
  if self.latestPipeStep.isSome:
    self.secondToLatestPipeStep = self.latestPipeStep
  self.latestPipeStep = some(assignment.location)
  procCall Visit(self).visitTypedPipelineAssignment(assignment)

proc removeEchos*(module: LspModule, lines: LineNumbers,
                  params: CodeActionParams): seq[CodeAction] =
  let self = RemoveEchos(module: module, edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  # Only when the cursor is over one of the echos.
  if not self.isHoveringEcho: return
  for span in self.echoSpansToDelete: self.edits.delete(span)
  newCodeActionBuilder("Remove all `echo`s from this module").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Fix a binary operation -----------------------------------------------------------

type FixBinaryOperation = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  fix: Option[(SrcSpan, BinOp)]

proc tryFix(self: FixBinaryOperation, left, right: Type, operator: BinOp, operatorStart: int) =
  let operatorLocation = initSrcSpan(operatorStart, operatorStart + operator.size)
  if operator.isIntOperator and left.isFloat and right.isFloat:
    let fix = operator.floatEquivalent
    self.fix = if fix.isSome: some((operatorLocation, fix.get)) else: none((SrcSpan, BinOp))
  elif operator.isFloatOperator and left.isInt and right.isInt:
    let fix = operator.intEquivalent
    self.fix = if fix.isSome: some((operatorLocation, fix.get)) else: none((SrcSpan, BinOp))
  elif operator == boAddInt and left.isString and right.isString:
    self.fix = some((operatorLocation, boConcatenate))

method visitTypedClauseGuardBinOp*(self: FixBinaryOperation,
                                   node: ClauseGuardBinaryOperator[Type]) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  self.tryFix(node.left[].typ, node.right[].typ, node.operator, node.operatorStart)
  procCall Visit(self).visitTypedClauseGuardBinOp(node)

method visitTypedExprBinOp*(self: FixBinaryOperation, node: TypedExprBinOp) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  self.tryFix(node.left[].typ, node.right[].typ, node.operator, node.operatorStart)
  procCall Visit(self).visitTypedExprBinOp(node)

proc fixBinaryOperation*(module: LspModule, lines: LineNumbers,
                         params: CodeActionParams): seq[CodeAction] =
  let self = FixBinaryOperation(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.fix.isNone: return
  let (location, replacement) = self.fix.get
  self.edits.replace(location, replacement.name)
  newCodeActionBuilder("Use `" & replacement.name & "`").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Fix a truncated bit array segment ------------------------------------------------

type FixTruncatedBitArraySegment = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  truncation: Option[BitArraySegmentTruncation]

method visitTypedExprBitArraySegment*(self: FixTruncatedBitArraySegment,
                                      segment: TypedExprBitArraySegment) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(segment.location)): return
  let truncation = segment.checkForTruncatedValue
  if truncation.isSome: self.truncation = truncation
  procCall Visit(self).visitTypedExprBitArraySegment(segment)

proc fixTruncatedBitArraySegment*(module: LspModule, lines: LineNumbers,
                                  params: CodeActionParams): seq[CodeAction] =
  let self = FixTruncatedBitArraySegment(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.truncation.isNone: return
  let truncation = self.truncation.get
  let replacement = $truncation.truncatedInto
  self.edits.replace(truncation.valueLocation, replacement)
  newCodeActionBuilder("Replace with `" & replacement & "`").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Remove opaque from a private type ------------------------------------------------

type RemovePrivateOpaque = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  opaqueSpan: Option[SrcSpan]

method visitTypedCustomType*(self: RemovePrivateOpaque, customType: TypedCustomType) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(customType.location)): return
  if customType.opaque and customType.publicity.isPrivate:
    self.opaqueSpan = some(initSrcSpan(customType.location.start, customType.location.start + 7))

proc removePrivateOpaque*(module: LspModule, lines: LineNumbers,
                          params: CodeActionParams): seq[CodeAction] =
  let self = RemovePrivateOpaque(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.opaqueSpan.isNone: return
  self.edits.delete(self.opaqueSpan.get)
  newCodeActionBuilder("Remove opaque from private type").kind(cakQuickFix)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Use label shorthand syntax -------------------------------------------------------

type UseLabelShorthandSyntax = ref object of Visit
  edits: TextEdits
  params: CodeActionParams

method visitTypedCallArg*(self: UseLabelShorthandSyntax, arg: TypedCallArg) =
  let isSelected = overlaps(self.edits.srcSpanToLspRange(arg.location), self.params.range)
  if isSelected and arg.label.isSome and arg.value.kind == teVar and
      not arg.usesLabelShorthand and arg.label.get == arg.value.vVar.name:
    self.edits.delete(arg.value.vVar.location)
  procCall Visit(self).visitTypedCallArg(arg)

method visitTypedPatternCallArg*(self: UseLabelShorthandSyntax, arg: CallArg[TypedPattern]) =
  let isSelected = overlaps(self.edits.srcSpanToLspRange(arg.location), self.params.range)
  if isSelected and arg.label.isSome and arg.value.kind == paVariable and
      not arg.usesLabelShorthand and arg.label.get == arg.value.vVariable.name:
    self.edits.delete(arg.value.vVariable.location)
  procCall Visit(self).visitTypedPatternCallArg(arg)

proc useLabelShorthandSyntax*(module: LspModule, lines: LineNumbers,
                              params: CodeActionParams): seq[CodeAction] =
  let self = UseLabelShorthandSyntax(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.edits.edits.len == 0: return
  newCodeActionBuilder("Use label shorthand syntax").kind(cakRefactor)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Convert `let assert` and an inexhaustive `let` to a case --------------------------

type
  CaseClause = object
    pattern: string
    expression: string

  PatternVariableFinder = ref object of Visit
    patternVariables: seq[string]

method visitTypedPatternVariable*(self: PatternVariableFinder, node: PatternVariable[Type]) =
  self.patternVariables.add node.name

method visitTypedPatternAssign*(self: PatternVariableFinder, node: PatternAssign[Type]) =
  self.patternVariables.add node.name
  procCall Visit(self).visitTypedPatternAssign(node)

method visitTypedPatternStringPrefix*(self: PatternVariableFinder, node: PatternStringPrefix) =
  if node.leftSideAssignment.isSome: self.patternVariables.add node.leftSideAssignment.get.name
  if node.rightSideAssignment.kind == anVariable:
    self.patternVariables.add node.rightSideAssignment.vVariable

proc findVariablesInPattern(pattern: TypedPattern): seq[string] =
  let finder = PatternVariableFinder()
  finder.visitTypedPattern(pattern)
  finder.patternVariables

func codeAt(code: string, span: SrcSpan): string = code[span.start ..< span.stop]

func printCaseExpression(indentSize: int, subject: string, clauses: seq[CaseClause],
                         buffer: var string) =
  let indent = " ".repeat(indentSize)
  buffer.add "case " & subject & " {"
  for clause in clauses:
    # Each clause one level deeper than the case.
    buffer.add "\n" & indent & "  " & clause.pattern & " -> " & clause.expression
  # With no clauses the closing brace is on the same line.
  if clauses.len > 0: buffer.add "\n" & indent
  buffer.add '}'

func assignedName(variables: seq[string]): string =
  case variables.len
  of 0: "_"
  of 1: variables[0]
  else: "#(" & variables.join(", ") & ")"

type LetAssertToCase = ref object of Visit
  module: LspModule
  params: CodeActionParams
  actions: seq[CodeAction]
  edits: TextEdits

method visitTypedAssignment*(self: LetAssertToCase, assignment: TypedAssignment) =
  let assignmentRange = self.edits.srcSpanToLspRange(assignment.location)
  let assignmentStartRange = self.edits.srcSpanToLspRange(
    initSrcSpan(assignment.location.start, assignment.value.location.start))
  self.visitTypedExpr(assignment.value)

  # Only over the statement, and (for nested ones) between `let` and `=`.
  if not (within(self.params.range, assignmentRange) and
          overlaps(self.params.range, assignmentStartRange)):
    return
  # Only for `let assert`.
  if assignment.kind.kind != akAssert: return
  let message = assignment.kind.vAssert.message

  let expr = self.module.code.codeAt(assignment.value.location)
  let pattern = self.module.code.codeAt(assignment.pattern.location)
  let range = self.edits.srcSpanToLspRange(assignment.location)
  let assigned = assignedName(findVariablesInPattern(assignment.pattern))

  var newText = "let " & assigned & " = "
  let panicMessage = if message.isSome:
                       "panic as " & self.module.code.codeAt(message.get.location)
                     else: "panic"
  let clauses = @[
    # `_` is not an expression: with no variables bound, the clause gives Nil.
    CaseClause(pattern: pattern, expression: if assigned == "_": "Nil" else: assigned),
    CaseClause(pattern: "_", expression: panicMessage)]
  printCaseExpression(range.start.character, expr, clauses, newText)

  newCodeActionBuilder("Convert to case").kind(cakRefactorRewrite)
    .changes(self.params.path, @[TextEdit(range: range, newText: newText)])
    .preferred(false).pushTo(self.actions)

proc letAssertToCase*(module: LspModule, lines: LineNumbers,
                      params: CodeActionParams): seq[CodeAction] =
  let self = LetAssertToCase(module: module, params: params, edits: initTextEdits(lines))
  self.visitTypedModule(module.ast.definitions)
  self.actions

proc codeActionInexhaustiveLetToCase*(module: LspModule, lines: LineNumbers,
                                      params: CodeActionParams, errors: seq[Error],
                                      actions: var seq[CodeAction]) =
  ## `errors` are the type errors of the module in the last compile.
  for error in errors:
    if error.kind != erInexhaustiveLetAssignment: continue
    let location = error.vInexhaustiveLetAssignment.location
    let missing = error.vInexhaustiveLetAssignment.missing
    var textEdits = initTextEdits(lines)
    if not within(params.range, textEdits.srcSpanToLspRange(location)): continue

    let found = module.ast.findNode(location.start)
    if found.isNone or found.get.kind != loStatement: continue
    let statement = found.get.vStatement
    if statement.kind != stAssignment: continue
    let assignment = statement.vAssignment[]
    if assignment.kind.kind != akLet: continue

    let expr = module.code.codeAt(assignment.value.location)
    let patternCode = module.code.codeAt(assignment.pattern.location)
    let range = textEdits.srcSpanToLspRange(assignment.location)
    let assigned = assignedName(findVariablesInPattern(assignment.pattern))

    var newText = "let " & assigned & " = "
    var clauses = @[CaseClause(pattern: patternCode,
                               expression: if assigned == "_": "Nil" else: assigned)]
    for pattern in missing: clauses.add CaseClause(pattern: pattern, expression: "todo")
    printCaseExpression(range.start.character, expr, clauses, newText)

    textEdits.replace(assignment.location, newText)
    newCodeActionBuilder("Convert to case").kind(cakQuickFix)
      .changes(params.path, textEdits.edits).preferred(true).pushTo(actions)

# -- Add missing patterns -------------------------------------------------------------

proc codeActionAddMissingPatterns*(module: LspModule, lines: LineNumbers,
                                   params: CodeActionParams, errors: seq[Error],
                                   actions: var seq[CodeAction]) =
  for error in errors:
    if error.kind != erInexhaustiveCaseExpression: continue
    let location = error.vInexhaustiveCaseExpression.location
    let missing = error.vInexhaustiveCaseExpression.missing
    var edits = initTextEdits(lines)
    let range = edits.srcSpanToLspRange(location)
    if not within(params.range, range): continue

    let found = module.ast.findNode(location.start)
    if found.isNone or found.get.kind != loExpression or
        found.get.vExpression.expression.kind != teCase: continue
    let caseExpr = found.get.vExpression.expression.vCase

    let indent = " ".repeat(countIndentation(module.code, lines, range.start.line))
    # After the last clause, or before the closing brace when there is none.
    let insertAt = if caseExpr.clauses.len > 0: caseExpr.clauses[^1].location.stop
                   else: location.stop - 1
    for pattern in missing:
      edits.insert(insertAt, "\n" & indent & "  " & pattern & " -> todo")

    # `case True {}` gets its closing brace on a line of its own.
    if caseExpr.clauses.len == 0:
      let lastSubjectEnd = caseExpr.subjects[^1].location.stop
      # The opening brace, counting characters as upstream does.
      var startBraceLocation = lastSubjectEnd
      for r in module.code[lastSubjectEnd .. ^1].runes:
        inc startBraceLocation
        if r == Rune('{'): break
      # What is blank between the last comment (or the brace) and the insertion.
      let comment = module.extra.lastCommentBetween(startBraceLocation, insertAt)
      let deletionStart = if comment.isSome: comment.get.stop else: startBraceLocation
      edits.delete(initSrcSpan(deletionStart, insertAt))
      edits.insert(insertAt, "\n" & indent)

    newCodeActionBuilder("Add missing patterns").kind(cakQuickFix)
      .changes(params.path, edits.edits).preferred(true).pushTo(actions)

# -- Collapse a nested case -----------------------------------------------------------

func singleExpression(expression: TypedExpr): Option[TypedExpr] =
  ## The expression, or the single expression of a block holding only it.
  case expression.kind
  of teBlock:
    let statements = expression.vBlock.statements
    if statements.len != 1: return none(TypedExpr)
    if statements[0].kind == stExpression: singleExpression(statements[0].vExpression)
    else: none(TypedExpr)
  else: some(expression)

type
  Collapsed = object
    outerClauseSpan: SrcSpan ## The whole clause being collapsed.
    outerGuard: Option[TypedClauseGuard]
    matchedVariable: BoundVariable ## The variable the nested case matches on.
    matchedPatternSpan: SrcSpan ## The pattern bringing it in scope.
    innerClauses: seq[TypedClause]

  CollapseNestedCase = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    collapsed: Option[Collapsed]

proc flattenClause(self: CollapseNestedCase, clause: TypedClause): Option[Collapsed] =
  ## The clause can be flattened when it brings variables in scope and is a
  ## single case expression on one of them, with the cursor over the pattern
  ## or the nested case's subject.
  if clause.alternativePatterns.len > 0: return
  let then = singleExpression(clause.then)
  if then.isNone or then.get.kind != teCase: return
  let nested = then.get.vCase
  if nested.subjects.len != 1 or nested.subjects[0].kind != teVar: return
  let name = nested.subjects[0].vVar.name

  var variable = none(BoundVariable)
  for pattern in clause.pattern:
    for v in pattern.boundVariables:
      if variable.isNone and v.variableName == name: variable = some(v)
  if variable.isNone: return

  let patternLocation = clause.pattern[0].location.merge(clause.pattern[^1].location)
  let triggerLocation = patternLocation.merge(nested.subjects[^1].location)
  if within(self.params.range, self.edits.srcSpanToLspRange(triggerLocation)):
    some(Collapsed(outerClauseSpan: clause.location, outerGuard: clause.guard,
                   matchedVariable: variable.get, matchedPatternSpan: patternLocation,
                   innerClauses: nested.clauses))
  else:
    none(Collapsed)

method visitTypedClause*(self: CollapseNestedCase, clause: TypedClause) =
  let collapsed = self.flattenClause(clause)
  if collapsed.isSome:
    # The cursor cannot be over another one.
    self.collapsed = collapsed
    return
  procCall Visit(self).visitTypedClause(clause)

proc collapseNestedCase*(module: LspModule, lines: LineNumbers,
                         params: CodeActionParams): seq[CodeAction] =
  let self = CollapseNestedCase(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.collapsed.isNone: return
  let c = self.collapsed.get
  let patternText = module.code.codeAt(c.matchedPatternSpan)
  let matchedVariableSpan = c.matchedVariable.location

  # The outer pattern with the variable replaced by an inner pattern
  # (`Ok(a)` and `1` give `Ok(1)`); alternatives cannot nest, so `2 | 3`
  # becomes `Ok(2) | Ok(3)` further down.
  proc patternWithVariable(content: string): string =
    var newContent = content
    var newPattern = patternText
    case c.matchedVariable.name.kind
    of bvRegular, bvListTail:
      let trimmed = newContent.strip
      let isLiteralList = trimmed.startsWith("[") and trimmed.endsWith("]")
      let isDiscard = trimmed == "_"
      var spanToReplace = matchedVariableSpan
      if c.matchedVariable.name.kind == bvListTail and (isLiteralList or isDiscard):
        # `..rest` cannot take `[]` or `_`: the list's items replace the tail.
        if trimmed.len >= 2: newContent = trimmed[1 ..< trimmed.len - 1]
        spanToReplace = c.matchedVariable.name.vListTail.tailLocation
      let startOfPattern = spanToReplace.start - c.matchedPatternSpan.start
      let endOfPattern = startOfPattern + (spanToReplace.stop - spanToReplace.start)
      newPattern = newPattern[0 ..< startOfPattern] & newContent & newPattern[endOfPattern .. ^1]
    of bvShorthandLabel:
      # `username:` keeps its label: the pattern goes after it.
      let at = matchedVariableSpan.stop - c.matchedPatternSpan.start
      newPattern = newPattern[0 ..< at] & " " & newContent & newPattern[at .. ^1]
    newPattern

  var newClauses: seq[string]
  for clause in c.innerClauses:
    let references = newFindVariableReferences(matchedVariableSpan,
                                               c.matchedVariable.variableName).find(clause.then)
    var alternatives: seq[string]
    for patterns in @[clause.pattern] & clause.alternativePatterns:
      var patternCode = module.code.codeAt(patterns[0].location)
      if references.len > 0:
        patternCode = patternCode & " as " & c.matchedVariable.variableName
      alternatives.add patternWithVariable(patternCode)
    let newPatterns = alternatives.join(" | ")

    let clauseCode = module.code.codeAt(clause.then.location)
    var guardCode = ""
    if c.outerGuard.isSome and clause.guard.isSome:
      var outerCode = module.code.codeAt(c.outerGuard.get.location)
      var innerCode = module.code.codeAt(clause.guard.get.location)
      if boAnd.precedence > c.outerGuard.get.precedence: outerCode = "{ " & outerCode & " }"
      if boAnd.precedence > clause.guard.get.precedence: innerCode = "{ " & innerCode & " }"
      guardCode = " if " & outerCode & " && " & innerCode
    elif c.outerGuard.isSome:
      guardCode = " if " & module.code.codeAt(c.outerGuard.get.location)
    elif clause.guard.isSome:
      guardCode = " if " & module.code.codeAt(clause.guard.get.location)
    newClauses.add newPatterns & guardCode & " -> " & clauseCode

  let indentation = " ".repeat(self.edits.srcSpanToLspRange(c.outerClauseSpan).start.character)
  self.edits.replace(c.outerClauseSpan, newClauses.join("\n" & indentation))
  newCodeActionBuilder("Collapse nested case").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Merge case branches --------------------------------------------------------

type
  MergeableBranches = object
    bodyToKeep: SrcSpan ## The body kept for every merged branch.
    finalBody: SrcSpan ## The body of the last merged branch, where it goes.
    patternsToMerge: seq[SrcSpan]

  MergeCaseBranches = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    patternsToMerge: Option[MergeableBranches]

proc clausesCanBeMerged(one, other: TypedClause): bool =
  ## Two clauses merge when neither has a guard, they bind the same variables
  ## with the same types, and their bodies are the same (or one is a `todo`).
  if one.guard.isSome or other.guard.isSome: return false
  var variablesOne, variablesOther: Table[string, Type]
  for v in one.boundVariables: variablesOne[v.variableName] = v.typ
  for v in other.boundVariables: variablesOther[v.variableName] = v.typ
  for name, typ in variablesOne:
    if name notin variablesOther or not variablesOther[name].sameAs(typ): return false
  for name in variablesOther.keys:
    if name notin variablesOne: return false
  one.then.isTodoWithNoMessage or other.then.isTodoWithNoMessage or
    one.then.syntacticallyEq(other.then)

proc selectMergeableBranches(self: MergeCaseBranches,
                             clauses: seq[TypedClause]): Option[MergeableBranches] =
  # The clauses the selection touches, even partially, from the first one.
  var i = 0
  while i < clauses.len and
      not overlaps(self.params.range, self.edits.srcSpanToLspRange(clauses[i].location)):
    inc i
  if i == clauses.len: return
  var reference = clauses[i]
  var patterns = @[reference.patternLocation]
  var finalBody = reference.then.location
  inc i
  while i < clauses.len and
      overlaps(self.params.range, self.edits.srcSpanToLspRange(clauses[i].location)):
    let clause = clauses[i]
    if not clausesCanBeMerged(reference, clause): break
    patterns.add clause.patternLocation
    finalBody = clause.then.location
    # The body kept is the reference's: skip `todo`s when there is better.
    if reference.then.isTodoWithNoMessage: reference = clause
    inc i
  if patterns.len >= 2:
    some(MergeableBranches(finalBody: finalBody, bodyToKeep: reference.then.location,
                           patternsToMerge: patterns))
  else:
    none(MergeableBranches)

method visitTypedExprCase*(self: MergeCaseBranches, node: TypedExprCase) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  let selected = self.selectMergeableBranches(node.clauses)
  if selected.isSome: self.patternsToMerge = selected
  # A case nested in a branch may be the one to merge.
  procCall Visit(self).visitTypedExprCase(node)

proc mergeCaseBranches*(module: LspModule, lines: LineNumbers,
                        params: CodeActionParams): seq[CodeAction] =
  let self = MergeCaseBranches(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.patternsToMerge.isNone: return
  let m = self.patternsToMerge.get
  for i in 0 ..< m.patternsToMerge.len - 1:
    self.edits.replace(initSrcSpan(m.patternsToMerge[i].stop, m.patternsToMerge[i + 1].start),
                       " | ")
  self.edits.replace(m.finalBody, module.code.codeAt(m.bodyToKeep))
  newCodeActionBuilder("Merge case branches").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Remove unreachable clauses -------------------------------------------------

type
  RemoveUnreachableCaseClauses = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    unreachableClauses: HashSet[SrcSpan] ## Patterns the checker found unreachable.
    clausesToDelete: seq[SrcSpan]

func multiPatternLocation(alternative: seq[TypedPattern]): SrcSpan =
  ## The span of one alternative, from its first subject's pattern to its last.
  let start = if alternative.len > 0: alternative[0].location.start else: 0
  let stop = if alternative.len > 0: alternative[^1].location.stop else: 0
  initSrcSpan(start, stop)

method visitTypedExprCase*(self: RemoveUnreachableCaseClauses, node: TypedExprCase) =
  var isHoveringClause = false
  for clause in node.clauses:
    if within(self.params.range, self.edits.srcSpanToLspRange(clause.patternLocation)):
      isHoveringClause = true
  # The unreachable branch may be in a nested case.
  if not isHoveringClause:
    procCall Visit(self).visitTypedExprCase(node)
    return

  for clause in node.clauses:
    var allPatternsAreUnreachable = true
    var unreachablePatterns: seq[SrcSpan]
    var previousPatternEnd = none(int)
    var allPreviousPatternsWereDeleted = true
    for pattern in @[clause.pattern] & clause.alternativePatterns:
      let patternLocation = multiPatternLocation(pattern)
      if patternLocation in self.unreachableClauses:
        # From the end of the previous alternative to the end of this one.
        unreachablePatterns.add:
          if previousPatternEnd.isSome: initSrcSpan(previousPatternEnd.get, patternLocation.stop)
          else: patternLocation
      else:
        # The bar left after deleted alternatives goes too.
        if allPreviousPatternsWereDeleted and previousPatternEnd.isSome:
          self.clausesToDelete.add initSrcSpan(previousPatternEnd.get, patternLocation.start)
        allPreviousPatternsWereDeleted = false
        allPatternsAreUnreachable = false
      previousPatternEnd =
        if pattern.len > 0: some(pattern[^1].location.stop) else: none(int)
    if allPatternsAreUnreachable:
      self.clausesToDelete.add clause.location
    else:
      self.clausesToDelete.add unreachablePatterns

proc removeUnreachableCaseClauses*(module: LspModule, lines: LineNumbers,
                                   params: CodeActionParams): seq[CodeAction] =
  let self = RemoveUnreachableCaseClauses(edits: initTextEdits(lines), params: params)
  for warning in module.ast.typeInfo.warnings:
    if warning.kind == waUnreachableCasePattern:
      self.unreachableClauses.incl warning.vUnreachableCasePattern.location
  self.visitTypedModule(module.ast.definitions)
  if self.clausesToDelete.len == 0: return
  for branch in self.clausesToDelete: self.edits.delete(branch)
  newCodeActionBuilder("Remove unreachable clauses").kind(cakQuickFix)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Remove redundant tuples ----------------------------------------------------

type
  RedundantTupleInCaseSubject = ref object of Visit
    edits: TextEdits
    code: string
    extra: ModuleExtra
    params: CodeActionParams
    hovered: bool

proc deleteTupleTokens(self: RedundantTupleInCaseSubject, location: SrcSpan,
                       lastElemLocation: Option[SrcSpan]) =
  # `#`
  self.edits.delete(initSrcSpan(location.start, location.start + 1))
  # `(`, the first one outside a comment
  var lparen = -1
  for i in location.start ..< location.stop:
    if self.code[i] == '(' and not self.extra.isWithinComment(i):
      lparen = i
      break
  doAssert lparen >= 0, "`(` not found in tuple"
  self.edits.delete(initSrcSpan(lparen, lparen + 1))
  # A trailing `,`, the last one outside a comment
  if lastElemLocation.isSome:
    let after = lastElemLocation.get.stop
    for i in countdown(location.stop - 1, after):
      if self.code[i] == ',' and not self.extra.isWithinComment(i):
        self.edits.delete(initSrcSpan(i, i + 1))
        break
  # `)`
  self.edits.delete(initSrcSpan(location.stop - 1, location.stop))

method visitTypedExprCase*(self: RedundantTupleInCaseSubject, node: TypedExprCase) =
  for subjectIdx, subject in node.subjects:
    if subject.kind != teTuple: continue
    let elements = subject.vTuple.elements
    if elements.len == 0: continue
    # Every clause's pattern for this subject must be a tuple or a discard.
    var allTuplesOrDiscards = true
    for clause in node.clauses:
      if subjectIdx >= clause.pattern.len or
          clause.pattern[subjectIdx].kind notin {paTuple, paDiscard}:
        allTuplesOrDiscards = false
    if not allTuplesOrDiscards: continue

    let location = subject.vTuple.location
    self.deleteTupleTokens(location, some(elements[^1].location))
    for clause in node.clauses:
      let pattern = clause.pattern[subjectIdx]
      case pattern.kind
      of paTuple:
        let items = pattern.vTuple.elements
        self.deleteTupleTokens(pattern.vTuple.location,
          if items.len > 0: some(items[^1].location) else: none(SrcSpan))
      of paDiscard:
        var discards: seq[string]
        for _ in elements: discards.add "_"
        self.edits.replace(pattern.vDiscard.location, discards.join(", "))
      else: doAssert false
    self.hovered = self.hovered or
      overlaps(self.params.range, self.edits.srcSpanToLspRange(location))
  procCall Visit(self).visitTypedExprCase(node)

proc redundantTupleInCaseSubject*(module: LspModule, lines: LineNumbers,
                                  params: CodeActionParams): seq[CodeAction] =
  let self = RedundantTupleInCaseSubject(edits: initTextEdits(lines), code: module.code,
                                         extra: module.extra, params: params)
  self.visitTypedModule(module.ast.definitions)
  if not self.hovered: return
  var edits = self.edits.edits
  edits.sort(proc (a, b: TextEdit): int = (if a.range.start < b.range.start: -1
                                          elif b.range.start < a.range.start: 1 else: 0))
  newCodeActionBuilder("Remove redundant tuples").kind(cakRefactorRewrite)
    .changes(params.path, edits).preferred(true).pushTo(result)

# -- Names for generated code ---------------------------------------------------

type NameGenerator = object
  ## Upstream `NameGenerator`: hands out names that are not taken yet.
  usedNames: HashSet[string]

proc renameToAvoidShadowing(self: var NameGenerator, base: string): string =
  var i = 1
  result = base
  while result in self.usedNames:
    inc i
    result = base & "_" & $i
  self.usedNames.incl result

func isValidLowercaseName(name: string): bool =
  if name.len == 0 or name[0] notin {'a'..'z'}: return false
  for c in name:
    if c notin {'0'..'9', 'a'..'z', '_'}: return false
  stringToKeyword(name).isNone

proc generateNameFromType(self: var NameGenerator, typ: Type): string =
  proc typeToBaseName(typ: Type): string =
    let named = typ.namedTypeName
    if named.isSome:
      let name = toSnakeCase(named.get[1])
      if isValidLowercaseName(name): return name
    "value"
  let inner = typ.listInnerType
  var baseName: string
  if inner.isNone:
    baseName = typeToBaseName(typ)
  else:
    # `List(Pokemon)` gives `pokemons`, but `List(Glass)` stays `glass`.
    baseName = typeToBaseName(inner.get)
    if not baseName.endsWith('s'): baseName.add 's'
  self.renameToAvoidShadowing(baseName)

proc addUsedName(self: var NameGenerator, name: string) = self.usedNames.incl name

proc reserveAllLabels(self: var NameGenerator, fieldMap: FieldMap) =
  for label in fieldMap.fields.keys: self.addUsedName(label)

proc reserveBoundVariables(self: var NameGenerator, variables: seq[BoundVariable]) =
  for v in variables: self.addUsedName(v.variableName)

# -- Pattern match on a value ---------------------------------------------------

type
  PatternLocationKind = enum plRegular, plListTail, plDiscard
  PatternLocation = object
    kind: PatternLocationKind
    location: SrcSpan ## For a list tail it covers the `..` too.

  PatternMatchedValueKind = enum
    pmStatement, pmFunctionArgument, pmLetVariable, pmClausePatternVariable, pmUseVariable

  PatternMatchedValue = object
    case kind: PatternMatchedValueKind
    of pmStatement:
      statementLocation: SrcSpan
      statementType: Type
    of pmFunctionArgument:
      arg: TypedArg
      firstStatement: TypedStatement
      functionRange: Range
    of pmLetVariable, pmUseVariable:
      variableName: string
      variableType: Type
      assignmentLocation: SrcSpan ## Of the whole `let` or `use`.
    of pmClausePatternVariable:
      clauseVariableType: Type
      variableLocation: PatternLocation
      clauseLocation: SrcSpan
      boundVariables: seq[BoundVariable] ## Names the new patterns cannot take.

  PatternMatchOnValue = ref object of Visit
    module: LspModule
    params: CodeActionParams
    importableModules: Table[string, ModuleInterface]
    patternVariableUnderCursor: Option[(string, PatternLocation, Type)]
    selectedValue: Option[PatternMatchedValue]
    edits: TextEdits

proc getTypeConstructors(self: PatternMatchOnValue,
                         typeModule, typeName: string): seq[ValueConstructor] =
  ## The constructors of a type that the current module can use.
  let insideCurrentModule = self.module.name == typeModule
  var moduleInterface: ModuleInterface
  if insideCurrentModule:
    moduleInterface = self.module.ast.typeInfo
  elif typeModule in self.importableModules:
    moduleInterface = self.importableModules[typeModule]
  else:
    return
  if not insideCurrentModule and moduleInterface.isInternal: return
  if typeName notin moduleInterface.typesValueConstructors: return
  for variant in moduleInterface.typesValueConstructors[typeName].variants:
    if variant.name notin moduleInterface.values: continue
    let constructor = moduleInterface.values[variant.name]
    if insideCurrentModule or constructor.publicity.isPublic:
      result.add constructor

proc prettyConstructorName(module: LspModule, constructorModule,
                           constructorName: string): Option[string] =
  let info = module.ast.names.namedConstructor(constructorModule, constructorName)
  case info.kind
  of nciUnimported: none(string)
  of nciUnqualified: some(info.vUnqualified)
  of nciQualified: some(info.vQualified[0] & "." & info.vQualified[1])

proc recordConstructorToDestructurePattern(self: PatternMatchOnValue,
    constructor: ValueConstructor, names: var NameGenerator): Option[string] =
  if constructor.variant.kind != vcRecord: return
  let record = constructor.variant.vRecord
  var argumentsTypes: seq[Type]
  let fnTypes = constructor.typ.fnTypes
  if fnTypes.isSome:
    argumentsTypes = fnTypes.get[0]
  else:
    let constructorTypes = constructor.typ.constructorTypes
    if constructorTypes.isNone: return
    argumentsTypes = constructorTypes.get
  var indexToLabel: Table[int, string]
  if record.fieldMap.isSome:
    names.reserveAllLabels(record.fieldMap.get)
    for label, index in record.fieldMap.get.fields: indexToLabel[index] = label
  let name = prettyConstructorName(self.module, record.module, record.name)
  if name.isNone: return
  var pattern = name.get
  if record.arity == 0: return some(pattern)
  var arguments: seq[string]
  for i in 0 ..< record.arity:
    if i in indexToLabel: arguments.add indexToLabel[i] & ":"
    elif i < argumentsTypes.len: arguments.add names.generateNameFromType(argumentsTypes[i])
    else: arguments.add names.renameToAvoidShadowing("value")
  some(pattern & "(" & arguments.join(", ") & ")")

proc typeToDestructurePatterns(self: PatternMatchOnValue, typ: Type,
                               names: var NameGenerator): Option[seq[string]] =
  ## The patterns covering a value of this type: one for a tuple or a record
  ## with one constructor, one per constructor the module can use.
  case typ.kind
  of tpFn: return
  of tpVar:
    let v = typ.vVar.typ
    if v.kind == tvLink: return self.typeToDestructurePatterns(v.vLink.typ, names)
    return
  of tpNamed:
    # Matching on `Nil` is not all that useful.
    if typ.isNilType: return
    if typ.isList:
      let first = names.renameToAvoidShadowing("first")
      let rest = names.renameToAvoidShadowing("rest")
      return some(@["[]", "[" & first & ", .." & rest & "]"])
    var patterns: seq[string]
    for constructor in self.getTypeConstructors(typ.vNamed.module, typ.vNamed.name):
      let namesBefore = names
      let pattern = self.recordConstructorToDestructurePattern(constructor, names)
      if pattern.isSome: patterns.add pattern.get
      names = namesBefore
    if patterns.len > 0: some(patterns) else: none(seq[string])
  of tpTuple:
    let elements = typ.vTuple.elements
    if elements.len == 0: return
    var parts: seq[string]
    for element in elements: parts.add names.generateNameFromType(element)
    some(@["#(" & parts.join(", ") & ")"])

proc caseOrLet(patterns: seq[string], subject, nesting: string): string =
  if patterns.len == 1:
    "let " & patterns[0] & " = " & subject
  else:
    var branches: seq[string]
    for p in patterns: branches.add "  " & nesting & p & " -> todo"
    "case " & subject & " {\n" & branches.join("\n") & "\n" & nesting & "}"

proc matchOnFunctionArgument(self: PatternMatchOnValue, arg: TypedArg,
                             firstStatement: TypedStatement, functionRange: Range) =
  let argName = arg.getVariableName
  if argName.isNone: return
  var names = NameGenerator()
  let patterns = self.typeToDestructurePatterns(arg.typ, names)
  if patterns.isNone: return
  let firstStatementLocation = firstStatement.location
  let firstStatementRange = self.edits.srcSpanToLspRange(firstStatementLocation)
  # On the line of the function's head it goes on a new line, nested by two.
  let needsNewline = functionRange.start.line == firstStatementRange.start.line
  let nesting = if needsNewline: "  " else: " ".repeat(firstStatementRange.start.character)
  var patternMatching = caseOrLet(patterns.get, argName.get, nesting)
  if needsNewline: patternMatching = "\n" & nesting & patternMatching
  let hasEmptyBody = firstStatement.kind == stExpression and
    firstStatement.vExpression.kind == teTodo and
    firstStatement.vExpression.vTodo.kind.kind == tdEmptyFunction
  # Nesting after it would move the closing `}` of an empty function.
  patternMatching.add(if hasEmptyBody: "\n" else: "\n" & nesting)
  self.edits.insert(firstStatementLocation.start, patternMatching)

proc matchOnLetVariable(self: PatternMatchOnValue, variableName: string,
                        variableType: Type, assignmentLocation: SrcSpan) =
  var names = NameGenerator()
  let patterns = self.typeToDestructurePatterns(variableType, names)
  if patterns.isNone: return
  let nesting = " ".repeat(self.edits.srcSpanToLspRange(assignmentLocation).start.character)
  self.edits.insert(assignmentLocation.stop,
                    "\n" & nesting & caseOrLet(patterns.get, variableName, nesting))

proc matchOnStatement(self: PatternMatchOnValue, location: SrcSpan, typ: Type) =
  var names = NameGenerator()
  let patterns = self.typeToDestructurePatterns(typ, names)
  if patterns.isNone: return
  if patterns.get.len == 1:
    self.edits.insert(location.start, "let " & patterns.get[0] & " = ")
  else:
    let nesting = " ".repeat(self.edits.srcSpanToLspRange(location).start.character)
    var branches: seq[string]
    for p in patterns.get: branches.add "  " & nesting & p & " -> todo"
    self.edits.insert(location.start, "case ")
    self.edits.insert(location.stop, " {\n" & branches.join("\n") & "\n" & nesting & "}")

proc matchOnClauseVariable(self: PatternMatchOnValue, variableType: Type,
                           variableLocation: PatternLocation, clauseLocation: SrcSpan,
                           boundVariables: seq[BoundVariable]) =
  var names = NameGenerator()
  names.reserveBoundVariables(boundVariables)
  var patterns: seq[string]
  if variableLocation.kind == plListTail:
    # A tail cannot take `[]` or `[first, ..rest]`: the patterns lose the brackets.
    let first = names.renameToAvoidShadowing("first")
    let rest = names.renameToAvoidShadowing("rest")
    patterns = @["", first & ", .." & rest]
  else:
    let found = self.typeToDestructurePatterns(variableType, names)
    if found.isNone: return
    patterns = found.get
  let nesting = " ".repeat(self.edits.srcSpanToLspRange(clauseLocation).start.character)
  let variableStart = variableLocation.location.start - clauseLocation.start
  let variableEnd = variableStart + (variableLocation.location.stop -
                                     variableLocation.location.start)
  let clauseCode = self.module.code.codeAt(clauseLocation)
  var clauses: seq[string]
  for pattern in patterns:
    # A label shorthand (`label:`) needs a space before the new pattern.
    let pattern = if variableStart == variableEnd: " " & pattern else: pattern
    clauses.add clauseCode[0 ..< variableStart] & pattern & clauseCode[variableEnd .. ^1]
  self.edits.replace(clauseLocation, clauses.join("\n" & nesting))

method visitTypedFunction*(self: PatternMatchOnValue, fun: TypedFunction) =
  let functionRange = self.edits.srcSpanToLspRange(
    initSrcSpan(fun.location.start, fun.endPosition))
  if not within(self.params.range, functionRange): return
  for arg in fun.arguments:
    if within(self.params.range, self.edits.srcSpanToLspRange(arg.location)) and
        fun.body.len > 0:
      self.selectedValue = some(PatternMatchedValue(kind: pmFunctionArgument, arg: arg,
        firstStatement: fun.body[0], functionRange: functionRange))
      return
  # An anonymous function in the body may hold the argument.
  procCall Visit(self).visitTypedFunction(fun)

method visitTypedStatement*(self: PatternMatchOnValue, statement: TypedStatement) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(statement.location)): return
  procCall Visit(self).visitTypedStatement(statement)
  # Nothing more specific was found: the statement itself, when it can be matched.
  if statement.kind == stExpression and self.selectedValue.isNone and
      statement.vExpression.kind in {teCall, teModuleSelect, teRecordAccess, teTupleIndex}:
    self.selectedValue = some(PatternMatchedValue(kind: pmStatement,
      statementLocation: statement.location, statementType: statement.vExpression.typ))

method visitTypedExprFn*(self: PatternMatchOnValue, node: TypedExprFn) =
  let functionRange = self.edits.srcSpanToLspRange(node.location)
  if not within(self.params.range, functionRange): return
  for argument in node.arguments:
    if within(self.params.range, self.edits.srcSpanToLspRange(argument.location)):
      self.selectedValue = some(PatternMatchedValue(kind: pmFunctionArgument, arg: argument,
        firstStatement: node.body[0], functionRange: functionRange))
      return
  procCall Visit(self).visitTypedExprFn(node)

method visitTypedAssignment*(self: PatternMatchOnValue, assignment: TypedAssignment) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(assignment.location)): return
  procCall Visit(self).visitTypedAssignment(assignment)
  # Unless a variable of an assignment nested in this one was picked.
  if self.patternVariableUnderCursor.isSome and self.selectedValue.isNone:
    let (name, _, typ) = self.patternVariableUnderCursor.get
    self.selectedValue = some(PatternMatchedValue(kind: pmLetVariable, variableName: name,
      variableType: typ, assignmentLocation: assignment.location))

method visitTypedClause*(self: PatternMatchOnValue, clause: TypedClause) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(clause.location)): return
  for pattern in clause.pattern: self.visitTypedPattern(pattern)
  for patterns in clause.alternativePatterns:
    for pattern in patterns: self.visitTypedPattern(pattern)
  if self.patternVariableUnderCursor.isSome:
    let (_, variableLocation, typ) = self.patternVariableUnderCursor.get
    self.patternVariableUnderCursor = none((string, PatternLocation, Type))
    self.selectedValue = some(PatternMatchedValue(kind: pmClausePatternVariable,
      clauseVariableType: typ, variableLocation: variableLocation,
      clauseLocation: clause.location, boundVariables: clause.boundVariables))
  else:
    self.visitTypedExpr(clause.then)

method visitTypedUse*(self: PatternMatchOnValue, use: TypedUse) =
  let assignments = use.callbackArguments
  if assignments.isSome:
    for variable in assignments.get:
      if variable.names.kind != agNamed: continue
      let name = variable.names.vNamed.name
      # A pattern in a use assignment becomes a `_use` variable: not offered.
      if name.startsWith("_use"): continue
      if within(self.params.range, self.edits.srcSpanToLspRange(variable.location)):
        self.selectedValue = some(PatternMatchedValue(kind: pmUseVariable, variableName: name,
          variableType: variable.typ, assignmentLocation: use.location))
        return
  procCall Visit(self).visitTypedUse(use)

method visitTypedPatternDiscard*(self: PatternMatchOnValue, node: PatternDiscard[Type]) =
  if within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    self.patternVariableUnderCursor = some((node.name,
      PatternLocation(kind: plDiscard, location: node.location), node.typ))

method visitTypedPatternVariable*(self: PatternMatchOnValue, node: PatternVariable[Type]) =
  if within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    self.patternVariableUnderCursor = some((node.name,
      PatternLocation(kind: plRegular, location: node.location), node.typ))

method visitTypedPatternCallArg*(self: PatternMatchOnValue, arg: CallArg[TypedPattern]) =
  let name = arg.labelShorthandName
  if name.isSome and within(self.params.range, self.edits.srcSpanToLspRange(arg.location)):
    self.patternVariableUnderCursor = some((name.get, PatternLocation(kind: plRegular,
      location: initSrcSpan(arg.location.stop, arg.location.stop)), arg.value.typ))
    return
  procCall Visit(self).visitTypedPatternCallArg(arg)

method visitTypedPatternStringPrefix*(self: PatternMatchOnValue, node: PatternStringPrefix) =
  if node.leftSideAssignment.isSome:
    let left = node.leftSideAssignment.get
    let location = initSrcSpan(left.nameStartPosition, left.location.stop)
    if within(self.params.range, self.edits.srcSpanToLspRange(location)):
      self.patternVariableUnderCursor = some((left.name,
        PatternLocation(kind: plRegular, location: location), stringType()))
  elif node.rightSideAssignment.kind == anVariable and
      within(self.params.range, self.edits.srcSpanToLspRange(node.rightLocation)):
    self.patternVariableUnderCursor = some((node.rightSideAssignment.vVariable,
      PatternLocation(kind: plRegular, location: node.rightLocation), stringType()))

method visitTypedPatternList*(self: PatternMatchOnValue, node: PatternList[Type]) =
  if node.tail.isNone or node.tail.get.pattern.kind != paVariable or
      not within(self.params.range, self.edits.srcSpanToLspRange(node.tail.get.location)):
    procCall Visit(self).visitTypedPatternList(node)
    return
  let tail = node.tail.get
  self.patternVariableUnderCursor = some((tail.pattern.vVariable.name,
    PatternLocation(kind: plListTail, location: tail.location), tail.pattern.vVariable.typ))

proc patternMatchOnValue*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                          importableModules: Table[string, ModuleInterface]): seq[CodeAction] =
  let self = PatternMatchOnValue(module: module, params: params,
                                 importableModules: importableModules,
                                 edits: initTextEdits(lines))
  self.visitTypedModule(module.ast.definitions)
  if self.selectedValue.isNone: return
  let value = self.selectedValue.get
  var title: string
  case value.kind
  of pmFunctionArgument:
    self.matchOnFunctionArgument(value.arg, value.firstStatement, value.functionRange)
    title = "Pattern match on argument"
  of pmLetVariable, pmUseVariable:
    self.matchOnLetVariable(value.variableName, value.variableType, value.assignmentLocation)
    title = "Pattern match on variable"
  of pmStatement:
    self.matchOnStatement(value.statementLocation, value.statementType)
    title = "Pattern match on value"
  of pmClausePatternVariable:
    title = if value.variableLocation.kind == plDiscard: "Pattern match on value"
            else: "Pattern match on variable"
    self.matchOnClauseVariable(value.clauseVariableType, value.variableLocation,
                               value.clauseLocation, value.boundVariables)
  if self.edits.edits.len == 0: return
  newCodeActionBuilder(title).kind(cakQuickFix)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Convert from `use` ---------------------------------------------------------

type ConvertFromUse = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  selectedUse: Option[TypedUse]

method visitTypedUse*(self: ConvertFromUse, use: TypedUse) =
  # Only variables on the left of `<-`: a pattern cannot go in a function's head.
  var allVariables = true
  for assignment in use.assignments:
    if not assignment.pattern.isVariable: allVariables = false
  if within(self.params.range, self.edits.srcSpanToLspRange(use.location)) and allVariables:
    self.selectedUse = some(use)
  # The innermost `use` under the cursor wins.
  self.visitTypedExpr(use.call[])

proc convertFromUse*(module: LspModule, lines: LineNumbers,
                     params: CodeActionParams): seq[CodeAction] =
  let self = ConvertFromUse(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.selectedUse.isNone: return
  let use = self.selectedUse.get
  if use.call[].kind != teCall: return
  let arguments = use.call[].vCall.arguments
  let fun = use.call[].vCall.fun[]

  # With labels, the callback needs its label back (`with: fn(acc, item) {`).
  var callbackLabel = ""
  var anyLabel = false
  for arg in arguments:
    if arg.label.isSome: anyLabel = true
  if anyLabel:
    let fieldMap = fun.fieldMap
    if fieldMap.isSome:
      let missing = fieldMap.get.missingLabels(arguments)
      if missing.len > 0: callbackLabel = missing[^1] & ": "

  # The callback is not always the last argument.
  var callback = none(CallArg[TypedExpr])
  for arg in arguments:
    if arg.isUseImplicitCallback:
      callback = some(arg)
      break
  if callback.isNone or callback.get.implicit != some(icUse) or
      callback.get.value.kind != teFn:
    return
  let body = callback.get.value.vFn.body
  let fnType = callback.get.value.vFn.typ

  let arity = fnType.fnArity
  let assignments =
    if arity.isSome and arity.get >= 1: module.code.codeAt(use.assignmentsLocation) else: ""

  # Away goes everything left of the right hand side, arrow included.
  self.edits.delete(initSrcSpan(use.location.start, use.rightHandSideLocation.start))

  let useLineEnd = use.rightHandSideLocation.stop
  var hasExplicitArguments = false
  for arg in arguments:
    if not arg.isUseImplicitCallback: hasExplicitArguments = true
  let endsWithClosedParenthesis = useLineEnd >= 1 and module.code[useLineEnd - 1] == ')'
  var lastArgEnd = useLineEnd - 1
  for i in countdown(arguments.high, 0):
    if not arguments[i].isImplicit:
      lastArgEnd = arguments[i].location.stop
      break
  # From the end of the last argument to the `)`, excluded.
  var textAfterLastArgument = none(string)
  if lastArgEnd <= useLineEnd - 1 and useLineEnd - 1 <= module.code.len:
    textAfterLastArgument = some(module.code[lastArgEnd ..< useLineEnd - 1])
  let hasCommaAfterLastArgument =
    textAfterLastArgument.isSome and ',' in textAfterLastArgument.get
  let needsSpaceBeforeCallback = textAfterLastArgument.isSome and
    textAfterLastArgument.get.len > 0 and not textAfterLastArgument.get.endsWith(' ')

  if endsWithClosedParenthesis:
    # The `)` moves after the callback.
    let callbackStart = callbackLabel & "fn(" & assignments & ") {"
    self.edits.replace(initSrcSpan(useLineEnd - 1, useLineEnd),
      if hasExplicitArguments and not hasCommaAfterLastArgument: ", " & callbackStart
      elif needsSpaceBeforeCallback: " " & callbackStart
      else: callbackStart)
  else:
    self.edits.insert(useLineEnd, "(fn(" & assignments & ") {")

  # The body moves in by two spaces.
  let firstExpressionRange = self.edits.srcSpanToLspRange(body[0].location)
  let useBodyRange = self.edits.srcSpanToLspRange(use.call[].location)
  for line in firstExpressionRange.start.line .. useBodyRange.stop.line:
    self.edits.edits.add TextEdit(range: Range(start: Position(line: line, character: 0),
                                               stop: Position(line: line, character: 0)),
                                  newText: "  ")
  let finalLineIndentation = " ".repeat(useBodyRange.start.character)
  self.edits.insert(use.call[].location.stop, "\n" & finalLineIndentation & "})")
  newCodeActionBuilder("Convert from `use`").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Convert to `use` -----------------------------------------------------------

type
  CallLocations = object
    callSpan: SrcSpan
    calledFunctionSpan: SrcSpan
    callbackArgumentsSpan: Option[SrcSpan]
    argBeforeCallbackSpan: Option[SrcSpan]
    callbackBodySpan: SrcSpan

  ConvertToUse = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    selectedCall: Option[CallLocations]

proc turnExpressionIntoUse(expr: TypedExpr): Option[CallLocations] =
  if expr.kind != teCall: return
  let call = expr.vCall
  # The arguments in the order they are written, not the field map's.
  var arguments = call.arguments
  arguments.sort(proc (a, b: CallArg[TypedExpr]): int = cmp(a.location.start, b.location.start))
  if arguments.len == 0: return
  let last = arguments[^1]
  if last.implicit.isSome or last.value.kind != teFn: return
  let callbackArguments = last.value.vFn.arguments
  let body = last.value.vFn.body
  let callbackArgumentsSpan =
    if callbackArguments.len > 0:
      some(callbackArguments[0].location.merge(callbackArguments[^1].location))
    else: none(SrcSpan)
  let argBeforeCallbackSpan =
    if arguments.len >= 2: some(arguments[^2].location) else: none(SrcSpan)
  some(CallLocations(callSpan: call.location, calledFunctionSpan: call.fun[].location,
    callbackArgumentsSpan: callbackArgumentsSpan, argBeforeCallbackSpan: argBeforeCallbackSpan,
    callbackBodySpan: body[0].location.merge(body[^1].lastLocation)))

proc turnStatementIntoUse(statement: TypedStatement): Option[CallLocations] =
  if statement.kind == stExpression: turnExpressionIntoUse(statement.vExpression)
  else: none(CallLocations)

proc selectLast(self: ConvertToUse, statements: seq[TypedStatement]) =
  ## Only the last statement of a body can become a `use`.
  if statements.len == 0: return
  let last = statements[^1]
  if within(self.params.range, self.edits.srcSpanToLspRange(last.location)):
    let call = turnStatementIntoUse(last)
    if call.isSome: self.selectedCall = call

method visitTypedFunction*(self: ConvertToUse, fun: TypedFunction) =
  self.selectLast(fun.body)
  procCall Visit(self).visitTypedFunction(fun)

method visitTypedExprFn*(self: ConvertToUse, node: TypedExprFn) =
  self.selectLast(node.body)
  procCall Visit(self).visitTypedExprFn(node)

method visitTypedExprBlock*(self: ConvertToUse, node: TypedExprBlock) =
  if node.statements.len == 0: return
  self.selectLast(node.statements)
  procCall Visit(self).visitTypedExprBlock(node)

proc convertToUse*(module: LspModule, lines: LineNumbers,
                   params: CodeActionParams): seq[CodeAction] =
  let self = ConvertToUse(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.selectedCall.isNone: return
  let c = self.selectedCall.get
  let indentation = " ".repeat(self.edits.srcSpanToLspRange(c.callSpan).start.character)
  # The callback's arguments move to the left of the call, after `use`.
  let leftHandSide =
    if c.callbackArgumentsSpan.isSome:
      "use " & module.code.codeAt(c.callbackArgumentsSpan.get) & " <- "
    else: "use <- "
  self.edits.insert(c.callSpan.start, leftHandSide)
  if c.argBeforeCallbackSpan.isNone:
    # `wibble(fn(...) {` loses everything after `wibble`.
    self.edits.replace(initSrcSpan(c.calledFunctionSpan.stop, c.callbackBodySpan.start),
                       "\n" & indentation)
  else:
    # `wibble(1, fn(...) {` becomes `wibble(1)`.
    self.edits.replace(initSrcSpan(c.argBeforeCallbackSpan.get.stop, c.callbackBodySpan.start),
                       ")\n" & indentation)
  # The body moves out by two spaces.
  let bodyRange = self.edits.srcSpanToLspRange(c.callbackBodySpan)
  for line in bodyRange.start.line + 1 .. bodyRange.stop.line:
    self.edits.deleteRange(Range(start: Position(line: line, character: 0),
                                 stop: Position(line: line, character: 2)))
  # And the closing `}` and `)` go.
  self.edits.delete(initSrcSpan(c.callbackBodySpan.stop, c.callSpan.stop))
  newCodeActionBuilder("Convert to `use`").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Convert to function call ---------------------------------------------------

type ConvertToFunctionCall = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  locations: Option[(SrcSpan, SrcSpan, PipelineAssignmentKind)]
    ## The value piped, the call it goes into, and how.

method visitTypedExprPipeline*(self: ConvertToFunctionCall, node: TypedExprPipeline) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  var all: seq[(SrcSpan, PipelineAssignmentKind)]
  for (call, kind) in node.assignments: all.add (call.location, kind)
  all.add (node.final[].location, node.finallyKind)
  # Everything before the step under the cursor becomes its argument.
  var accumulated = node.firstValue.location
  var found = false
  for (location, kind) in all:
    if within(self.params.range, self.edits.srcSpanToLspRange(location)):
      self.locations = some((accumulated, location, kind))
      found = true
      break
    accumulated = accumulated.merge(location)
  if not found:
    # On the first value (or a single step): the first step.
    self.locations = some((node.firstValue.location, all[0][0], all[0][1]))
  procCall Visit(self).visitTypedExprPipeline(node)

proc convertToFunctionCall*(module: LspModule, lines: LineNumbers,
                            params: CodeActionParams): seq[CodeAction] =
  let self = ConvertToFunctionCall(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.locations.isNone: return
  let (firstValue, call, callKind) = self.locations.get
  self.edits.delete(initSrcSpan(firstValue.start, call.start))
  let text = module.code.codeAt(firstValue)
  case callKind.kind
  of pkHole: self.edits.replace(callKind.vHole.hole, text)
  of pkFunctionCall: self.edits.insert(call.stop, "(" & text & ")")
  of pkFirstArgument:
    let second = callKind.vFirstArgument.secondArgument
    if second.isSome: self.edits.insert(second.get.start, text & ", ")
    else: self.edits.insert(call.stop - 1, text)
  of pkEcho: self.edits.insert(call.stop, " " & text)
  newCodeActionBuilder("Convert to function call").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Inline variable ------------------------------------------------------------

type InlineVariable = ref object of Visit
  module: LspModule
  edits: TextEdits
  params: CodeActionParams
  actions: seq[CodeAction]

proc maybeInline(self: InlineVariable, location: SrcSpan, name: string) =
  let references = newFindVariableReferences(location, name).findInModule(self.module.ast)
  if references.len != 1: return
  var reference: VariableReference
  for r in references: reference = r
  let statement = self.module.ast.findStatement(location.start)
  if statement.isNone or statement.get.kind != stAssignment: return
  let assignment = statement.get.vAssignment[]
  # Only `let name = value`, and only one written by hand.
  if assignment.pattern.kind != paVariable: return
  if assignment.kind.kind == akGenerated: return
  let value = self.module.code.codeAt(assignment.value.location)
  case reference.kind
  of vrVariable: self.edits.replace(reference.location, value)
  of vrLabelShorthand: self.edits.insert(reference.location.stop, " " & value)
  var deleted = assignment.location
  deleted.stop = nextNonwhitespace(self.module.code, deleted.stop)
  self.edits.delete(deleted)
  newCodeActionBuilder("Inline variable").kind(cakRefactorInline)
    .changes(self.params.path, self.edits.edits).preferred(false).pushTo(self.actions)
  self.edits.edits = @[]

method visitTypedAssignment*(self: InlineVariable, assignment: TypedAssignment) =
  if assignment.pattern.kind != paVariable:
    procCall Visit(self).visitTypedAssignment(assignment)
    return
  let variable = assignment.pattern.vVariable
  # From `let` to the name: the action works over the keyword too.
  let range = self.edits.srcSpanToLspRange(
    initSrcSpan(assignment.location.start, variable.location.stop))
  if not within(self.params.range, range):
    procCall Visit(self).visitTypedAssignment(assignment)
    return
  self.maybeInline(variable.location, variable.name)

method visitTypedExprVar*(self: InlineVariable, node: TypedExprVar) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  if node.constructor.variant.kind != vcLocalVariable: return
  let local = node.constructor.variant.vLocalVariable
  # Only variables of a `let`.
  if local.origin.declaration.kind != vdLetPattern: return
  self.maybeInline(local.location, node.name)

method visitTypedPatternVariable*(self: InlineVariable, node: PatternVariable[Type]) =
  if node.origin.declaration.kind != vdLetPattern: return
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  self.maybeInline(node.location, node.name)

proc inlineVariable*(module: LspModule, lines: LineNumbers,
                     params: CodeActionParams): seq[CodeAction] =
  let self = InlineVariable(module: module, edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  self.actions

# -- Convert to pipe ------------------------------------------------------------

type
  VisitedItem = enum viRegularExpression, viUseRightHandSide, viPipelineFinalStep

  ConvertToPipeArg = object
    called: SrcSpan ## The called function.
    call: SrcSpan ## The whole call.
    position: int ## Of the argument, from 0.
    arg: TypedCallArg ## The argument to pipe.
    nextArg: Option[SrcSpan] ## The argument after it, if any.

  ConvertToPipe = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    argumentToPipe: Option[ConvertToPipeArg]
    visitedItem: VisitedItem

method visitTypedExprCall*(self: ConvertToPipe, node: TypedExprCall) =
  for arg in node.arguments:
    if arg.isCaptureHole: return
  # The call made by a `use` or by the last step of a pipeline: only its parts.
  if self.visitedItem != viRegularExpression:
    self.visitedItem = viRegularExpression
    self.visitTypedExpr(node.fun[])
    for arg in node.arguments: procCall Visit(self).visitTypedCallArg(arg)
    return
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  # The argument under the cursor, or the first one when on the function.
  var position = -1
  for i, arg in node.arguments:
    if within(self.params.range, self.edits.srcSpanToLspRange(arg.location)):
      position = i
      break
  if position < 0 and node.arguments.len > 0: position = 0
  if position < 0: return
  self.argumentToPipe = some(ConvertToPipeArg(called: node.fun[].location,
    call: node.location, position: position, arg: node.arguments[position],
    nextArg: if position + 1 < node.arguments.len: some(node.arguments[position + 1].location)
             else: none(SrcSpan)))
  # A nested call under the cursor wins.
  for arg in node.arguments: procCall Visit(self).visitTypedCallArg(arg)

method visitTypedExprPipeline*(self: ConvertToPipe, node: TypedExprPipeline) =
  # Only the first step of a pipeline can take the action.
  procCall Visit(self).visitTypedPipelineAssignment(node.firstValue)
  self.visitedItem = viPipelineFinalStep
  self.visitTypedExpr(node.final[])

method visitTypedUse*(self: ConvertToPipe, use: TypedUse) =
  self.visitedItem = viUseRightHandSide
  procCall Visit(self).visitTypedUse(use)

proc convertToPipe*(module: LspModule, lines: LineNumbers,
                    params: CodeActionParams): seq[CodeAction] =
  let self = ConvertToPipe(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.argumentToPipe.isNone: return
  let p = self.argumentToPipe.get
  let arg = p.arg
  let argLocation =
    if arg.usesLabelShorthand: initSrcSpan(arg.location.start, arg.location.stop - 1)
    elif arg.label.isSome: arg.value.location
    else: arg.location
  var argText = module.code.codeAt(argLocation)
  # A binary operation binding looser than `|>` needs braces.
  if arg.value.kind == teBinOp and arg.value.vBinOp.operator.precedence < PIPE_PRECEDENCE:
    argText = "{ " & argText & " }"
  if arg.usesLabelShorthand:
    self.edits.insert(arg.location.stop, " _")
  elif arg.label.isSome:
    self.edits.replace(arg.value.location, "_")
  elif p.nextArg.isSome and p.position == 0:
    self.edits.delete(initSrcSpan(arg.location.start, p.nextArg.get.start))
  elif p.nextArg.isNone and p.position == 0:
    self.edits.delete(initSrcSpan(p.called.stop, p.call.stop))
  else:
    self.edits.replace(arg.location, "_")
  self.edits.insert(p.call.start, argText & " |> ")
  newCodeActionBuilder("Convert to pipe").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Interpolate string ---------------------------------------------------------

type
  StringLiteralPosition = enum slFirstPipelineStep, slOther

  StringInterpolationKind = enum siInterpolateValue, siSplitString
  StringInterpolation = object
    kind: StringInterpolationKind
    valueLocation: SrcSpan ## What to interpolate.
    splitAt: int ## Where to split.

  InterpolateString = ref object of Visit
    module: LspModule
    edits: TextEdits
    params: CodeActionParams
    stringInterpolation: Option[(SrcSpan, StringInterpolation)]
    stringLiteralPosition: StringLiteralPosition

proc visitLiteralString(self: InterpolateString, stringLocation: SrcSpan,
                        position: StringLiteralPosition) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(stringLocation)): return
  let selection = self.edits.lspRangeToSrcSpan(self.params.range)
  # Not with a delimiting quote selected.
  if selection.start == stringLocation.start or selection.stop == stringLocation.stop: return
  let name = self.module.code[selection.start ..< selection.stop]
  # A one-space selection (Helix, Kakoune) counts as no selection.
  let interpolation =
    if selection.start == selection.stop or
        (selection.stop - selection.start == 1 and name == " "):
      StringInterpolation(kind: siSplitString, splitAt: selection.start)
    else:
      StringInterpolation(kind: siInterpolateValue, valueLocation: selection)
  self.stringInterpolation = some((stringLocation, interpolation))
  self.stringLiteralPosition = position

method visitTypedExprString*(self: InterpolateString, node: TypedExprString) =
  self.visitLiteralString(node.location, slOther)

method visitTypedExprPipeline*(self: InterpolateString, node: TypedExprPipeline) =
  if node.firstValue.value[].isLiteralString:
    self.visitLiteralString(node.firstValue.location, slFirstPipelineStep)
  else:
    procCall Visit(self).visitTypedPipelineAssignment(node.firstValue)
  for (a, _) in node.assignments: procCall Visit(self).visitTypedPipelineAssignment(a)
  self.visitTypedExpr(node.final[])

proc interpolateString*(module: LspModule, lines: LineNumbers,
                        params: CodeActionParams): seq[CodeAction] =
  let self = InterpolateString(module: module, edits: initTextEdits(lines), params: params,
                               stringLiteralPosition: slOther)
  self.visitTypedModule(module.ast.definitions)
  if self.stringInterpolation.isNone: return
  let (stringLocation, interpolation) = self.stringInterpolation.get
  let firstStep = self.stringLiteralPosition == slFirstPipelineStep
  if firstStep: self.edits.insert(stringLocation.start, "{ ")
  case interpolation.kind
  of siInterpolateValue:
    let value = interpolation.valueLocation
    let name = module.code.codeAt(value)
    if value.start == stringLocation.start + 1:
      self.edits.insert(stringLocation.start, name & " <> ")
    elif value.stop == stringLocation.stop - 1:
      self.edits.insert(stringLocation.stop, " <> " & name)
    else:
      self.edits.insert(value.start, "\" <> " & name & " <> \"")
    self.edits.delete(value)
  of siSplitString:
    let at = interpolation.splitAt
    if at <= stringLocation.start + 1 or at >= stringLocation.stop - 1: return
    self.edits.insert(at, "\" <> todo <> \"")
  if firstStep: self.edits.insert(stringLocation.stop, " }")
  newCodeActionBuilder("Interpolate string").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Variable names in some code ------------------------------------------------

type VariablesNames = ref object of Visit
  ## Upstream `VariablesNames`: every variable used in some code.
  names: HashSet[string]

method visitTypedExprVar*(self: VariablesNames, node: TypedExprVar) =
  self.names.incl node.name

proc variablesNamesFromStatements(statements: seq[TypedStatement]): HashSet[string] =
  let v = VariablesNames()
  for statement in statements: v.visitTypedStatement(statement)
  v.names

proc variablesNamesFromExpression(expression: TypedExpr): HashSet[string] =
  let v = VariablesNames()
  v.visitTypedExpr(expression)
  v.names

proc reserveVariableNames(self: var NameGenerator, names: HashSet[string]) =
  for name in names: self.addUsedName(name)

# -- Expand function capture ----------------------------------------------------

type ExpandFunctionCapture = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  data: Option[(SrcSpan, SrcSpan, Type, HashSet[string])]
    ## The capture, its hole, the hole's type, the names it uses.

method visitTypedExprFn*(self: ExpandFunctionCapture, node: TypedExprFn) =
  if within(self.params.range, self.edits.srcSpanToLspRange(node.location)) and
      node.kind.isCapture and node.arguments.len == 1:
    self.data = some((node.location, node.arguments[0].location, node.arguments[0].typ,
                      variablesNamesFromStatements(node.body)))
  procCall Visit(self).visitTypedExprFn(node)

proc expandFunctionCapture*(module: LspModule, lines: LineNumbers,
                            params: CodeActionParams): seq[CodeAction] =
  let self = ExpandFunctionCapture(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.data.isNone: return
  let (functionSpan, holeSpan, holeType, reserved) = self.data.get
  var names = NameGenerator()
  names.reserveVariableNames(reserved)
  let name = names.generateNameFromType(holeType)
  self.edits.replace(holeSpan, name)
  self.edits.insert(functionSpan.stop, " }")
  self.edits.insert(functionSpan.start, "fn(" & name & ") { ")
  newCodeActionBuilder("Expand function capture").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Wrap in block --------------------------------------------------------------

type WrapInBlock = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  selectedExpression: Option[SrcSpan]

method visitTypedAssignment*(self: WrapInBlock, assignment: TypedAssignment) =
  self.visitTypedExpr(assignment.value)
  if not within(self.params.range, self.edits.srcSpanToLspRange(assignment.value.location)):
    return
  # A block is not wrapped in another one.
  if assignment.value.kind != teBlock:
    self.selectedExpression = some(assignment.value.location)
  procCall Visit(self).visitTypedAssignment(assignment)

method visitTypedClause*(self: WrapInBlock, clause: TypedClause) =
  procCall Visit(self).visitTypedClause(clause)
  if not within(self.params.range, self.edits.srcSpanToLspRange(clause.then.location)): return
  if clause.then.kind != teBlock:
    self.selectedExpression = some(clause.then.location)
  # Upstream visits the clause a second time here.
  procCall Visit(self).visitTypedClause(clause)

proc wrapInBlock*(module: LspModule, lines: LineNumbers,
                  params: CodeActionParams): seq[CodeAction] =
  let self = WrapInBlock(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.selectedExpression.isNone: return
  let span = self.selectedExpression.get
  # The expression and the character after it.
  if span.stop + 1 > module.code.len: return
  let exprString = module.code[span.start ..< span.stop + 1]
  let range = self.edits.srcSpanToLspRange(span)
  let indentSize = countIndentation(module.code, lines, range.start.line)
  let indent = " ".repeat(indentSize)
  let innerIndent = " ".repeat(indentSize + 2)
  self.edits.replace(span, "{\n" & innerIndent & exprString & indent & "}")
  newCodeActionBuilder("Wrap in block").kind(cakRefactorExtract)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Remove block ---------------------------------------------------------------

type
  RemoveBlockPosition = enum rbInsideBinOp, rbOutsideBinOp

  RemoveBlock = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    blockSpan: Option[SrcSpan]
    position: RemoveBlockPosition

method visitTypedExprBinOp*(self: RemoveBlock, node: TypedExprBinOp) =
  let old = self.position
  self.position = rbInsideBinOp
  self.visitTypedExpr(node.left[])
  self.position = rbInsideBinOp
  self.visitTypedExpr(node.right[])
  self.position = old

method visitTypedExprBlock*(self: RemoveBlock, node: TypedExprBlock) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  if node.statements.len == 1:
    let value = node.statements[0]
    if value.kind != stExpression:
      procCall Visit(self).visitTypedExprBlock(node)
    elif value.vExpression.kind in {teBinOp, tePipeline}:
      # `{ a + b } * c` keeps its braces.
      if self.position == rbOutsideBinOp: self.blockSpan = some(node.location)
    else:
      self.blockSpan = some(node.location)
  procCall Visit(self).visitTypedExprBlock(node)

proc removeBlock*(module: LspModule, lines: LineNumbers,
                  params: CodeActionParams): seq[CodeAction] =
  let self = RemoveBlock(edits: initTextEdits(lines), params: params,
                         position: rbOutsideBinOp)
  self.visitTypedModule(module.ast.definitions)
  if self.blockSpan.isNone: return
  let span = self.blockSpan.get
  self.edits.delete(initSrcSpan(span.start, span.start + 1))
  self.edits.delete(initSrcSpan(span.stop - 1, span.stop))
  newCodeActionBuilder("Remove block").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Wrap in an anonymous function ----------------------------------------------

type WrapInAnonymousFunction = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  functions: seq[(SrcSpan, seq[Type], HashSet[string])]
    ## Each function to wrap, its arguments' types and the names it uses.

method visitTypedExpr*(self: WrapInAnonymousFunction, expr: TypedExpr) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(expr.location)): return
  let typ = expr.typ
  # Not a function literal: it is already one.
  if typ.kind == tpFn and expr.kind != teFn:
    self.functions.add (expr.location, typ.vFn.arguments, variablesNamesFromExpression(expr))
  procCall Visit(self).visitTypedExpr(expr)

method visitTypedExprCall*(self: WrapInAnonymousFunction, node: TypedExprCall) =
  # A function called explicitly is not offered; one called implicitly is.
  var anyImplicit = false
  for arg in node.arguments:
    if arg.isImplicit: anyImplicit = true
  if anyImplicit: self.visitTypedExpr(node.fun[])
  else: procCall Visit(self).visitTypedExpr(node.fun[])
  for arg in node.arguments: self.visitTypedCallArg(arg)

method visitTypedExprRecordUpdate*(self: WrapInAnonymousFunction,
                                   node: TypedExprRecordUpdate) =
  # Not the constructor of a record update.
  if within(self.params.range, self.edits.srcSpanToLspRange(node.constructor[].location)) and
      node.constructor[].isRecordConstructorFunction:
    return
  procCall Visit(self).visitTypedExprRecordUpdate(node)

proc wrapInAnonymousFunction*(module: LspModule, lines: LineNumbers,
                              params: CodeActionParams): seq[CodeAction] =
  let self = WrapInAnonymousFunction(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  for (location, arguments, reserved) in self.functions:
    var names = NameGenerator()
    names.reserveVariableNames(reserved)
    var parts: seq[string]
    for typ in arguments: parts.add names.generateNameFromType(typ)
    let args = parts.join(", ")
    self.edits.insert(location.start, "fn(" & args & ") { ")
    self.edits.insert(location.stop, "(" & args & ") }")
    newCodeActionBuilder("Wrap in anonymous function").kind(cakRefactorRewrite)
      .changes(params.path, self.edits.edits).pushTo(result)
    self.edits.edits = @[]

# -- Remove an anonymous function wrapper ---------------------------------------

type UnwrapAnonymousFunction = ref object of Visit
  code: string
  edits: TextEdits
  params: CodeActionParams
  functions: seq[(SrcSpan, int, SrcSpan, int)]
    ## The anonymous function, where its body starts, the inner call and
    ## where its arguments start.

proc registerFunction(self: UnwrapAnonymousFunction, node: TypedExprFn) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  if node.kind.kind != flAnonymous: return
  let bodyStart = nextNonwhitespace(self.code, node.kind.vAnonymous.head.stop)
  # A single call, with exactly the function's arguments, in order.
  if node.body.len != 1 or node.body[0].kind != stExpression or
      node.body[0].vExpression.kind != teCall:
    return
  let call = node.body[0].vExpression.vCall
  if call.openParenthesis.isNone: return
  var outer, inner: seq[Option[string]]
  for a in node.arguments:
    case a.names.kind
    of agNamed: outer.add some(a.names.vNamed.name)
    of agDiscard: outer.add none(string)
    of agNamedLabelled, agLabelledDiscard: doAssert false, "unreachable"
  for a in call.arguments:
    if a.value.kind == teVar: inner.add some(a.value.vVar.name)
    else: inner.add none(string)
  if inner != outer: return
  self.functions.add (node.location, bodyStart, call.location, call.openParenthesis.get)

method visitTypedExprFn*(self: UnwrapAnonymousFunction, node: TypedExprFn) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  self.registerFunction(node)
  procCall Visit(self).visitTypedExprFn(node)

proc unwrapAnonymousFunction*(module: LspModule, lines: LineNumbers,
                              params: CodeActionParams): seq[CodeAction] =
  let self = UnwrapAnonymousFunction(code: module.code, edits: initTextEdits(lines),
                                     params: params)
  self.visitTypedModule(module.ast.definitions)
  for (outer, bodyStart, inner, argumentsStart) in self.functions:
    var edits = initTextEdits(lines)
    # The head and the `{`, keeping comments before the call.
    edits.delete(initSrcSpan(outer.start, nextNonwhitespace(module.code, bodyStart + 1)))
    # The call's arguments.
    edits.delete(initSrcSpan(argumentsStart, inner.stop))
    # The `}` and the spaces before it.
    edits.delete(initSrcSpan(previousNonwhitespace(module.code, outer.stop - 1), outer.stop))
    newCodeActionBuilder("Remove anonymous function wrapper").kind(cakRefactorRewrite)
      .changes(params.path, edits.edits).pushTo(result)

proc reserveModuleValueNames(self: var NameGenerator, definitions: TypedDefinitions) =
  ## The names of the module's constants, functions and imported modules.
  for constant in definitions.constants: self.addUsedName(constant.name)
  for function in definitions.functions:
    if function.name.isSome: self.addUsedName(function.name.get[1])
  for i in definitions.imports:
    let used = i.usedName
    self.addUsedName(if used.isSome: used.get else: i.module)

# -- Extract variable -----------------------------------------------------------

type
  ExtractVariablePosition = enum
    evInsideCaptureBody, evTopLevelStatement, evPipelineCall, evInsideCaseClause, evCallArg

  ExtractedToVariableKind = enum exExpression, exStartOfPipeline
  ExtractedToVariable = object
    kind: ExtractedToVariableKind
    location: SrcSpan
    name: string

  ExtractVariable = ref object of Visit
    module: LspModule
    edits: TextEdits
    params: CodeActionParams
    position: Option[ExtractVariablePosition]
    selectedExpression: Option[ExtractedToVariable]
    statementBeforeSelectedExpression: Option[SrcSpan]
    latestStatement: Option[SrcSpan]
    toBeWrapped: bool
    nameGenerator: NameGenerator

template insideNewScope(self: ExtractVariable, body: untyped) =
  ## Names taken inside a scope are free again after it.
  let names = self.nameGenerator
  body
  self.nameGenerator = names

template atOptionalPosition(self: ExtractVariable, newPosition: Option[ExtractVariablePosition],
                            body: untyped) =
  let previousStatement = self.latestStatement
  let previousPosition = self.position
  self.position = newPosition
  body
  self.position = previousPosition
  self.latestStatement = previousStatement

template atPosition(self: ExtractVariable, newPosition: ExtractVariablePosition,
                    body: untyped) =
  self.atOptionalPosition(some(newPosition), body)

proc generateCandidateName(self: ExtractVariable, typ: Type): string =
  result = self.nameGenerator.generateNameFromType(typ)
  self.nameGenerator.usedNames.excl result

method visitTypedStatement*(self: ExtractVariable, statement: TypedStatement) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(statement.location)):
    self.latestStatement = some(statement.location)
    procCall Visit(self).visitTypedStatement(statement)
    return
  if self.position == some(evInsideCaptureBody):
    discard
  elif self.position == some(evPipelineCall):
    self.latestStatement = some(statement.location)
  else:
    self.latestStatement = some(statement.location)
    self.statementBeforeSelectedExpression = self.latestStatement
  self.atPosition(evTopLevelStatement):
    procCall Visit(self).visitTypedStatement(statement)

method visitTypedFunction*(self: ExtractVariable, fun: TypedFunction) =
  let range = self.edits.srcSpanToLspRange(initSrcSpan(fun.location.start, fun.endPosition))
  if not within(self.params.range, range): return
  self.nameGenerator = NameGenerator()
  self.nameGenerator.reserveModuleValueNames(self.module.ast.definitions)
  procCall Visit(self).visitTypedFunction(fun)

method visitTypedAssignment*(self: ExtractVariable, assignment: TypedAssignment) =
  if assignment.pattern.kind == paVariable:
    self.nameGenerator.addUsedName(assignment.pattern.vVariable.name)
  procCall Visit(self).visitTypedAssignment(assignment)

method visitTypedExprPipeline*(self: ExtractVariable, node: TypedExprPipeline) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    procCall Visit(self).visitTypedExprPipeline(node)
    return
  let selection = self.edits.lspRangeToSrcSpan(self.params.range)
  let isInsideFirstStep = node.firstValue.location.contains(selection.start)
  var lastIncluded = none(TypedPipelineAssignment)
  for (assignment, _) in node.assignments:
    if assignment.location.contains(selection.stop):
      lastIncluded = some(assignment)
      break
  # A selection over the first steps extracts them all.
  if lastIncluded.isSome and isInsideFirstStep:
    let last = lastIncluded.get
    self.selectedExpression = some(ExtractedToVariable(kind: exStartOfPipeline,
      location: node.firstValue.location.merge(last.value[].location),
      name: self.generateCandidateName(last.value[].typ)))
    return
  self.atPosition(evPipelineCall):
    self.visitTypedPipelineAssignment(node.firstValue)
  for (assignment, _) in node.assignments:
    self.atPosition(evPipelineCall):
      self.visitTypedPipelineAssignment(assignment)
  self.atPosition(evPipelineCall):
    self.visitTypedExpr(node.final[])

method visitTypedExprCall*(self: ExtractVariable, node: TypedExprCall) =
  # Not a record constructor being called.
  if within(self.params.range, self.edits.srcSpanToLspRange(node.fun[].location)) and
      node.fun[].isRecordConstructorFunction:
    return
  procCall Visit(self).visitTypedExprCall(node)

method visitTypedExprRecordUpdate*(self: ExtractVariable, node: TypedExprRecordUpdate) =
  if within(self.params.range, self.edits.srcSpanToLspRange(node.constructor[].location)) and
      node.constructor[].isRecordConstructorFunction:
    return
  procCall Visit(self).visitTypedExprRecordUpdate(node)

method visitTypedExpr*(self: ExtractVariable, expr: TypedExpr) =
  let location = expr.location
  if not within(self.params.range, self.edits.srcSpanToLspRange(location)):
    procCall Visit(self).visitTypedExpr(expr)
    return
  if self.position == some(evTopLevelStatement) or self.position == some(evPipelineCall):
    self.atOptionalPosition(none(ExtractVariablePosition)):
      procCall Visit(self).visitTypedExpr(expr)
    return
  if expr.kind == teFn and expr.vFn.kind.kind == flAnonymous:
    self.atPosition(evTopLevelStatement):
      procCall Visit(self).visitTypedExpr(expr)
    return
  let extractable =
    case expr.kind
    of teInt, teFloat, teString, tePipeline, teFn, teTodo, teList, teCall, teBinOp, teCase,
       teRecordAccess, teTuple, teTupleIndex, teBitArray, teRecordUpdate, teNegateBool,
       teNegateInt: true
    of teVar: expr.vVar.constructor.variant.kind == vcRecord
    of tePanic, teEcho, teBlock, teModuleSelect, teInvalid, tePositionalAccess: false
  if extractable:
    if self.position != some(evCallArg):
      self.statementBeforeSelectedExpression = self.latestStatement
    self.selectedExpression = some(ExtractedToVariable(kind: exExpression,
      location: location, name: self.generateCandidateName(expr.typ)))
  procCall Visit(self).visitTypedExpr(expr)

method visitTypedUse*(self: ExtractVariable, use: TypedUse) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(use.call[].location)):
    procCall Visit(self).visitTypedUse(use)
    return
  self.statementBeforeSelectedExpression = some(use.call[].location)
  self.atPosition(evTopLevelStatement):
    procCall Visit(self).visitTypedUse(use)

method visitTypedClause*(self: ExtractVariable, clause: TypedClause) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(clause.location)):
    self.insideNewScope:
      procCall Visit(self).visitTypedClause(clause)
    return
  self.latestStatement = some(clause.then.location)
  self.toBeWrapped = true
  self.atPosition(evInsideCaseClause):
    self.insideNewScope:
      procCall Visit(self).visitTypedClause(clause)

method visitTypedExprBlock*(self: ExtractVariable, node: TypedExprBlock) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    self.insideNewScope:
      procCall Visit(self).visitTypedExprBlock(node)
    return
  var position = self.position
  if position == some(evInsideCaseClause):
    position = none(ExtractVariablePosition)
    self.toBeWrapped = false
  self.atOptionalPosition(position):
    self.insideNewScope:
      procCall Visit(self).visitTypedExprBlock(node)

method visitTypedExprFn*(self: ExtractVariable, node: TypedExprFn) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    self.insideNewScope:
      procCall Visit(self).visitTypedExprFn(node)
    return
  let position =
    case node.kind.kind
    of flCapture: some(evInsideCaptureBody)
    of flUse: some(evTopLevelStatement)
    of flAnonymous: self.position
  self.atOptionalPosition(position):
    self.insideNewScope:
      procCall Visit(self).visitTypedExprFn(node)

method visitTypedCallArg*(self: ExtractVariable, arg: TypedCallArg) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(arg.location)):
    procCall Visit(self).visitTypedCallArg(arg)
    return
  if arg.implicit == some(icRecordUpdate): return
  let position = if arg.isUseImplicitCallback: some(evTopLevelStatement) else: some(evCallArg)
  self.atOptionalPosition(position):
    procCall Visit(self).visitTypedCallArg(arg)

method visitTypedExprInvalid*(self: ExtractVariable, node: TypedExprInvalid) =
  if within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    self.selectedExpression = none(ExtractedToVariable)

proc extractVariable*(module: LspModule, lines: LineNumbers,
                      params: CodeActionParams): seq[CodeAction] =
  let self = ExtractVariable(module: module, edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.selectedExpression.isNone or self.statementBeforeSelectedExpression.isNone: return
  let extracted = self.selectedExpression.get
  let insertLocation = self.statementBeforeSelectedExpression.get
  let content = module.code.codeAt(extracted.location)
  let range = self.edits.srcSpanToLspRange(insertLocation)
  let indentSize = countIndentation(module.code, lines, range.start.line)
  var indent = " ".repeat(indentSize)
  var insertion =
    case extracted.kind
    of exExpression: "let " & extracted.name & " = " & content
    of exStartOfPipeline: "let " & extracted.name & " =\n" & indent & "  " & content & "\n"
  if self.toBeWrapped:
    let lineEnd = lines.lineStarts[range.stop.line + 1]
    self.edits.insert(lineEnd, indent & "}\n")
    indent.add "  "
    insertion = "{\n" & indent & insertion
  self.edits.insert(insertLocation.start, insertion & "\n" & indent)
  self.edits.replace(extracted.location, extracted.name)
  newCodeActionBuilder("Extract variable").kind(cakRefactorExtract)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Extract constant -----------------------------------------------------------

type
  ExtractableToConstant = enum ecComposedValue, ecSingleValue, ecAssignment

  ExtractConstant = ref object of Visit
    module: LspModule
    edits: TextEdits
    params: CodeActionParams
    selectedExpression: Option[SrcSpan]
    containerFunctionStart: Option[int]
    variantOfExtractable: Option[ExtractableToConstant]
    nameToUse: Option[string]
    valueToUse: Option[string]

proc canBeConstant(expr: TypedExpr, moduleConstants: HashSet[string]): bool =
  ## Whether the expression could be the value of a module constant.
  case expr.kind
  of teList:
    for element in expr.vList.elements:
      if not canBeConstant(element, moduleConstants): return false
    expr.vList.tail.isNone
  of teBitArray:
    for segment in expr.vBitArray.segments:
      if not canBeConstant(segment.value[], moduleConstants): return false
    for segment in expr.vBitArray.segments:
      for option in segment.options:
        if option.kind == baSize and not canBeConstant(option.vSize.value[], moduleConstants):
          return false
    true
  of teTuple:
    for element in expr.vTuple.elements:
      if not canBeConstant(element, moduleConstants): return false
    true
  of teInt, teFloat, teString: true
  of teVar:
    let variant = expr.vVar.constructor.variant
    (variant.kind == vcRecord and variant.vRecord.arity == 0) or
      expr.vVar.name in moduleConstants
  of teCall:
    if not expr.vCall.fun[].isRecordLiteral: return false
    for arg in expr.vCall.arguments:
      if not canBeConstant(arg.value, moduleConstants): return false
    true
  of teBinOp:
    expr.vBinOp.operator == boConcatenate and
      canBeConstant(expr.vBinOp.left[], moduleConstants) and
      canBeConstant(expr.vBinOp.right[], moduleConstants)
  of teBlock, tePipeline, teFn, teCase, teRecordAccess, tePositionalAccess, teModuleSelect,
     teTupleIndex, teTodo, tePanic, teEcho, teRecordUpdate, teNegateBool, teNegateInt,
     teInvalid: false

proc moduleConstantNames(module: LspModule): HashSet[string] =
  for constant in module.ast.definitions.constants: result.incl constant.name

proc generateNewNameForConstant(module: LspModule, expr: TypedExpr): string =
  var names = NameGenerator()
  names.reserveModuleValueNames(module.ast.definitions)
  names.generateNameFromType(expr.typ)

method visitTypedFunction*(self: ExtractConstant, fun: TypedFunction) =
  let range = self.edits.srcSpanToLspRange(initSrcSpan(fun.location.start, fun.endPosition))
  if not within(self.params.range, range): return
  # The constant goes before the function and its documentation (`///` included).
  self.containerFunctionStart = some(
    if fun.documentation.isSome: max(fun.documentation.get[0] - 3, 0)
    else: fun.location.start)
  procCall Visit(self).visitTypedFunction(fun)

method visitTypedAssignment*(self: ExtractConstant, assignment: TypedAssignment) =
  let location = initSrcSpan(assignment.location.start, assignment.pattern.location.stop)
  if not within(self.params.range, self.edits.srcSpanToLspRange(location)):
    procCall Visit(self).visitTypedAssignment(assignment)
    return
  if assignment.pattern.isVariable and
      canBeConstant(assignment.value, moduleConstantNames(self.module)):
    self.variantOfExtractable = some(ecAssignment)
    self.selectedExpression = some(assignment.location)
    self.nameToUse =
      if assignment.pattern.kind == paVariable: some(assignment.pattern.vVariable.name)
      else: none(string)
    self.valueToUse = some(self.module.code[assignment.value.location.start ..<
                                            assignment.location.stop])

method visitTypedExpr*(self: ExtractConstant, expr: TypedExpr) =
  let location = expr.location
  if not within(self.params.range, self.edits.srcSpanToLspRange(location)):
    procCall Visit(self).visitTypedExpr(expr)
    return
  if (self.variantOfExtractable.isNone or
      self.variantOfExtractable == some(ecComposedValue)) and
      canBeConstant(expr, moduleConstantNames(self.module)):
    self.variantOfExtractable =
      case expr.kind
      of teVar, teInt, teFloat, teString: some(ecSingleValue)
      of teList, teTuple, teBitArray, teBinOp, teCall: some(ecComposedValue)
      else: none(ExtractableToConstant)
    self.selectedExpression = some(location)
    self.nameToUse = some(generateNewNameForConstant(self.module, expr))
    self.valueToUse = some(self.module.code.codeAt(location))
  procCall Visit(self).visitTypedExpr(expr)

proc extractConstant*(module: LspModule, lines: LineNumbers,
                      params: CodeActionParams): seq[CodeAction] =
  let self = ExtractConstant(module: module, edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.selectedExpression.isNone or self.containerFunctionStart.isNone or
      self.variantOfExtractable.isNone or self.nameToUse.isNone or self.valueToUse.isNone:
    return
  let span = self.selectedExpression.get
  let name = self.nameToUse.get
  self.edits.insert(self.containerFunctionStart.get,
                    "const " & name & " = " & self.valueToUse.get & "\n\n")
  case self.variantOfExtractable.get
  of ecAssignment:
    # The whole `let` line goes, with its indentation and the newline before it.
    let range = self.edits.srcSpanToLspRange(span)
    let indentSize = countIndentation(module.code, lines, range.start.line)
    self.edits.delete(initSrcSpan(span.start - (indentSize + 1), span.stop))
  of ecComposedValue, ecSingleValue:
    self.edits.replace(span, name)
  newCodeActionBuilder("Extract constant").kind(cakRefactorExtract)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Extract function -----------------------------------------------------------

type
  StatementPosition = enum spTail, spNotTail

  ExtractedValueKind = enum evExpression, evStatements, evUse, evPipelineSteps
  ExtractedValue = object
    case kind: ExtractedValueKind
    of evExpression:
      expression: TypedExpr
    of evStatements, evUse, evPipelineSteps:
      location: SrcSpan
      position: StatementPosition ## For statements.
      typ: Type ## For statements and use; the return type for pipeline steps.
      useLineLocation: SrcSpan ## For use.
      beforeFirst: Option[Type] ## For pipeline steps.

  ExtractedFunction = ref object
    parameters: seq[(string, Type)]
    returnedVariables: seq[(string, Type)]
    value: ExtractedValue

  ExtractFunction = ref object of Visit
    module: LspModule
    edits: TextEdits
    params: CodeActionParams
    function: Option[ExtractedFunction]
    functionEndPosition: Option[int]
    lastStatementLocation: Option[SrcSpan]
    previousPipelineAssignmentType: Option[Type]

func spanOf(self: ExtractedValue): SrcSpan =
  ## Upstream `ExtractedValue::location` (a field is called that here).
  if self.kind == evExpression: self.expression.location else: self.location

proc newExtractedFunction(value: ExtractedValue): ExtractedFunction =
  ExtractedFunction(value: value)

proc tryAddPipelineStep(self: ExtractedFunction, stepType: Type, stepLocation: SrcSpan) =
  if self.value.kind == evPipelineSteps:
    self.value.typ = stepType
    self.value.location = self.value.location.merge(stepLocation)

proc functionName(self: ExtractFunction): string =
  ## `function`, or `function_2`, `function_3`... when taken.
  if "function" notin self.module.ast.typeInfo.values: return "function"
  var number = 2
  while true:
    let name = "function_" & $number
    if name notin self.module.ast.typeInfo.values: return name
    inc number

proc newFunctionText(name, parameters, returnType, body: string): string =
  "\n\nfn " & name & "(" & parameters & ") -> " & returnType & " {\n  " & body & "\n}"

proc extractAnonymousFunction(self: ExtractFunction, location, codeLocation: SrcSpan,
                              arguments: seq[TypedArg], returnType: Type, functionEnd: int) =
  let name = self.functionName
  self.edits.replace(location, name)
  var printer = newPrinter(self.module.ast.names)
  let returnTypeText = printer.printType(returnType)
  let body = self.module.code.codeAt(codeLocation)
  var names = NameGenerator()
  var parts: seq[string]
  for arg in arguments:
    let argName = arg.getVariableName
    if argName.isSome:
      parts.add argName.get & ": " & printer.printType(arg.typ)
    else:
      let generated = names.generateNameFromType(arg.typ)
      parts.add "_" & generated & ": " & printer.printType(arg.typ)
  self.edits.insert(functionEnd, newFunctionText(name, parts.join(", "), returnTypeText, body))

proc extractAnonymousFunctionWithCaptureHole(self: ExtractFunction,
    location, codeLocation: SrcSpan, argument: TypedArg, extraParameters: seq[(string, Type)],
    returnType: Type, functionEnd: int) =
  let name = self.functionName
  var extraNames: seq[string]
  for (n, _) in extraParameters: extraNames.add n
  self.edits.replace(location, name & "(_, " & extraNames.join(", ") & ")")
  var printer = newPrinter(self.module.ast.names)
  let returnTypeText = printer.printType(returnType)
  let body = self.module.code.codeAt(codeLocation)
  let argName = argument.getVariableName
  let argumentText =
    if argName.isSome: argName.get & ": " & printer.printType(argument.typ)
    else:
      var names = NameGenerator()
      "_" & names.generateNameFromType(argument.typ) & ": " & printer.printType(argument.typ)
  var extras: seq[string]
  for (n, t) in extraParameters: extras.add n & ": " & printer.printType(t)
  self.edits.insert(functionEnd, newFunctionText(name, argumentText & ", " & extras.join(", "),
                                                 returnTypeText, body))

proc extractAnonymousFunctionBody(self: ExtractFunction, location: SrcSpan,
    arguments: seq[TypedArg], extraParameters: seq[(string, Type)], returnType: Type,
    functionEnd: int) =
  let name = self.functionName
  var all: seq[(string, Type)]
  for arg in arguments:
    let n = arg.getVariableName
    if n.isSome: all.add (n.get, arg.typ)
  all.add extraParameters
  var callNames: seq[string]
  for (n, _) in all: callNames.add n
  self.edits.replace(location, name & "(" & callNames.join(", ") & ")")
  var printer = newPrinter(self.module.ast.names)
  let returnTypeText = printer.printType(returnType)
  let body = self.module.code.codeAt(location)
  var parts: seq[string]
  for (n, t) in all: parts.add n & ": " & printer.printType(t)
  self.edits.insert(functionEnd, newFunctionText(name, parts.join(", "), returnTypeText, body))

proc extractUnboundStatements(self: ExtractFunction, location, codeLocation: SrcSpan,
                              parameters: seq[(string, Type)], returnType: Type,
                              functionEnd: int) =
  let code = self.module.code.codeAt(codeLocation)
  let name = self.functionName
  var names: seq[string]
  for (n, _) in parameters: names.add n
  self.edits.replace(location, name & "(" & names.join(", ") & ")")
  var printer = newPrinter(self.module.ast.names)
  var parts: seq[string]
  for (n, t) in parameters: parts.add n & ": " & printer.printType(t)
  let returnTypeText = printer.printType(returnType)
  self.edits.insert(functionEnd, newFunctionText(name, parts.join(", "), returnTypeText, code))

proc extractBoundStatements(self: ExtractFunction, location: SrcSpan,
                            parameters, returnedVariables: seq[(string, Type)],
                            functionEnd: int) =
  let code = self.module.code.codeAt(location)
  var returnType: Type
  var returnValue: string
  if returnedVariables.len == 1:
    (returnValue, returnType) = returnedVariables[0]
  else:
    var names: seq[string]
    var types: seq[Type]
    for (n, t) in returnedVariables:
      names.add n
      types.add t
    returnValue = "#(" & names.join(", ") & ")"
    returnType = tupleType(types)
  let name = self.functionName
  var argNames: seq[string]
  for (n, _) in parameters: argNames.add n
  self.edits.replace(location,
                     "let " & returnValue & " = " & name & "(" & argNames.join(", ") & ")")
  var printer = newPrinter(self.module.ast.names)
  var parts: seq[string]
  for (n, t) in parameters: parts.add n & ": " & printer.printType(t)
  let returnTypeText = printer.printType(returnType)
  self.edits.insert(functionEnd, newFunctionText(name, parts.join(", "), returnTypeText,
                                                 code & "\n  " & returnValue))

proc extractPipelineSteps(self: ExtractFunction, location: SrcSpan, functionEnd: int,
                          parameters: seq[(string, Type)], beforeFirst: Option[Type],
                          returnType: Type) =
  let name = self.functionName
  let code = self.module.code.codeAt(location)
  var argNames: seq[string]
  for (n, _) in parameters: argNames.add n
  # A pipeline step with nothing else to pass stays a bare function name.
  let replacement =
    if beforeFirst.isSome and parameters.len == 0: name
    else: name & "(" & argNames.join(", ") & ")"
  self.edits.replace(location, replacement)
  var printer = newPrinter(self.module.ast.names)
  let returnTypeText = printer.printType(returnType)
  var all: seq[(string, Type)]
  var firstArgumentName = none(string)
  if beforeFirst.isSome:
    var generator = NameGenerator()
    for (n, _) in parameters: generator.addUsedName(n)
    let n = generator.generateNameFromType(beforeFirst.get)
    firstArgumentName = some(n)
    all.add (n, beforeFirst.get)
  all.add parameters
  var parts: seq[string]
  for (n, t) in all: parts.add n & ": " & printer.printType(t)
  var body: string
  if firstArgumentName.isSome:
    body = firstArgumentName.get & "\n  |> " & code
  else:
    body = code
    while body.startsWith("|>"): body = body[2 .. ^1]
  self.edits.insert(functionEnd, newFunctionText(name, parts.join(", "), returnTypeText, body))

proc registerReferencedVariable(self: ExtractFunction, name: string, typ: Type,
                                location, definitionLocation: SrcSpan) =
  ## A variable used inside and defined outside is a parameter; one defined
  ## inside and used outside is returned.
  if self.function.isNone: return
  let extracted = self.function.get
  let extractedLocation = extracted.value.spanOf
  if extractedLocation.containsSpan(location) and
      not extractedLocation.containsSpan(definitionLocation):
    for (v, _) in extracted.parameters:
      if v == name: return
    extracted.parameters.add (name, typ)
  elif extractedLocation.containsSpan(definitionLocation) and
      not extractedLocation.containsSpan(location):
    for (v, _) in extracted.returnedVariables:
      if v == name: return
    extracted.returnedVariables.add (name, typ)

proc canExtractExpression(self: ExtractFunction, expression: TypedExpr): bool =
  let expressionRange = self.edits.srcSpanToLspRange(expression.location)
  let selected = self.params.range
  if not overlaps(expressionRange, selected): return false
  if expression.kind == tePipeline:
    # From inside the first step to inside the last one.
    let firstStep = self.edits.srcSpanToLspRange(expression.vPipeline.firstValue.location)
    let lastStep = self.edits.srcSpanToLspRange(expression.vPipeline.final[].location)
    return positionWithin(selected.start, firstStep) and positionWithin(selected.stop, lastStep)
  not completelyWithin(selected, expressionRange)

proc canExtractStatement(self: ExtractFunction, statement: TypedStatement): bool =
  let statementRange = self.edits.srcSpanToLspRange(statement.location)
  let selected = self.params.range
  if not overlaps(statementRange, selected): return false
  case statement.kind
  of stExpression: self.canExtractExpression(statement.vExpression)
  of stUse, stAssert: not completelyWithin(selected, statementRange)
  of stAssignment:
    let valueRange = self.edits.srcSpanToLspRange(statement.vAssignment.value.location)
    not within(selected, valueRange) and not completelyWithin(selected, statementRange)

method visitTypedFunction*(self: ExtractFunction, fun: TypedFunction) =
  if within(self.params.range, self.edits.srcSpanToLspRange(fun.fullLocation)):
    self.functionEndPosition = some(fun.endPosition)
    self.lastStatementLocation =
      if fun.body.len > 0: some(fun.body[^1].location) else: none(SrcSpan)
    procCall Visit(self).visitTypedFunction(fun)

method visitTypedExprBlock*(self: ExtractFunction, node: TypedExprBlock) =
  let saved = self.lastStatementLocation
  self.lastStatementLocation =
    if node.statements.len > 0: some(node.statements[^1].location) else: none(SrcSpan)
  procCall Visit(self).visitTypedExprBlock(node)
  self.lastStatementLocation = saved

method visitTypedUse*(self: ExtractFunction, use: TypedUse) =
  let saved = self.lastStatementLocation
  if use.call[].kind == teCall and use.call[].vCall.arguments.len > 0:
    let last = use.call[].vCall.arguments[^1]
    if last.value.kind == teFn:
      let body = last.value.vFn.body
      self.lastStatementLocation = some(body[^1].location)
      for statement in body: self.visitTypedStatement(statement)
  procCall Visit(self).visitTypedUse(use)
  self.lastStatementLocation = saved

method visitTypedExpr*(self: ExtractFunction, expr: TypedExpr) =
  if self.function.isNone and self.canExtractExpression(expr):
    self.function = some(newExtractedFunction(ExtractedValue(kind: evExpression,
                                                              expression: expr)))
  let saved = self.lastStatementLocation
  if expr.kind == teFn: self.lastStatementLocation = some(expr.vFn.body[^1].location)
  procCall Visit(self).visitTypedExpr(expr)
  self.lastStatementLocation = saved

method visitTypedStatement*(self: ExtractFunction, statement: TypedStatement) =
  let statementLocation = statement.location
  if self.canExtractStatement(statement):
    let isInTailPosition = self.lastStatementLocation == some(statementLocation)
    let position = if statement.isUse or isInTailPosition: spTail else: spNotTail
    if self.function.isNone:
      case statement.kind
      of stExpression:
        if statement.vExpression.kind != tePipeline:
          self.function = some(newExtractedFunction(ExtractedValue(kind: evStatements,
            location: statementLocation, position: position, typ: statement.typ)))
      of stAssert, stAssignment:
        self.function = some(newExtractedFunction(ExtractedValue(kind: evStatements,
          location: statementLocation, position: position, typ: statement.typ)))
      of stUse:
        self.function = some(newExtractedFunction(ExtractedValue(kind: evUse,
          location: statement.vUse.call[].location,
          useLineLocation: statement.vUse.location, typ: statement.typ)))
    else:
      let f = self.function.get
      case f.value.kind
      of evUse:
        if f.value.location.containsSpan(statementLocation):
          let useLineRange = self.edits.srcSpanToLspRange(f.value.useLineLocation)
          if not f.value.useLineLocation.containsSpan(statementLocation) and
              not overlaps(useLineRange, self.params.range):
            self.function = some(ExtractedFunction(
              value: ExtractedValue(kind: evStatements, location: statementLocation,
                                    position: position, typ: statement.typ),
              parameters: f.parameters, returnedVariables: f.returnedVariables))
        else:
          f.value = ExtractedValue(kind: evStatements,
            location: f.value.location.merge(statementLocation), position: position,
            typ: statement.typ)
      of evExpression: discard
      of evStatements:
        f.value.location = f.value.location.merge(statementLocation)
        f.value.position = position
        f.value.typ = statement.typ
      of evPipelineSteps:
        f.value = ExtractedValue(kind: evStatements, location: f.value.location,
                                 position: position, typ: statement.typ)
  procCall Visit(self).visitTypedStatement(statement)

method visitTypedExprPipeline*(self: ExtractFunction, node: TypedExprPipeline) =
  self.previousPipelineAssignmentType = none(Type)
  self.visitTypedPipelineAssignment(node.firstValue)
  self.previousPipelineAssignmentType = some(node.firstValue.typ)
  for (assignment, _) in node.assignments:
    self.visitTypedPipelineAssignment(assignment)
    self.previousPipelineAssignmentType = some(assignment.typ)
  let finalRange = self.edits.srcSpanToLspRange(node.final[].location)
  if self.function.isSome and positionWithin(self.params.range.stop, finalRange):
    self.function.get.tryAddPipelineStep(node.final[].typ, node.final[].location)
  self.visitTypedExpr(node.final[])
  self.previousPipelineAssignmentType = none(Type)

method visitTypedPipelineAssignment*(self: ExtractFunction,
                                     assignment: TypedPipelineAssignment) =
  if not overlaps(self.params.range, self.edits.srcSpanToLspRange(assignment.location)): return
  if self.function.isNone:
    self.function = some(newExtractedFunction(ExtractedValue(kind: evPipelineSteps,
      location: assignment.location, beforeFirst: self.previousPipelineAssignmentType,
      typ: assignment.typ)))
  else:
    self.function.get.tryAddPipelineStep(assignment.typ, assignment.location)
  procCall Visit(self).visitTypedPipelineAssignment(assignment)

method visitTypedExprVar*(self: ExtractFunction, node: TypedExprVar) =
  if node.constructor.variant.kind == vcLocalVariable:
    self.registerReferencedVariable(node.name, node.constructor.typ, node.location,
                                    node.constructor.variant.vLocalVariable.location)

method visitTypedClauseGuardVar*(self: ExtractFunction, node: ClauseGuardVar[Type]) =
  self.registerReferencedVariable(node.name, node.typ, node.location, node.definitionLocation)

method visitTypedExprCase*(self: ExtractFunction, node: TypedExprCase) =
  let wasExtractingAlready = self.function.isSome
  procCall Visit(self).visitTypedExprCase(node)
  if wasExtractingAlready: return
  # A selection over a branch's patterns cannot be extracted.
  for clause in node.clauses:
    let leftHandSide = initSrcSpan(clause.patternLocation.start, clause.then.location.start - 1)
    if overlaps(self.params.range, self.edits.srcSpanToLspRange(leftHandSide)):
      self.function = none(ExtractedFunction)
      break

method visitTypedBitArraySizeVariable*(self: ExtractFunction,
                                       node: BitArraySizeVariable[Type]) =
  if node.constructor.isNone: return
  let variant = node.constructor.get[].variant
  if variant.kind == vcLocalVariable:
    self.registerReferencedVariable(node.name, node.typ, node.location,
                                    variant.vLocalVariable.location)

proc extractFunction*(module: LspModule, lines: LineNumbers,
                      params: CodeActionParams): seq[CodeAction] =
  if params.range.start == params.range.stop: return
  let self = ExtractFunction(module: module, edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.functionEndPosition.isNone or self.function.isNone: return
  let fend = self.functionEndPosition.get
  let extracted = self.function.get
  let value = extracted.value
  case value.kind
  of evExpression:
    let expression = value.expression
    if expression.kind == teBlock:
      let statements = expression.vBlock.statements
      self.extractUnboundStatements(expression.vBlock.location,
        statements[0].location.merge(statements[^1].location), extracted.parameters,
        statements[^1].typ, fend)
    elif expression.kind == teFn and expression.vFn.kind.kind == flAnonymous:
      let fn = expression.vFn
      let location = fn.body[0].location.merge(fn.body[^1].location)
      let returnType = fn.typ.returnType.get
      if extracted.parameters.len == 0:
        self.extractAnonymousFunction(fn.location, location, fn.arguments, returnType, fend)
      elif fn.arguments.len == 1:
        self.extractAnonymousFunctionWithCaptureHole(fn.location, location, fn.arguments[0],
          extracted.parameters, returnType, fend)
      else:
        self.extractAnonymousFunctionBody(location, fn.arguments, extracted.parameters,
                                          returnType, fend)
    else:
      let expressionType =
        if expression.kind == teFn and expression.vFn.kind.kind == flUse:
          expression.vFn.typ.fnTypes.get[1]
        else: expression.typ
      self.extractUnboundStatements(expression.location, expression.location,
                                    extracted.parameters, expressionType, fend)
  of evStatements:
    if value.position == spNotTail and extracted.returnedVariables.len > 0:
      self.extractBoundStatements(value.location, extracted.parameters,
                                  extracted.returnedVariables, fend)
    else:
      self.extractUnboundStatements(value.location, value.location, extracted.parameters,
                                    value.typ, fend)
  of evUse:
    self.extractUnboundStatements(value.location, value.location, extracted.parameters,
                                  value.typ, fend)
  of evPipelineSteps:
    self.extractPipelineSteps(value.location, fend, extracted.parameters, value.beforeFirst,
                              value.typ)
  newCodeActionBuilder("Extract function").kind(cakRefactorExtract)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Add type annotations -------------------------------------------------------

type
  TypeVariableCollector = ref object of Visit
    printer: ptr Printer

  AddAnnotations = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    printer: Printer

method visitTypeAstVar*(self: TypeVariableCollector, node: TypeAstVar) =
  self.printer[].registerTypeVariable(node.name)

proc collectTypeVariables(printer: var Printer, function: TypedFunction) =
  ## The type variables the function names in its annotations are taken.
  let collector = TypeVariableCollector(printer: addr printer)
  collector.visitTypedFunction(function)

method visitTypedAssignment*(self: AddAnnotations, assignment: TypedAssignment) =
  self.visitTypedExpr(assignment.value)
  let patternLocation = assignment.pattern.location
  let location = initSrcSpan(assignment.location.start, patternLocation.stop)
  if not overlaps(self.edits.srcSpanToLspRange(location), self.params.range): return
  if assignment.annotation.isSome: return
  if assignment.kind.kind == akGenerated: return
  self.edits.insert(patternLocation.stop, ": " & self.printer.printType(assignment.typ))

method visitTypedModuleConstant*(self: AddAnnotations, constant: TypedModuleConstant) =
  self.printer.clearTypeVariables()
  if not overlaps(self.edits.srcSpanToLspRange(constant.location), self.params.range): return
  if constant.annotation.isSome: return
  self.edits.insert(constant.nameLocation.stop, ": " & self.printer.printType(constant.typ))

method visitTypedFunction*(self: AddAnnotations, fun: TypedFunction) =
  self.printer.clearTypeVariables()
  collectTypeVariables(self.printer, fun)
  procCall Visit(self).visitTypedFunction(fun)
  let head =
    if fun.bodyStart.isSome: initSrcSpan(fun.location.start, fun.bodyStart.get)
    else: fun.location
  if not overlaps(self.edits.srcSpanToLspRange(head), self.params.range): return
  for argument in fun.arguments:
    if argument.annotation.isSome: continue
    self.edits.insert(argument.location.stop, ": " & self.printer.printType(argument.typ))
  if fun.returnAnnotation.isNone:
    self.edits.insert(fun.location.stop, " -> " & self.printer.printType(fun.returnType))

method visitTypedExprFn*(self: AddAnnotations, node: TypedExprFn) =
  procCall Visit(self).visitTypedExprFn(node)
  let location =
    case node.kind.kind
    of flCapture: return
    of flAnonymous: node.kind.vAnonymous.head
    of flUse: node.kind.vUse.location
  if not overlaps(self.edits.srcSpanToLspRange(location), self.params.range): return
  for argument in node.arguments:
    if argument.annotation.isSome: continue
    self.edits.insert(argument.location.stop, ": " & self.printer.printType(argument.typ))
  if node.returnAnnotation.isNone and node.kind.kind == flAnonymous:
    let pretty = self.printer.printType(node.typ.returnType.get)
    self.edits.insert(location.stop, " -> " & pretty)

proc addAnnotations*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                     actions: var seq[CodeAction]) =
  let self = AddAnnotations(edits: initTextEdits(lines), params: params,
                            printer: newPrinterWithoutTypeVariables(module.ast.names))
  self.visitTypedModule(module.ast.definitions)
  let title =
    case self.edits.edits.len
    of 0: return
    of 1: "Add type annotation"
    else: "Add type annotations"
  newCodeActionBuilder(title).kind(cakRefactor)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(actions)

# -- Annotate all top level definitions -----------------------------------------

type AnnotateTopLevelDefinitions = ref object of Visit
  module: LspModule
  edits: TextEdits
  params: CodeActionParams
  isHovering: bool ## Over a definition that needs annotations.

method visitTypedModuleConstant*(self: AnnotateTopLevelDefinitions,
                                 constant: TypedModuleConstant) =
  if constant.annotation.isSome: return
  if overlaps(self.edits.srcSpanToLspRange(constant.location), self.params.range):
    self.isHovering = true
  var printer = newPrinterWithoutTypeVariables(self.module.ast.names)
  self.edits.insert(constant.nameLocation.stop, ": " & printer.printType(constant.typ))

method visitTypedFunction*(self: AnnotateTopLevelDefinitions, fun: TypedFunction) =
  var toAnnotate: seq[TypedArg]
  for argument in fun.arguments:
    if argument.annotation.isNone: toAnnotate.add argument
  let needsReturn = fun.returnAnnotation.isNone
  if toAnnotate.len == 0 and not needsReturn: return
  if overlaps(self.edits.srcSpanToLspRange(fun.location), self.params.range):
    self.isHovering = true
  var printer = newPrinterWithoutTypeVariables(self.module.ast.names)
  collectTypeVariables(printer, fun)
  for argument in toAnnotate:
    self.edits.insert(argument.location.stop, ": " & printer.printType(argument.typ))
  if needsReturn:
    self.edits.insert(fun.location.stop, " -> " & printer.printType(fun.returnType))

proc annotateTopLevelDefinitions*(module: LspModule, lines: LineNumbers,
                                  params: CodeActionParams): seq[CodeAction] =
  let self = AnnotateTopLevelDefinitions(module: module, edits: initTextEdits(lines),
                                         params: params)
  self.visitTypedModule(module.ast.definitions)
  if not self.isHovering: return
  newCodeActionBuilder("Annotate all top level definitions").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Fill labels ----------------------------------------------------------------

type
  SelectedCallKind = enum sckValue, sckPattern

  SelectedCall = object
    location: SrcSpan
    fieldMap: FieldMap
    arguments: seq[CallArg[Unit]]
    kind: SelectedCallKind
    funType: Option[Type]
    enclosingFunction: Option[TypedFunction]

  FillInMissingLabelledArgs = ref object of Visit
    module: LspModule
    edits: TextEdits
    params: CodeActionParams
    useRightHandSideLocation: Option[SrcSpan]
    selectedCall: Option[SelectedCall]
    currentFunction: Option[TypedFunction]

  ScopeVariableCollector = ref object of Visit
    ## The variables in scope at the cursor, and their types.
    cursor: int
    variables: Table[string, Type]

proc emptyArgument[A](argument: CallArg[A]): CallArg[Unit] =
  CallArg[Unit](label: argument.label, location: argument.location, implicit: argument.implicit)

proc newScopeVariableCollector(cursor: int, definitions: TypedDefinitions): ScopeVariableCollector =
  result = ScopeVariableCollector(cursor: cursor)
  for constant in definitions.constants: result.variables[constant.name] = constant.typ

proc collectFromFunction(self: ScopeVariableCollector, fun: TypedFunction): Table[string, Type] =
  for arg in fun.arguments:
    let name = arg.getVariableName
    if name.isSome: self.variables[name.get] = arg.typ
  for statement in fun.body: self.visitTypedStatement(statement)
  self.variables

method visitTypedStatement*(self: ScopeVariableCollector, statement: TypedStatement) =
  if statement.location.start >= self.cursor: return
  procCall Visit(self).visitTypedStatement(statement)

method visitTypedAssignment*(self: ScopeVariableCollector, assignment: TypedAssignment) =
  if assignment.location.contains(self.cursor): self.visitTypedExpr(assignment.value)
  else: self.visitTypedPattern(assignment.pattern)

method visitTypedExprFn*(self: ScopeVariableCollector, node: TypedExprFn) = discard

method visitTypedExprBlock*(self: ScopeVariableCollector, node: TypedExprBlock) =
  if self.cursor >= node.location.stop: return
  procCall Visit(self).visitTypedExprBlock(node)

method visitTypedPatternVariable*(self: ScopeVariableCollector, node: PatternVariable[Type]) =
  if not node.name.startsWith('_'): self.variables[node.name] = node.typ

method visitTypedPatternAssign*(self: ScopeVariableCollector, node: PatternAssign[Type]) =
  self.visitTypedPattern(node.pattern[])
  if not node.name.startsWith('_'): self.variables[node.name] = node.pattern[].typ

proc formatLabel(label: string, kind: SelectedCallKind, funType: Option[Type],
                 fieldMap: FieldMap, variablesInScope: Table[string, Type]): string =
  if kind == sckPattern: return label & ":"
  # A variable of the label's name and the expected type is passed with `label:`.
  if label in variablesInScope:
    var expected = none(Type)
    if funType.isSome:
      let fnTypes = funType.get.fnTypes
      if fnTypes.isSome and label in fieldMap.fields:
        let index = fieldMap.fields[label]
        if index < fnTypes.get[0].len: expected = some(fnTypes.get[0][index])
    if expected.isSome and expected.get.sameAs(variablesInScope[label]):
      return label & ":"
  label & ": todo"

method visitTypedFunction*(self: FillInMissingLabelledArgs, fun: TypedFunction) =
  let previous = self.currentFunction
  self.currentFunction = some(fun)
  procCall Visit(self).visitTypedFunction(fun)
  self.currentFunction = previous

method visitTypedUse*(self: FillInMissingLabelledArgs, use: TypedUse) =
  let previous = self.useRightHandSideLocation
  self.useRightHandSideLocation = some(use.rightHandSideLocation)
  procCall Visit(self).visitTypedUse(use)
  self.useRightHandSideLocation = previous

method visitTypedConstantRecord*(self: FillInMissingLabelledArgs, node: ConstantRecord[Type]) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  if node.arguments.isSome and node.fieldMap.kind == inKnown:
    var arguments: seq[CallArg[Unit]]
    for a in node.arguments.get: arguments.add emptyArgument(a)
    self.selectedCall = some(SelectedCall(location: node.location,
      fieldMap: node.fieldMap.vKnown, arguments: arguments, kind: sckValue,
      funType: if node.recordConstructor.isSome: some(node.recordConstructor.get[].typ)
               else: none(Type),
      enclosingFunction: none(TypedFunction)))
  procCall Visit(self).visitTypedConstantRecord(node)

method visitTypedExprCall*(self: FillInMissingLabelledArgs, node: TypedExprCall) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  let fieldMap = node.fun[].fieldMap
  if fieldMap.isSome:
    var arguments: seq[CallArg[Unit]]
    for a in node.arguments: arguments.add emptyArgument(a)
    self.selectedCall = some(SelectedCall(
      location: self.useRightHandSideLocation.get(node.location),
      fieldMap: fieldMap.get, arguments: arguments, kind: sckValue,
      funType: some(node.fun[].typ), enclosingFunction: self.currentFunction))
  let previous = self.useRightHandSideLocation
  self.useRightHandSideLocation = none(SrcSpan)
  procCall Visit(self).visitTypedExprCall(node)
  self.useRightHandSideLocation = previous

method visitTypedPatternConstructor*(self: FillInMissingLabelledArgs,
                                     node: PatternConstructorFields[Type]) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  let fieldMap = node.constructor.fieldMap
  if fieldMap.isSome:
    var arguments: seq[CallArg[Unit]]
    for a in node.arguments: arguments.add emptyArgument(a)
    self.selectedCall = some(SelectedCall(location: node.location, fieldMap: fieldMap.get,
      arguments: arguments, kind: sckPattern, funType: none(Type),
      enclosingFunction: self.currentFunction))
  procCall Visit(self).visitTypedPatternConstructor(node)

proc fillInMissingLabelledArgs*(module: LspModule, lines: LineNumbers,
                                params: CodeActionParams): seq[CodeAction] =
  let self = FillInMissingLabelledArgs(module: module, edits: initTextEdits(lines),
                                       params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.selectedCall.isNone: return
  let call = self.selectedCall.get
  var isUseCall = false
  for arg in call.arguments:
    if arg.isUseImplicitCallback: isUseCall = true
  var missing = call.fieldMap.missingLabels(call.arguments)
  # The callback of a `use` is not filled in.
  if isUseCall and missing.len > 0: missing.setLen(missing.len - 1)
  if missing.len == 0: return
  let callLocation = call.location
  let hasParentheses = module.code[callLocation.stop - 1] == ')'
  let insertionStart = if hasParentheses: callLocation.stop - 1 else: callLocation.stop
  var hasCommaAfterLastArgument = false
  for i in countdown(call.arguments.high, 0):
    if not call.arguments[i].isImplicit:
      let stop = call.arguments[i].location.stop
      if stop <= insertionStart and insertionStart < module.code.len:
        hasCommaAfterLastArgument = ',' in module.code[stop .. insertionStart]
      break
  let collector = newScopeVariableCollector(callLocation.start, module.ast.definitions)
  let variablesInScope =
    if call.enclosingFunction.isSome: collector.collectFromFunction(call.enclosingFunction.get)
    else: collector.variables
  var labels: seq[string]
  for label in missing:
    labels.add formatLabel(label, call.kind, call.funType, call.fieldMap, variablesInScope)
  var labelsList = labels.join(", ")
  var hasExplicit = false
  for arg in call.arguments:
    if not arg.isImplicit: hasExplicit = true
  if hasExplicit and not hasCommaAfterLastArgument: labelsList = ", " & labelsList
  let edit = if hasParentheses: labelsList else: "(" & labelsList & ")"
  self.edits.insert(insertionStart, edit)
  newCodeActionBuilder("Fill labels").kind(cakQuickFix)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Fill unused fields ---------------------------------------------------------

type
  FillUnusedFieldsData = object
    positional: seq[Type]
    labelled: seq[(string, Type)]
    firstLabelledArgumentStart: Option[int]
    lastArgumentEnd: Option[int]
    spreadLocation: SrcSpan

  FillUnusedFields = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    data: Option[FillUnusedFieldsData]

method visitTypedPattern*(self: FillUnusedFields, pattern: TypedPattern) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(pattern.location)): return
  if pattern.kind == paConstructor and pattern.vConstructor.spread.isSome:
    let unused = pattern.unusedArguments
    if unused.isSome:
      let arguments = pattern.vConstructor.arguments
      var firstLabelled = none(int)
      for arg in arguments:
        if not arg.isImplicit and arg.label.isSome:
          firstLabelled = some(arg.location.start)
          break
      var lastEnd = none(int)
      for i in countdown(arguments.high, 0):
        if not arguments[i].isImplicit:
          lastEnd = some(arguments[i].location.stop)
          break
      self.data = some(FillUnusedFieldsData(positional: unused.get.positional,
        labelled: unused.get.labelled, firstLabelledArgumentStart: firstLabelled,
        lastArgumentEnd: lastEnd, spreadLocation: pattern.vConstructor.spread.get))
  procCall Visit(self).visitTypedPattern(pattern)

proc fillUnusedFields*(module: LspModule, lines: LineNumbers,
                       params: CodeActionParams): seq[CodeAction] =
  let self = FillUnusedFields(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.data.isNone: return
  let d = self.data.get
  if d.positional.len == 0 and d.labelled.len == 0: return
  if d.positional.len > 0:
    var names = NameGenerator()
    for (label, _) in d.labelled: names.addUsedName(label)
    var parts: seq[string]
    for typ in d.positional: parts.add names.generateNameFromType(typ)
    var positional = parts.join(", ")
    let insertAt = d.firstLabelledArgumentStart.get(d.spreadLocation.start)
    if d.lastArgumentEnd.isSome or d.labelled.len > 0: positional.add ", "
    self.edits.insert(insertAt, positional)
  if d.labelled.len > 0:
    var parts: seq[string]
    for (label, _) in d.labelled: parts.add label & ":"
    self.edits.replace(d.spreadLocation, parts.join(", "))
  elif d.lastArgumentEnd.isSome:
    self.edits.delete(initSrcSpan(d.lastArgumentEnd.get, d.spreadLocation.stop))
  else:
    self.edits.delete(d.spreadLocation)
  newCodeActionBuilder("Fill unused fields").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Remove redundant record update ---------------------------------------------

proc removeRedundantRecordUpdate*(module: LspModule, lines: LineNumbers,
                                  params: CodeActionParams): seq[CodeAction] =
  var edits = initTextEdits(lines)
  var spread = none(SrcSpan)
  for warning in module.ast.typeInfo.warnings:
    if warning.kind == waAllFieldsRecordUpdate and
        within(params.range, edits.srcSpanToLspRange(warning.vAllFieldsRecordUpdate.location)):
      spread = some(warning.vAllFieldsRecordUpdate.recordLocation)
      break
  if spread.isNone: return
  edits.delete(spread.get)
  newCodeActionBuilder("Remove redundant record update").kind(cakQuickFix)
    .changes(params.path, edits.edits).preferred(true).pushTo(result)

# -- Add omitted labels ---------------------------------------------------------

type AddOmittedLabels = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  arguments: Option[seq[(SrcSpan, Option[string], bool)]]
    ## Each argument, its omitted label and whether the shorthand fits.

method visitTypedExprCall*(self: AddOmittedLabels, node: TypedExprCall) =
  let fun = node.fun[]
  if not within(self.params.range, self.edits.srcSpanToLspRange(fun.location)):
    procCall Visit(self).visitTypedExprCall(node)
    return
  let fieldMap = fun.fieldMap
  if fieldMap.isNone:
    procCall Visit(self).visitTypedExprCall(node)
    return
  let indexToLabel = fieldMap.get.indicesToLabels
  var omitted: seq[(SrcSpan, Option[string], bool)]
  for index, argument in node.arguments:
    if argument.label.isSome:
      # A label the function does not have: nothing to offer.
      if argument.label.get notin fieldMap.get.fields: return
      continue
    if argument.isImplicit: continue
    let label = if index in indexToLabel: some(indexToLabel[index]) else: none(string)
    let shorthand = label.isSome and argument.value.kind == teVar and
                    argument.value.vVar.name == label.get
    omitted.add (argument.location, label, shorthand)
  self.arguments = some(omitted)

proc addOmittedLabels*(module: LspModule, lines: LineNumbers,
                       params: CodeActionParams): seq[CodeAction] =
  let self = AddOmittedLabels(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.arguments.isNone: return
  for (location, label, shorthand) in self.arguments.get:
    if label.isNone: continue
    if shorthand: self.edits.insert(location.stop, ":")
    else: self.edits.insert(location.start, label.get & ": ")
  newCodeActionBuilder("Add omitted labels").kind(cakRefactorRewrite)
    .changes(params.path, self.edits.edits).preferred(false).pushTo(result)

# -- Add missing type parameter -------------------------------------------------

type AddMissingTypeParameter = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  parametersLocation: Option[SrcSpan]
  hasExistingParameters: bool
  missingParameters: HashSet[string]

method visitTypedCustomType*(self: AddMissingTypeParameter, customType: TypedCustomType) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(customType.fullLocation)):
    return
  self.parametersLocation = some(initSrcSpan(customType.nameLocation.stop,
                                             customType.location.stop))
  self.hasExistingParameters = customType.typedParameters.len > 0
  var existing: HashSet[string]
  for p in customType.parameters: existing.incl p[1]
  for record in customType.constructors:
    for argument in record.arguments:
      if argument.ast.kind == tyVar and argument.ast.vVar.name notin existing:
        self.missingParameters.incl argument.ast.vVar.name

proc addMissingTypeParameter*(module: LspModule, lines: LineNumbers,
                              params: CodeActionParams): seq[CodeAction] =
  let self = AddMissingTypeParameter(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.parametersLocation.isNone or self.missingParameters.len == 0: return
  let location = self.parametersLocation.get
  var names: seq[string]
  for n in self.missingParameters: names.add n
  names.sort()
  var newParameters = names.join(", ")
  if self.hasExistingParameters:
    var hasTrailingComma = false
    for comma in module.extra.trailingCommas:
      if location.contains(comma): hasTrailingComma = true
    if not hasTrailingComma: newParameters = ", " & newParameters
    self.edits.insert(location.stop - 1, newParameters)
  else:
    self.edits.insert(location.stop, "(" & newParameters & ")")
  newCodeActionBuilder("Add missing type parameter").kind(cakQuickFix)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Replace `_` with a type ----------------------------------------------------

type ReplaceUnderscoreWithType = ref object of Visit
  edits: TextEdits
  params: CodeActionParams
  hoveredHole: Option[(Type, SrcSpan)]

method visitTypeAst*(self: ReplaceUnderscoreWithType, node: TypeAst,
                     inferredType: Option[Type]) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(node.location)): return
  procCall Visit(self).visitTypeAst(node, inferredType)

method visitTypeAstHole*(self: ReplaceUnderscoreWithType, node: TypeAstHole,
                         typ: Option[Type]) =
  if typ.isSome: self.hoveredHole = some((typ.get, node.location))

proc replaceUnderscoreWithType*(module: LspModule, lines: LineNumbers,
                                params: CodeActionParams): seq[CodeAction] =
  let self = ReplaceUnderscoreWithType(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.hoveredHole.isNone: return
  let (typ, location) = self.hoveredHole.get
  var printer = newPrinter(module.ast.names)
  self.edits.replace(location, printer.printType(typ))
  newCodeActionBuilder("Replace `_` with type").kind(cakQuickFix)
    .changes(params.path, self.edits.edits).preferred(true).pushTo(result)

# -- Generate a function ---------------------------------------------------------

func labelsAreCorrect[A](arguments: seq[CallArg[A]]): bool =
  ## No duplicate labels, and every labelled argument after the unlabelled ones.
  var labelledFound = false
  var used: HashSet[string]
  for argument in arguments:
    if argument.label.isSome:
      if argument.label.get in used: return false
      labelledFound = true
      used.incl argument.label.get
    elif labelledFound:
      return false
  true

proc generateNameFromExpression(self: var NameGenerator,
                                expression: TypedExpr): Option[string] =
  case expression.kind
  of teVar:
    let variant = expression.vVar.constructor.variant
    if variant.kind != vcRecord and not variant.isGeneratedVariable:
      return some(self.renameToAvoidShadowing(expression.vVar.name))
  of teRecordAccess:
    return some(self.renameToAvoidShadowing(expression.vRecordAccess.label))
  else: discard

proc generateLabelAndName(self: var NameGenerator, callArgument: Option[CallArg[TypedExpr]],
                          argumentType: Type): (Option[string], string) =
  let label = if callArgument.isSome: callArgument.get.label else: none(string)
  var name = none(string)
  if callArgument.isSome: name = self.generateNameFromExpression(callArgument.get.value)
  if name.isNone and label.isSome: name = some(self.renameToAvoidShadowing(label.get))
  if name.isNone: name = some(self.generateNameFromType(argumentType))
  (label, name.get)

type
  FunctionToGenerate = object
    module: Option[string]
    name: string
    argumentsTypes: seq[Type]
    givenArguments: Option[seq[CallArg[TypedExpr]]]
    returnType: Type
    previousDefinitionEnd: Option[int]

  GenerateFunction = ref object of Visit
    edits: TextEdits
    params: CodeActionParams
    lastVisitedDefinitionEnd: Option[int]
    functionToGenerate: Option[FunctionToGenerate]

proc trySaveFunctionToGenerate(self: GenerateFunction, name: string, functionType: Type,
                               givenArguments: Option[seq[CallArg[TypedExpr]]]) =
  let fnTypes = functionType.fnTypes
  if fnTypes.isNone: return
  self.functionToGenerate = some(FunctionToGenerate(
    name: name, argumentsTypes: fnTypes.get[0], givenArguments: givenArguments,
    returnType: fnTypes.get[1], previousDefinitionEnd: self.lastVisitedDefinitionEnd))

proc trySaveFunctionFromOtherModule(self: GenerateFunction, module, name: string,
                                    functionType: Type,
                                    givenArguments: Option[seq[CallArg[TypedExpr]]]) =
  let fnTypes = functionType.fnTypes
  if fnTypes.isNone or not isValidLowercaseName(name): return
  self.functionToGenerate = some(FunctionToGenerate(
    name: name, argumentsTypes: fnTypes.get[0], givenArguments: givenArguments,
    returnType: fnTypes.get[1], previousDefinitionEnd: self.lastVisitedDefinitionEnd,
    module: some(module)))

proc saveFromInvalid(self: GenerateFunction, info: InvalidExpression, typ: Type,
                     givenArguments: Option[seq[CallArg[TypedExpr]]]) =
  case info.kind
  of ieModuleSelect:
    self.trySaveFunctionFromOtherModule(info.vModuleSelect.moduleName,
      info.vModuleSelect.label, typ, givenArguments)
  of ieUnknownVariable:
    self.trySaveFunctionToGenerate(info.vUnknownVariable.name, typ, givenArguments)

method visitTypedFunction*(self: GenerateFunction, fun: TypedFunction) =
  self.lastVisitedDefinitionEnd = some(fun.endPosition)
  procCall Visit(self).visitTypedFunction(fun)

method visitTypedModuleConstant*(self: GenerateFunction, constant: TypedModuleConstant) =
  self.lastVisitedDefinitionEnd = some(constant.value[].location.stop)
  procCall Visit(self).visitTypedModuleConstant(constant)

method visitTypedExprInvalid*(self: GenerateFunction, node: TypedExprInvalid) =
  if within(self.params.range, self.edits.srcSpanToLspRange(node.location)) and
     node.extraInformation.isSome:
    self.saveFromInvalid(node.extraInformation.get, node.typ, none(seq[CallArg[TypedExpr]]))
  procCall Visit(self).visitTypedExprInvalid(node)

method visitTypedConstantInvalid*(self: GenerateFunction, node: ConstantInvalid[Type]) =
  if node.extraInformation.isSome and
     within(self.params.range, self.edits.srcSpanToLspRange(node.location)):
    self.saveFromInvalid(node.extraInformation.get, node.typ, none(seq[CallArg[TypedExpr]]))

method visitTypedExprCall*(self: GenerateFunction, node: TypedExprCall) =
  let fun = node.fun[]
  if within(self.params.range, self.edits.srcSpanToLspRange(fun.location)):
    if not labelsAreCorrect(node.arguments): return
    if fun.kind == teInvalid and fun.vInvalid.extraInformation.isSome:
      self.saveFromInvalid(fun.vInvalid.extraInformation.get, fun.vInvalid.typ,
                           some(node.arguments))
      return
  procCall Visit(self).visitTypedExprCall(node)

proc generateFunctionIn(self: GenerateFunction, module: LspModule, public: bool,
                        function: FunctionToGenerate, insertAt: int): seq[CodeAction] =
  # A name that is not a valid function name may be a variant: "Generate
  # variant" is offered instead.
  if not isValidLowercaseName(function.name): return
  # Labels and arguments live in different namespaces.
  var labelNames, argumentNames: NameGenerator
  var printer = newPrinterWithoutTypeVariables(module.ast.names)
  var arguments: seq[string]
  for index, argumentType in function.argumentsTypes:
    var callArgument = none(CallArg[TypedExpr])
    if function.givenArguments.isSome and index < function.givenArguments.get.len:
      callArgument = some(function.givenArguments.get[index])
    let (label, name) = argumentNames.generateLabelAndName(callArgument, argumentType)
    let prettyType = printer.printType(argumentType)
    if label.isSome:
      arguments.add labelNames.renameToAvoidShadowing(label.get) & " " & name & ": " & prettyType
    else:
      arguments.add name & ": " & prettyType
  let returnType = printer.printType(function.returnType)
  let publicity = if public: "pub " else: ""
  # The line numbers of the module that is edited, which may not be the one
  # where the action was asked for.
  self.edits.lineNumbers = initLineNumbers(module.code)
  self.edits.insert(insertAt, "\n\n" & publicity & "fn " & function.name & "(" &
    arguments.join(", ") & ") -> " & returnType & " {\n  todo\n}")
  newCodeActionBuilder("Generate function").kind(cakQuickFix)
    .changes(module.path, self.edits.edits).preferred(true).pushTo(result)

proc generateFunction*(module: LspModule, modules: Table[string, LspModule],
                       rootPackage: string, lines: LineNumbers,
                       params: CodeActionParams): seq[CodeAction] =
  ## `modules` are all the modules with source; upstream the compiler keeps
  ## only those of the root package.
  let self = GenerateFunction(edits: initTextEdits(lines), params: params)
  self.visitTypedModule(module.ast.definitions)
  if self.functionToGenerate.isNone: return
  let function = self.functionToGenerate.get
  if function.previousDefinitionEnd.isNone: return
  if function.module.isSome:
    if function.module.get notin modules: return
    let other = modules[function.module.get]
    if other.package != rootPackage: return
    self.generateFunctionIn(other, true, function, other.code.len)
  else:
    self.generateFunctionIn(module, false, function, function.previousDefinitionEnd.get)

# -- Generate a variant ----------------------------------------------------------

func isValidUppercaseName(name: string): bool =
  if name.len == 0 or name[0] notin {'A'..'Z'}: return false
  for c in name:
    if c notin {'A'..'Z', 'a'..'z', '0'..'9'}: return false
  true

type
  VariantArgumentsKind = enum vaExpressions, vaPatterns
  VariantArguments = object
    ## Upstream `Arguments`: of a call, or of a constructor pattern.
    case kind: VariantArgumentsKind
    of vaExpressions: expressions: seq[CallArg[TypedExpr]]
    of vaPatterns: patterns: seq[CallArg[Pattern[Type]]]

  VariantToGenerate = object
    name: string
    argumentsTypes: seq[Type]
    variantStart: int
    isQualified: bool
    endPosition: int
    constructorNames: HashSet[string]
    hasBraces: bool
    moduleName: string
    typ: Type
    givenArguments: Option[VariantArguments]

  GenerateVariant = ref object of Visit
    module: LspModule
    modules: ptr Table[string, LspModule]
    rootPackage: string
    params: CodeActionParams
    lines: LineNumbers
    variantToGenerate: Option[VariantToGenerate]

func len(self: VariantArguments): int =
  case self.kind
  of vaExpressions: self.expressions.len
  of vaPatterns: self.patterns.len

func label(self: VariantArguments, index: int): Option[string] =
  case self.kind
  of vaExpressions: self.expressions[index].label
  of vaPatterns: self.patterns[index].label

func types(self: VariantArguments): seq[Type] =
  case self.kind
  of vaExpressions:
    for a in self.expressions: result.add a.value.typ
  of vaPatterns:
    for a in self.patterns: result.add a.value.typ

proc findVariantToGenerate(self: GenerateVariant, isQualified: bool, nameLocation: SrcSpan,
                           typ: Type, givenArguments: Option[VariantArguments]):
                           Option[VariantToGenerate] =
  let name = codeAt(self.module.code, nameLocation)
  if not isValidUppercaseName(name): return
  var argumentsTypes: seq[Type]
  var customType = typ
  let fnTypes = typ.fnTypes
  if fnTypes.isSome:
    (argumentsTypes, customType) = fnTypes.get
  elif givenArguments.isSome:
    argumentsTypes = givenArguments.get.types
  let info = customType.namedTypeInformation
  if info.isNone: return
  let (moduleName, typeName, _) = info.get
  if moduleName notin self.modules[] or
     self.modules[][moduleName].package != self.rootPackage: return
  for definition in self.modules[][moduleName].ast.definitions.customTypes:
    if definition.name != typeName: continue
    var names: HashSet[string]
    for constructor in definition.constructors: names.incl constructor.name
    # Never a second variant with the same name.
    if name in names: continue
    return some(VariantToGenerate(
      name: name, argumentsTypes: argumentsTypes, variantStart: nameLocation.start,
      isQualified: isQualified, endPosition: definition.endPosition,
      constructorNames: names, hasBraces: definition.endPosition != definition.location.stop,
      moduleName: moduleName, typ: customType, givenArguments: givenArguments))

proc trySaveVariantToGenerate(self: GenerateVariant, isQualified: bool, nameLocation: SrcSpan,
                              typ: Type, givenArguments: Option[VariantArguments]) =
  let found = self.findVariantToGenerate(isQualified, nameLocation, typ, givenArguments)
  if found.isSome: self.variantToGenerate = found

method visitTypedExprInvalid*(self: GenerateVariant, node: TypedExprInvalid) =
  if within(self.params.range, srcSpanToLspRange(node.location, self.lines)):
    self.trySaveVariantToGenerate(false, node.location, node.typ, none(VariantArguments))
  procCall Visit(self).visitTypedExprInvalid(node)

method visitTypedExprCall*(self: GenerateVariant, node: TypedExprCall) =
  let fun = node.fun[]
  if within(self.params.range, srcSpanToLspRange(fun.location, self.lines)) and fun.isInvalid:
    if labelsAreCorrect(node.arguments):
      self.trySaveVariantToGenerate(fun.isModuleSelect, fun.location, fun.typ,
        some(VariantArguments(kind: vaExpressions, expressions: node.arguments)))
  else:
    procCall Visit(self).visitTypedExprCall(node)

method visitTypedPatternInvalid*(self: GenerateVariant, node: PatternInvalid[Type]) =
  if within(self.params.range, srcSpanToLspRange(node.location, self.lines)):
    self.trySaveVariantToGenerate(false, node.location, node.typ, none(VariantArguments))
  procCall Visit(self).visitTypedPatternInvalid(node)

method visitTypedPatternConstructor*(self: GenerateVariant,
                                     node: PatternConstructorFields[Type]) =
  if within(self.params.range, srcSpanToLspRange(node.location, self.lines)):
    if labelsAreCorrect(node.arguments):
      self.trySaveVariantToGenerate(node.module.isSome, node.nameLocation, node.typ,
        some(VariantArguments(kind: vaPatterns, patterns: node.arguments)))
  else:
    procCall Visit(self).visitTypedPatternConstructor(node)

proc generateVariant*(module: LspModule, modules: Table[string, LspModule],
                      rootPackage: string, lines: LineNumbers,
                      params: CodeActionParams): seq[CodeAction] =
  let self = GenerateVariant(module: module, modules: unsafeAddr modules,
                             rootPackage: rootPackage, params: params, lines: lines)
  self.visitTypedModule(module.ast.definitions)
  if self.variantToGenerate.isNone: return
  let variant = self.variantToGenerate.get
  let variantModule = modules[variant.moduleName]
  let inCurrentModule = variant.moduleName == module.name
  var currentEdits = initTextEdits(initLineNumbers(module.code))
  var variantEdits = initTextEdits(initLineNumbers(variantModule.code))

  # The new variant.
  var labelNames: NameGenerator
  var printer = newPrinter(module.ast.names)
  var arguments: seq[string]
  for index, argumentType in variant.argumentsTypes:
    var label = none(string)
    if variant.givenArguments.isSome and index < variant.givenArguments.get.len:
      label = variant.givenArguments.get.label(index)
    let prettyType = printer.printType(argumentType)
    if label.isSome: arguments.add labelNames.renameToAvoidShadowing(label.get) & ": " & prettyType
    else: arguments.add prettyType
  let text = if arguments.len == 0: variant.name
             else: variant.name & "(" & arguments.join(", ") & ")"
  let (newText, insertAt) =
    if variant.hasBraces: ("  " & text & "\n", variant.endPosition - 1)
    else: (" {\n  " & text & "\n}", variant.endPosition)
  if inCurrentModule: currentEdits.insert(insertAt, newText)
  else: variantEdits.insert(insertAt, newText)

  # From another module, the new variant is imported as its siblings are:
  # unqualified if any of them is, otherwise qualified where it is used.
  if not variant.isQualified and not inCurrentModule:
    for i in module.ast.definitions.imports:
      if i.module != variant.moduleName: continue
      var unqualified = false
      for value in i.unqualifiedValues:
        if value.name in variant.constructorNames: unqualified = true
      if unqualified:
        let (position, importText) = insertUnqualifiedImport(i, module.code, variant.name)
        currentEdits.insert(position, importText)
      else:
        currentEdits.insert(variant.variantStart, variant.moduleName & ".")
      break

  var titlePrinter = newPrinter(module.ast.names)
  var builder = newCodeActionBuilder("Generate `" & titlePrinter.printType(variant.typ) &
                                     "` variant")
    .kind(cakQuickFix).preferred(true)
  if inCurrentModule:
    builder = builder.changes(params.path, currentEdits.edits)
  else:
    if currentEdits.edits.len > 0: builder = builder.changes(params.path, currentEdits.edits)
    builder = builder.changes(variantModule.path, variantEdits.edits)
  builder.pushTo(result)

# -- Generate a type -------------------------------------------------------------

func definitionStartAndPublicityContaining(definitions: TypedDefinitions,
                                           position: int): Option[(int, bool)] =
  ## The start and publicity of the top level definition around `position`.
  var spans: seq[(SrcSpan, bool)]
  for f in definitions.functions: spans.add (f.fullLocation, f.publicity.isPublic)
  for t in definitions.customTypes: spans.add (t.fullLocation, t.publicity.isPublic)
  for a in definitions.typeAliases: spans.add (a.location, a.publicity.isPublic)
  for c in definitions.constants: spans.add (c.location, c.publicity.isPublic)
  for (span, public) in spans:
    if span.start <= position and position <= span.stop: return some((span.start, public))

proc codeActionGenerateType*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                             errors: seq[Error], actions: var seq[CodeAction]) =
  for error in errors:
    if error.kind != erUnknownType: continue
    let unknown = error.vUnknownType
    if not within(params.range, srcSpanToLspRange(unknown.location, lines)): continue
    # The stub goes just before the definition that uses it.
    let (insertAt, public) = definitionStartAndPublicityContaining(
      module.ast.definitions, unknown.location.start).get((module.code.len, false))
    let insertRange = srcSpanToLspRange(initSrcSpan(insertAt, insertAt), lines)
    let prefix = if public: "pub " else: ""
    let newText =
      if unknown.parameterNames.len == 0: prefix & "type " & unknown.name & "\n\n"
      else: prefix & "type " & unknown.name & "(" & unknown.parameterNames.join(", ") & ")\n\n"
    newCodeActionBuilder("Generate type").kind(cakQuickFix)
      .changes(params.path, @[TextEdit(range: insertRange, newText: newText)])
      .preferred(true).pushTo(actions)

# -- Generate a decoder or a JSON encoder ----------------------------------------

const
  DECODE_MODULE = "gleam/dynamic/decode"
  DYNAMIC_MODULE = "gleam/dynamic"
  DICT_MODULE = "gleam/dict"
  OPTION_MODULE = "gleam/option"
  JSON_MODULE = "gleam/json"
  JSON_PACKAGE_NAME = "gleam_json"
  STDLIB_PACKAGE = "gleam_stdlib"

type
  EncodingMode = enum emPlainString, emObjectWithTypeTag, emObjectWithNoTypeTag

  RecordLabelKind = enum rlLabeled, rlUnlabeled
  RecordField = object
    case kind: RecordLabelKind
    of rlLabeled: label: string
    of rlUnlabeled: index: int
    typ: Type

func encodingModeFor(customType: TypedCustomType): EncodingMode =
  let constructors = customType.constructors
  if constructors.len == 1:
    if constructors[0].arguments.len == 0: emPlainString else: emObjectWithNoTypeTag
  elif constructors.allIt(it.arguments.len == 0): emPlainString
  else: emObjectWithTypeTag

func fieldKey(self: RecordField): string =
  case self.kind
  of rlLabeled: "\"" & self.label & "\""
  of rlUnlabeled: $self.index

func variableName(self: RecordField): string =
  case self.kind
  of rlLabeled: result = self.label
  of rlUnlabeled:
    # 0 is a, 25 is z, 26 is aa.
    var index = self.index
    var characters: seq[char]
    while true:
      characters.add char(ord('a') + index mod 26)
      index = index div 26
      if index == 0: break
      dec index
    for i in countdown(characters.high, 0): result.add characters[i]

func namedType(package, module, name: string): Type =
  Type(kind: tpNamed, vNamed: TypeNamed(publicity: Publicity(kind: pbPublic),
    package: package, module: module, name: name))

proc maybeImport(edits: var TextEdits, module: LspModule, moduleName: string) =
  ## Imports `moduleName` in `module` unless it is already imported, or it is
  ## the module itself.
  if module.ast.names.isImported(moduleName) or module.name == moduleName: return
  let firstImportPos = positionOfFirstDefinitionIfImport(module.ast.definitions,
                                                         edits.lineNumbers)
  let importLocation = firstImportPos.get(Position())
  let newlines = addNewlinesAfterImport(importLocation, firstImportPos.isSome,
                                        edits.lineNumbers, module.code)
  edits.edits.add getImportEdit(importLocation, moduleName, newlines)

type
  DecoderPrinter = object
    typeName: string ## The type a decoder is printed for.
    typeModule: string
    modules: ptr Table[string, LspModule]
    importableModules: ptr Table[string, ModuleInterface]

proc decodeField(self: DecoderPrinter, printer: var Printer, field: RecordField,
                 indent: int): string

proc decoderFor(self: DecoderPrinter, printer: var Printer, typ: Type, indent: int): string =
  let m = printer.printModule(DECODE_MODULE)
  if typ.isBitArray: return m & ".bit_array"
  if typ.isBool: return m & ".bool"
  if typ.isFloat: return m & ".float"
  if typ.isInt: return m & ".int"
  if typ.isString: return m & ".string"
  if typ.isNilType: return m & ".success(Nil)"
  let elements = typ.tupleTypes
  if elements.isSome:
    var fields: seq[RecordField]
    for index, t in elements.get: fields.add RecordField(kind: rlUnlabeled, index: index, typ: t)
    let decoders = fields.mapIt(self.decodeField(printer, it, indent + 2)).join("\n")
    let pad = " ".repeat(indent)
    return "{\n" & decoders & "\n\n" & pad & "  " & m & ".success(#(" &
      fields.mapIt(it.variableName).join(", ") & "))\n" & pad & "}"
  let info = typ.namedTypeInformation
  if info.isSome:
    let (module, name, arguments) = info.get
    if module == "gleam/dynamic" and name == "Dynamic": return m & ".dynamic"
    if module == "gleam" and name == "List" and arguments.len == 1:
      return m & ".list(" & self.decoderFor(printer, arguments[0], indent) & ")"
    if module == "gleam/option" and name == "Option" and arguments.len == 1:
      return m & ".optional(" & self.decoderFor(printer, arguments[0], indent) & ")"
    if module == "gleam/dict" and name == "Dict" and arguments.len == 2:
      let key = self.decoderFor(printer, arguments[0], indent)
      return m & ".dict(" & key & ", " & self.decoderFor(printer, arguments[1], indent) & ")"
    if module == self.typeModule and name == self.typeName:
      return toSnakeCase(name) & "_decoder()"
  "todo as \"Decoder for " & printer.printType(typ) & "\""

proc decodeField(self: DecoderPrinter, printer: var Printer, field: RecordField,
                 indent: int): string =
  let decoder = self.decoderFor(printer, field.typ, indent)
  " ".repeat(indent) & "use " & field.variableName & " <- " &
    printer.printModule(DECODE_MODULE) & ".field(" & field.fieldKey & ", " & decoder & ")"

proc zeroValueForCustomType(self: DecoderPrinter, printer: var Printer,
                            customTypeModule, customTypeName: string,
                            path: var seq[(string, string)],
                            modulesToImport: var seq[string]): Option[string]

proc zeroValueForType(self: DecoderPrinter, printer: var Printer, typ: Type,
                      path: var seq[(string, string)],
                      modulesToImport: var seq[string]): Option[string] =
  ## A best effort zero value of a type, used for a failing decoder.
  if typ.isBitArray: return some("<<>>")
  if typ.isBool: return some("False")
  if typ.isFloat: return some("0.0")
  if typ.isInt: return some("0")
  if typ.isString: return some("\"\"")
  if typ.isList: return some("[]")
  if typ.isNilType: return some("Nil")
  let elements = typ.tupleTypes
  if elements.isSome:
    var zeroes: seq[string]
    for t in elements.get:
      let zero = self.zeroValueForType(printer, t, path, modulesToImport)
      if zero.isNone: return
      zeroes.add zero.get
    return some("#(" & zeroes.join(", ") & ")")
  let info = typ.namedTypeInformation
  if info.isNone: return
  let (module, name, _) = info.get
  template needs(m: string) =
    if m notin modulesToImport: modulesToImport.add m
  if module == OPTION_MODULE and name == "Option":
    needs OPTION_MODULE
    return some(printer.printModule(OPTION_MODULE) & ".None")
  if module == DYNAMIC_MODULE and name == "Dynamic":
    needs DYNAMIC_MODULE
    return some(printer.printModule(DYNAMIC_MODULE) & ".nil()")
  if module == DICT_MODULE and name == "Dict":
    needs DICT_MODULE
    return some(printer.printModule(DICT_MODULE) & ".new()")
  self.zeroValueForCustomType(printer, module, name, path, modulesToImport)

proc zeroValueForConstructor(self: DecoderPrinter, printer: var Printer,
                             customTypeModule, customTypeName: string,
                             constructor: TypeValueConstructor, insideCurrentModule: bool,
                             path: var seq[(string, string)],
                             modulesToImport: var seq[string]): Option[string] =
  path.add (customTypeModule, customTypeName)
  var zeroParams: seq[string]
  for parameter in constructor.parameters:
    let zero = self.zeroValueForType(printer, parameter.typ, path, modulesToImport)
    if zero.isNone: break
    zeroParams.add(if parameter.label.isSome: parameter.label.get & ": " & zero.get
                   else: zero.get)
  discard path.pop
  if zeroParams.len < constructor.parameters.len: return
  var name = constructor.name
  if not insideCurrentModule:
    # Qualified, and maybe imported.
    if customTypeModule notin modulesToImport: modulesToImport.add customTypeModule
    name = printer.printModule(customTypeModule) & "." & constructor.name
  if zeroParams.len == 0: some(name) else: some(name & "(" & zeroParams.join(", ") & ")")

proc zeroValueForCustomType(self: DecoderPrinter, printer: var Printer,
                            customTypeModule, customTypeName: string,
                            path: var seq[(string, string)],
                            modulesToImport: var seq[string]): Option[string] =
  ## Only for types of the current package, and never in a loop.
  if (customTypeModule, customTypeName) in path: return
  let insideCurrentModule = self.typeModule == customTypeModule
  if self.typeModule notin self.modules[]: return
  let currentInterface = self.modules[][self.typeModule].ast.typeInfo
  var typeInterface = currentInterface
  if not insideCurrentModule:
    if customTypeModule notin self.importableModules[]: return
    typeInterface = self.importableModules[][customTypeModule]
  if currentInterface.package != typeInterface.package: return
  if customTypeName notin typeInterface.typesValueConstructors: return
  let constructors = typeInterface.typesValueConstructors[customTypeName]
  # An opaque type cannot be built outside of its module.
  if not insideCurrentModule and constructors.opaque == opOpaque: return
  # The constructor with the fewest fields that works.
  let variants = constructors.variants.sortedByIt(it.parameters.len)
  for constructor in variants:
    let zero = self.zeroValueForConstructor(printer, customTypeModule, customTypeName,
      constructor, insideCurrentModule, path, modulesToImport)
    if zero.isSome: return zero

type GenerateDynamicDecoder = ref object of Visit
  module: LspModule
  params: CodeActionParams
  edits: TextEdits
  printer: Printer
  modules: ptr Table[string, LspModule]
  importableModules: ptr Table[string, ModuleInterface]
  actions: seq[CodeAction]

proc decoderPrinter(self: GenerateDynamicDecoder, typeName: string): DecoderPrinter =
  DecoderPrinter(typeName: typeName, typeModule: self.module.name, modules: self.modules,
                 importableModules: self.importableModules)

proc constructorDecoder(self: GenerateDynamicDecoder, mode: EncodingMode,
                        customType: TypedCustomType, constructor: TypedRecordConstructor,
                        nesting: int): Option[string] =
  let decodeModule = self.printer.printModule(DECODE_MODULE)
  # A variant encoded as a plain string has nothing else to decode.
  if mode == emPlainString:
    return some(decodeModule & ".success(" & constructor.name & ")")
  var fields: seq[RecordField]
  for argument in constructor.arguments:
    if argument.label.isNone: return
    fields.add RecordField(kind: rlLabeled, label: argument.label.get[1], typ: argument.typ)
  let printer = self.decoderPrinter(customType.name)
  var decoders: seq[string]
  for field in fields: decoders.add printer.decodeField(self.printer, field, nesting + 2)
  let indent = " ".repeat(nesting)
  if decoders.len == 0:
    return some(decodeModule & ".success(" & constructor.name & ")")
  some("{\n" & decoders.join("\n") & "\n" & indent & "  " & decodeModule & ".success(" &
    constructor.name & "(" & fields.mapIt(it.variableName & ":").join(", ") & "))\n" &
    indent & "}")

proc failureClause(self: GenerateDynamicDecoder, customType: TypedCustomType): string =
  ## The `_ -> decode.failure(...)` clause, for an unknown `type` field.
  let decodeModule = self.printer.printModule(DECODE_MODULE)
  let typeName = customType.name
  let printer = self.decoderPrinter(typeName)
  var modulesToImport: seq[string]
  var path: seq[(string, string)]
  let zero = printer.zeroValueForCustomType(self.printer, self.module.name, typeName, path,
                                            modulesToImport)
  if zero.isSome:
    for moduleName in modulesToImport: self.edits.maybeImport(self.module, moduleName)
    "    _ -> " & decodeModule & ".failure(" & zero.get & ", \"" & typeName & "\")"
  else:
    "    _ -> " & decodeModule & ".failure(todo as \"Zero value for " & typeName & "\", \"" &
      typeName & "\")"

proc customTypeDecoderBody(self: GenerateDynamicDecoder,
                           customType: TypedCustomType): Option[string] =
  # An external type with no constructors has no decoder.
  if customType.constructors.len == 0: return
  let mode = encodingModeFor(customType)
  # One constructor: no tag to tell the variants apart.
  if customType.constructors.len == 1 and mode == emObjectWithNoTypeTag:
    return self.constructorDecoder(mode, customType, customType.constructors[0], 0)
  let module = self.printer.printModule(DECODE_MODULE)
  let discriminant =
    if mode == emPlainString: "use variant <- " & module & ".then(" & module & ".string)"
    else: "use variant <- " & module & ".field(\"type\", " & module & ".string)"
  var clauses: seq[string]
  for constructor in customType.constructors:
    let body = self.constructorDecoder(mode, customType, constructor, 4)
    if body.isNone: return
    clauses.add "    \"" & toSnakeCase(constructor.name) & "\" -> " & body.get
  let failure = self.failureClause(customType)
  some("{\n  " & discriminant & "\n  case variant {\n" & clauses.join("\n") & "\n" & failure &
       "\n  }\n}")

method visitTypedCustomType*(self: GenerateDynamicDecoder, customType: TypedCustomType) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(customType.fullLocation)):
    return
  let name = toSnakeCase(customType.name) & "_decoder"
  let body = self.customTypeDecoderBody(customType)
  if body.isNone: return
  let parameters = if customType.parameters.len == 0: ""
                   else: "(" & customType.parameters.mapIt(it[1]).join(", ") & ")"
  let decoderType = self.printer.printType(namedType(STDLIB_PACKAGE, DECODE_MODULE, "Decoder"))
  self.edits.insert(customType.endPosition, "\n\nfn " & name & "() -> " & decoderType & "(" &
    customType.name & parameters & ") " & body.get)
  self.edits.maybeImport(self.module, DECODE_MODULE)
  newCodeActionBuilder("Generate dynamic decoder").kind(cakRefactor).preferred(false)
    .changes(self.params.path, self.edits.edits).pushTo(self.actions)
  self.edits.edits = @[]

proc generateDynamicDecoder*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                             modules: Table[string, LspModule],
                             importableModules: Table[string, ModuleInterface],
                             dependencies, devDependencies: HashSet[string],
                             actions: var seq[CodeAction]) =
  if STDLIB_PACKAGE notin dependencies and STDLIB_PACKAGE notin devDependencies: return
  let self = GenerateDynamicDecoder(module: module, params: params,
    edits: initTextEdits(lines), printer: newPrinterWithoutTypeVariables(module.ast.names),
    modules: unsafeAddr modules, importableModules: unsafeAddr importableModules)
  self.visitTypedModule(module.ast.definitions)
  actions.add self.actions

# The JSON encoder.

func isNilLike(typ: Type): bool =
  ## A field that is `Nil`, or a tuple of `Nil`s, is never needed to encode.
  if typ.isNilType: return true
  let elements = typ.tupleTypes
  elements.isSome and elements.get.allIt(isNilLike(it))

type JsonEncoderPrinter = object
  typeName: string ## The type an encoder is printed for.
  typeModule: string

proc encoderFor(self: JsonEncoderPrinter, printer: var Printer, encodedValue: string,
                typ: Type, indent: int): string =
  let m = printer.printModule(JSON_MODULE)
  let isCapture = encodedValue == "_"
  proc maybeCapture(function: string): string =
    if isCapture: function else: function & "(" & encodedValue & ")"
  if typ.isBool: return maybeCapture(m & ".bool")
  if typ.isFloat: return maybeCapture(m & ".float")
  if typ.isInt: return maybeCapture(m & ".int")
  if typ.isString: return maybeCapture(m & ".string")
  if typ.isNilType:
    return if isCapture: "fn(_) { " & m & ".null() }" else: m & ".null()"
  let pad = " ".repeat(indent)
  let elements = typ.tupleTypes
  if elements.isSome:
    let (value, newIndent) = if isCapture: ("value", indent + 4) else: (encodedValue, indent + 2)
    var encoders: seq[string]
    var allNil = true
    for index, t in elements.get:
      encoders.add self.encoderFor(printer, value & "." & $index, t, newIndent)
      allNil = allNil and isNilLike(t)
    let joined = encoders.join(",\n" & " ".repeat(newIndent))
    if isCapture:
      return "fn(" & (if allNil: "_" else: "value") & ") {\n" & pad & "  " & m &
        ".preprocessed_array([\n" & pad & "    " & joined & ",\n" & pad & "  ])\n" & pad & "}"
    return m & ".preprocessed_array([\n" & pad & "  " & joined & ",\n" & pad & "])"
  let info = typ.namedTypeInformation
  if info.isSome:
    let (module, name, arguments) = info.get
    if module == "gleam" and name == "List" and arguments.len == 1:
      return m & ".array(" & encodedValue & ", " &
        self.encoderFor(printer, "_", arguments[0], indent) & ")"
    if module == "gleam/option" and name == "Option" and arguments.len == 1:
      let none = printer.printConstructor("gleam/option", "None")
      let some = printer.printConstructor("gleam/option", "Some")
      let value = if isNilLike(arguments[0]): "_" else: "value"
      let encoder = self.encoderFor(printer, "value", arguments[0], indent + 2)
      return "case " & encodedValue & " {\n" & pad & "  " & none & " -> " & m & ".null()\n" &
        pad & "  " & some & "(" & value & ") -> " & encoder & "\n" & pad & "}"
    if module == "gleam/dict" and name == "Dict" and arguments.len == 2:
      let keyInfo = arguments[0].namedTypeInformation
      let stringify =
        if keyInfo.isSome and keyInfo.get[0] == "gleam" and keyInfo.get[1] == "String" and
           keyInfo.get[2].len == 0: "fn(string) { string }"
        else: "todo as \"Function to stringify " & printer.printType(arguments[0]) & "\""
      return m & ".dict(" & encodedValue & ", " & stringify & ", " &
        self.encoderFor(printer, "_", arguments[1], indent) & ")"
    if module == self.typeModule and name == self.typeName:
      return maybeCapture(toSnakeCase(name) & "_to_json")
  "todo as \"Encoder for " & printer.printType(typ) & "\""

proc encodeField(self: JsonEncoderPrinter, printer: var Printer, field: RecordField,
                 indent: int): string =
  let name = field.variableName
  " ".repeat(indent) & "#(\"" & name & "\", " &
    self.encoderFor(printer, name, field.typ, indent) & ")"

type GenerateJsonEncoder = ref object of Visit
  module: LspModule
  params: CodeActionParams
  edits: TextEdits
  printer: Printer
  actions: seq[CodeAction]

proc constructorEncoder(self: GenerateJsonEncoder, mode: EncodingMode,
                        constructor: TypedRecordConstructor, typeName: string,
                        nesting: int): Option[string] =
  let json = self.printer.printModule(JSON_MODULE)
  let tag = toSnakeCase(constructor.name)
  let indent = " ".repeat(nesting)
  if mode == emPlainString: return some(json & ".string(\"" & tag & "\")")
  let printer = JsonEncoderPrinter(typeName: typeName, typeModule: self.module.name)
  var fields: seq[string]
  # The type tag is always the first field.
  if mode == emObjectWithTypeTag:
    fields.add indent & "  #(\"type\", " & json & ".string(\"" & tag & "\"))"
  for argument in constructor.arguments:
    if argument.label.isNone: return
    let field = RecordField(kind: rlLabeled, label: argument.label.get[1], typ: argument.typ)
    fields.add printer.encodeField(self.printer, field, nesting + 2)
  some(json & ".object([\n" & fields.join(",\n") & ",\n" & indent & "])")

proc customTypeEncoderBody(self: GenerateJsonEncoder, recordName: string,
                           customType: TypedCustomType): Option[string] =
  if customType.constructors.len == 0: return
  let mode = encodingModeFor(customType)
  let first = customType.constructors[0]
  # One constructor: its fields are taken apart with a `let`.
  if customType.constructors.len == 1:
    let encoder = self.constructorEncoder(mode, first, customType.name, 2)
    if encoder.isNone: return
    var unpacking = ""
    if first.arguments.len > 0:
      var labels: seq[string]
      for argument in first.arguments:
        if argument.label.isSome: labels.add argument.label.get[1]
      unpacking = "let " & first.name & "(" & labels.join(":, ") & ":) = " & recordName & "\n  "
    return some(unpacking & encoder.get)
  var clauses: seq[string]
  for constructor in customType.constructors:
    let encoder = self.constructorEncoder(mode, constructor, customType.name, 4)
    if encoder.isNone: return
    if constructor.arguments.len == 0:
      clauses.add "    " & constructor.name & " -> " & encoder.get
    else:
      var unpacking: seq[string]
      for argument in constructor.arguments:
        if argument.label.isSome:
          unpacking.add(argument.label.get[1] & (if isNilLike(argument.typ): ": _" else: ":"))
      clauses.add "    " & constructor.name & "(" & unpacking.join(", ") & ") -> " & encoder.get
  some("case " & recordName & " {\n" & clauses.join("\n") & "\n  }")

method visitTypedCustomType*(self: GenerateJsonEncoder, customType: TypedCustomType) =
  if not within(self.params.range, self.edits.srcSpanToLspRange(customType.fullLocation)):
    return
  let recordName = toSnakeCase(customType.name)
  let name = recordName & "_to_json"
  let encoder = self.customTypeEncoderBody(recordName, customType)
  if encoder.isNone: return
  let jsonType = self.printer.printType(namedType(JSON_PACKAGE_NAME, JSON_MODULE, "Json"))
  let typ = if customType.parameters.len == 0: customType.name
            else: customType.name & "(" & customType.parameters.mapIt(it[1]).join(", ") & ")"
  self.edits.insert(customType.endPosition, "\n\nfn " & name & "(" & recordName & ": " & typ &
    ") -> " & jsonType & " {\n  " & encoder.get & "\n}")
  self.edits.maybeImport(self.module, JSON_MODULE)
  newCodeActionBuilder("Generate to-JSON function").kind(cakRefactor).preferred(false)
    .changes(self.params.path, self.edits.edits).pushTo(self.actions)
  self.edits.edits = @[]

proc generateJsonEncoder*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                          dependencies, devDependencies: HashSet[string],
                          actions: var seq[CodeAction]) =
  if JSON_PACKAGE_NAME notin dependencies and JSON_PACKAGE_NAME notin devDependencies: return
  let self = GenerateJsonEncoder(module: module, params: params, edits: initTextEdits(lines),
    printer: newPrinterWithoutTypeVariables(module.ast.names))
  self.visitTypedModule(module.ast.definitions)
  actions.add self.actions

# -- Fix the case of a name ------------------------------------------------------

proc codeActionFixNames*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                         errors: seq[Error], actions: var seq[CodeAction]) =
  ## Upstream in `engine.rs`: a name in the wrong case gets the right one.
  for error in errors:
    if error.kind != erBadName: continue
    let bad = error.vBadName
    let correction = correctNameCase(bad.name, bad.kind)
    let range = srcSpanToLspRange(bad.location, lines)
    if not overlaps(params.range, range): continue
    newCodeActionBuilder("Rename to " & correction).kind(cakQuickFix)
      .changes(params.path, @[TextEdit(range: range, newText: correction)])
      .preferred(true).pushTo(actions)

# -- Import a module -------------------------------------------------------------

func lastNameComponent(suggestion: ModuleSuggestion): string =
  let name = case suggestion.kind
    of msImportable: suggestion.vImportable
    of msImported: suggestion.vImported
  name.split('/')[^1]

proc codeActionImportModule*(module: LspModule, lines: LineNumbers, params: CodeActionParams,
                             errors: seq[Error], actions: var seq[CodeAction]) =
  ## An unknown module with a similar importable one: import it (or, when one
  ## with that last name is imported already, use its name).
  var missing: seq[(SrcSpan, seq[ModuleSuggestion])]
  for error in errors:
    if error.kind == erUnknownModule and error.vUnknownModule.suggestions.len > 0:
      missing.add (error.vUnknownModule.location, error.vUnknownModule.suggestions)
  if missing.len == 0: return
  let firstImportPos = positionOfFirstDefinitionIfImport(module.ast.definitions, lines)
  let importLocation = firstImportPos.get(Position())
  let newlines = addNewlinesAfterImport(importLocation, firstImportPos.isSome, lines,
                                        module.code)
  for (location, suggestions) in missing:
    let range = srcSpanToLspRange(location, lines)
    if not overlaps(params.range, range): continue
    for suggestion in suggestions:
      let name = suggestion.lastNameComponent
      var edits = @[TextEdit(range: range, newText: name)]
      var title: string
      if suggestion.kind == msImportable:
        edits.add getImportEdit(importLocation, suggestion.vImportable, newlines)
        title = "Import `" & suggestion.vImportable & "`"
      else:
        title = "Did you mean `" & name & "`"
      newCodeActionBuilder(title).kind(cakQuickFix).changes(params.path, edits)
        .preferred(true).pushTo(actions)

# -- Qualified to unqualified ----------------------------------------------------

type
  QualifiedConstructor = object
    `import`: TypedImport
    usedName: string ## The module's name where it is used.
    constructor {.exportc: "constructor_".}: string
    layer: Layer

  QualifiedToUnqualifiedFirstPass = ref object of Visit
    module: LspModule
    importableModules: ptr Table[string, ModuleInterface]
    params: CodeActionParams
    lines: LineNumbers
    qualifiedConstructor: Option[QualifiedConstructor]

  QualifiedToUnqualifiedSecondPass = ref object of Visit
    edits: TextEdits
    qualifiedConstructor: QualifiedConstructor

func constructorImport(self: QualifiedConstructor): string =
  if self.layer == laValue: self.constructor else: "type " & self.constructor

proc getModuleImport(self: QualifiedToUnqualifiedFirstPass, moduleName, constructor: string,
                     layer: Layer): Option[TypedImport] =
  for i in self.module.ast.definitions.imports:
    if i.usedName == some(moduleName) and i.module in self.importableModules[]:
      # Only when the module exports it: otherwise the code would not compile.
      template module: untyped = self.importableModules[][i.module]  # no copy
      let exports = if layer == laValue: module.getImportableValue(constructor).isSome
                    else: module.getImportableType(constructor).isSome
      if exports: result = some(i)
    else:
      # Not when another module already gives that name unqualified.
      let imported = if layer == laValue: i.unqualifiedValues else: i.unqualifiedTypes
      for value in imported:
        if value.usedName == constructor: return none(TypedImport)

proc saveQualified(self: QualifiedToUnqualifiedFirstPass, location: SrcSpan,
                   moduleAlias, name: string, layer: Layer) =
  if not within(self.params.range, srcSpanToLspRange(location, self.lines)): return
  let i = self.getModuleImport(moduleAlias, name, layer)
  if i.isSome:
    self.qualifiedConstructor = some(QualifiedConstructor(`import`: i.get,
      usedName: moduleAlias, constructor: name, layer: layer))

method visitTypeAstConstructor*(self: QualifiedToUnqualifiedFirstPass, node: TypeAstConstructor,
                                inferredArgumentsTypes: Option[seq[Type]]) =
  let moduleName = node.name.moduleName
  let name = node.name.name
  if moduleName.isSome and name.isSome:
    self.saveQualified(node.location, moduleName.get, name.get, laType)
  procCall Visit(self).visitTypeAstConstructor(node, inferredArgumentsTypes)

method visitTypedExprModuleSelect*(self: QualifiedToUnqualifiedFirstPass,
                                   node: TypedExprModuleSelect) =
  # Over the module's name too: `option.Some`.
  if node.constructor.kind == mvRecord:
    self.saveQualified(node.location, node.moduleAlias, node.constructor.vRecord.name, laValue)
  procCall Visit(self).visitTypedExprModuleSelect(node)

method visitTypedPatternConstructor*(self: QualifiedToUnqualifiedFirstPass,
                                     node: PatternConstructorFields[Type]) =
  if node.module.isSome and node.constructor.kind == inKnown:
    self.saveQualified(node.location, node.module.get[0], node.name, laValue)
  procCall Visit(self).visitTypedPatternConstructor(node)

method visitTypedConstantRecord*(self: QualifiedToUnqualifiedFirstPass,
                                 node: ConstantRecord[Type]) =
  if node.module.isSome:
    self.saveQualified(node.location, node.module.get[0], node.name, laValue)
  procCall Visit(self).visitTypedConstantRecord(node)

method visitTypedConstantVar*(self: QualifiedToUnqualifiedFirstPass, node: ConstantVar[Type]) =
  if node.module.isSome and node.constructor.isSome and
     node.constructor.get[].variant.kind == vcRecord:
    self.saveQualified(node.location, node.module.get[0], node.name, laValue)
  procCall Visit(self).visitTypedConstantVar(node)

proc removeModuleQualifier(self: QualifiedToUnqualifiedSecondPass, location: SrcSpan) =
  self.edits.delete(initSrcSpan(location.start,
    location.start + self.qualifiedConstructor.usedName.len + 1))

proc matches(self: QualifiedToUnqualifiedSecondPass, layer: Layer,
             moduleAlias, name: string): bool =
  let q = self.qualifiedConstructor
  q.layer == layer and q.usedName == moduleAlias and q.constructor == name

method visitTypeAstConstructor*(self: QualifiedToUnqualifiedSecondPass,
                                node: TypeAstConstructor,
                                inferredArgumentsTypes: Option[seq[Type]]) =
  let moduleName = node.name.moduleName
  let name = node.name.name
  if moduleName.isSome and name.isSome and self.matches(laType, moduleName.get, name.get):
    self.removeModuleQualifier(node.location)
  procCall Visit(self).visitTypeAstConstructor(node, inferredArgumentsTypes)

method visitTypedExprModuleSelect*(self: QualifiedToUnqualifiedSecondPass,
                                   node: TypedExprModuleSelect) =
  if node.constructor.kind == mvRecord and
     self.matches(laValue, node.moduleAlias, node.constructor.vRecord.name):
    self.removeModuleQualifier(node.location)
  procCall Visit(self).visitTypedExprModuleSelect(node)

method visitTypedPatternConstructor*(self: QualifiedToUnqualifiedSecondPass,
                                     node: PatternConstructorFields[Type]) =
  if node.module.isSome and node.constructor.kind == inKnown and
     self.matches(laValue, node.module.get[0], node.name):
    self.removeModuleQualifier(node.location)
  procCall Visit(self).visitTypedPatternConstructor(node)

method visitTypedConstantRecord*(self: QualifiedToUnqualifiedSecondPass,
                                 node: ConstantRecord[Type]) =
  if node.module.isSome and self.matches(laValue, node.module.get[0], node.name):
    self.removeModuleQualifier(node.location)
  procCall Visit(self).visitTypedConstantRecord(node)

method visitTypedConstantVar*(self: QualifiedToUnqualifiedSecondPass, node: ConstantVar[Type]) =
  if node.module.isSome and self.matches(laValue, node.module.get[0], node.name):
    self.removeModuleQualifier(node.location)
  procCall Visit(self).visitTypedConstantVar(node)

proc codeActionConvertQualifiedConstructorToUnqualified*(module: LspModule,
    importableModules: Table[string, ModuleInterface], lines: LineNumbers,
    params: CodeActionParams, actions: var seq[CodeAction]) =
  let first = QualifiedToUnqualifiedFirstPass(module: module,
    importableModules: unsafeAddr importableModules, params: params, lines: lines)
  first.visitTypedModule(module.ast.definitions)
  if first.qualifiedConstructor.isNone: return
  let q = first.qualifiedConstructor.get
  let second = QualifiedToUnqualifiedSecondPass(edits: initTextEdits(lines),
                                                qualifiedConstructor: q)
  second.visitTypedModule(module.ast.definitions)
  if second.edits.edits.len == 0: return
  # The import gets the name, unless it has it already.
  let imported = if q.layer == laValue: q.`import`.unqualifiedValues
                 else: q.`import`.unqualifiedTypes
  if not imported.anyIt(it.usedName == q.constructor):
    let (position, text) = insertUnqualifiedImport(q.`import`, module.code, q.constructorImport)
    second.edits.replace(initSrcSpan(position, position), text)
  newCodeActionBuilder("Unqualify " & q.usedName & "." & q.constructor).kind(cakRefactor)
    .changes(params.path, second.edits.edits).preferred(false).pushTo(actions)

# -- Unqualified to qualified ----------------------------------------------------

type
  UnqualifiedConstructor = object
    moduleName: string ## The name the module is used by.
    constructor {.exportc: "constructor_".}: UnqualifiedImport
    layer: Layer

  UnqualifiedToQualifiedFirstPass = ref object of Visit
    module: LspModule
    params: CodeActionParams
    lines: LineNumbers
    unqualifiedConstructor: Option[UnqualifiedConstructor]

  UnqualifiedToQualifiedSecondPass = ref object of Visit
    edits: TextEdits
    unqualifiedConstructor: UnqualifiedConstructor

proc fromValueConstructor(self: UnqualifiedToQualifiedFirstPass, moduleName, name: string) =
  self.unqualifiedConstructor = none(UnqualifiedConstructor)
  for i in self.module.ast.definitions.imports:
    if i.module != moduleName: continue
    for value in i.unqualifiedValues:
      if value.usedName != name: continue
      let used = i.usedName
      if used.isSome:
        self.unqualifiedConstructor = some(UnqualifiedConstructor(
          moduleName: used.get, constructor: value, layer: laValue))
      break
    if self.unqualifiedConstructor.isSome: return

proc fromTypeConstructor(self: UnqualifiedToQualifiedFirstPass, name: string) =
  self.unqualifiedConstructor = none(UnqualifiedConstructor)
  for i in self.module.ast.definitions.imports:
    for t in i.unqualifiedTypes:
      if t.usedName != name: continue
      let used = i.usedName
      if used.isSome:
        self.unqualifiedConstructor = some(UnqualifiedConstructor(
          moduleName: used.get, constructor: t, layer: laType))
      break
    if self.unqualifiedConstructor.isSome: return

func moduleOfVariant(variant: ValueConstructorVariant): Option[string] =
  case variant.kind
  of vcModuleConstant: some(variant.vModuleConstant.module)
  of vcModuleFn: some(variant.vModuleFn.module)
  of vcRecord: some(variant.vRecord.module)
  of vcLocalVariable: none(string)

method visitTypeAstConstructor*(self: UnqualifiedToQualifiedFirstPass, node: TypeAstConstructor,
                                inferredArgumentsTypes: Option[seq[Type]]) =
  let name = node.name.name
  if not node.name.isQualified and name.isSome and
     within(self.params.range, srcSpanToLspRange(node.location, self.lines)):
    self.fromTypeConstructor(name.get)
  procCall Visit(self).visitTypeAstConstructor(node, inferredArgumentsTypes)

method visitTypedExprVar*(self: UnqualifiedToQualifiedFirstPass, node: TypedExprVar) =
  if within(self.params.range, srcSpanToLspRange(node.location, self.lines)):
    let module = moduleOfVariant(node.constructor.variant)
    if module.isSome: self.fromValueConstructor(module.get, node.name)
  procCall Visit(self).visitTypedExprVar(node)

method visitTypedPatternConstructor*(self: UnqualifiedToQualifiedFirstPass,
                                     node: PatternConstructorFields[Type]) =
  if node.module.isNone and
     within(self.params.range, srcSpanToLspRange(node.location, self.lines)) and
     node.constructor.kind == inKnown:
    self.fromValueConstructor(node.constructor.vKnown.module, node.name)
  procCall Visit(self).visitTypedPatternConstructor(node)

method visitTypedConstantRecord*(self: UnqualifiedToQualifiedFirstPass,
                                 node: ConstantRecord[Type]) =
  if node.module.isNone and
     within(self.params.range, srcSpanToLspRange(node.location, self.lines)) and
     node.recordConstructor.isSome:
    let module = moduleOfVariant(node.recordConstructor.get[].variant)
    if module.isSome: self.fromValueConstructor(module.get, node.name)
  procCall Visit(self).visitTypedConstantRecord(node)

method visitTypedConstantVar*(self: UnqualifiedToQualifiedFirstPass, node: ConstantVar[Type]) =
  if node.module.isNone and
     within(self.params.range, srcSpanToLspRange(node.location, self.lines)) and
     node.constructor.isSome:
    let module = moduleOfVariant(node.constructor.get[].variant)
    if module.isSome: self.fromValueConstructor(module.get, node.name)
  procCall Visit(self).visitTypedConstantVar(node)

proc addModuleQualifier(self: UnqualifiedToQualifiedSecondPass, location: SrcSpan) =
  let u = self.unqualifiedConstructor
  self.edits.replace(initSrcSpan(location.start, location.start + u.constructor.usedName.len),
                     u.moduleName & "." & u.constructor.name)

method visitTypeAstConstructor*(self: UnqualifiedToQualifiedSecondPass,
                                node: TypeAstConstructor,
                                inferredArgumentsTypes: Option[seq[Type]]) =
  let name = node.name.name
  let u = self.unqualifiedConstructor
  if not node.name.isQualified and name.isSome and u.layer == laType and
     u.constructor.usedName == name.get:
    self.addModuleQualifier(node.location)
  procCall Visit(self).visitTypeAstConstructor(node, inferredArgumentsTypes)

method visitTypedExprVar*(self: UnqualifiedToQualifiedSecondPass, node: TypedExprVar) =
  let u = self.unqualifiedConstructor
  if u.layer == laValue and u.constructor.usedName == node.name and
     not node.constructor.isLocalVariable:
    self.addModuleQualifier(node.location)
  procCall Visit(self).visitTypedExprVar(node)

method visitTypedPatternConstructor*(self: UnqualifiedToQualifiedSecondPass,
                                     node: PatternConstructorFields[Type]) =
  let u = self.unqualifiedConstructor
  if node.module.isNone and u.layer == laValue and u.constructor.usedName == node.name:
    self.addModuleQualifier(node.location)
  procCall Visit(self).visitTypedPatternConstructor(node)

method visitTypedConstantRecord*(self: UnqualifiedToQualifiedSecondPass,
                                 node: ConstantRecord[Type]) =
  let u = self.unqualifiedConstructor
  if node.module.isNone and u.layer == laValue and u.constructor.usedName == node.name:
    self.addModuleQualifier(node.location)
  procCall Visit(self).visitTypedConstantRecord(node)

method visitTypedConstantVar*(self: UnqualifiedToQualifiedSecondPass, node: ConstantVar[Type]) =
  let u = self.unqualifiedConstructor
  if node.module.isNone and u.layer == laValue and u.constructor.usedName == node.name:
    self.addModuleQualifier(node.location)
  procCall Visit(self).visitTypedConstantVar(node)

proc codeActionConvertUnqualifiedConstructorToQualified*(module: LspModule,
    lines: LineNumbers, params: CodeActionParams, actions: var seq[CodeAction]) =
  let first = UnqualifiedToQualifiedFirstPass(module: module, params: params, lines: lines)
  first.visitTypedModule(module.ast.definitions)
  if first.unqualifiedConstructor.isNone: return
  let u = first.unqualifiedConstructor.get
  let second = UnqualifiedToQualifiedSecondPass(edits: initTextEdits(lines),
                                                unqualifiedConstructor: u)
  second.visitTypedModule(module.ast.definitions)
  if second.edits.edits.len == 0: return
  # The name leaves the import, with the comma and spaces after it.
  let code = module.code
  var last = u.constructor.location.stop
  while last < code.len and code[last] == ' ': inc last
  if last < code.len and code[last] == ',': inc last
  if last < code.len and code[last] == ' ': inc last
  second.edits.delete(initSrcSpan(u.constructor.location.start, last))
  newCodeActionBuilder("Qualify " & u.constructor.usedName & " as " & u.moduleName & "." &
    u.constructor.name).kind(cakRefactor).changes(params.path, second.edits.edits)
    .preferred(false).pushTo(actions)

# -- Create an unknown module ----------------------------------------------------

proc createUnknownModule*(module: LspModule, importableModules: Table[string, ModuleInterface],
                          lines: LineNumbers, params: CodeActionParams,
                          errors: seq[Error]): seq[CodeAction] =
  ## `import wobble/woo` of a module that does not exist offers to create it.
  var unknown = none(string)
  for error in errors:
    if error.kind != erUnknownModule: continue
    if within(params.range, srcSpanToLspRange(error.vUnknownModule.location, lines)):
      unknown = some(error.vUnknownModule.name)
  if unknown.isNone: return
  # A module with that last name exists: the programmer more likely wants it.
  for name in importableModules.keys:
    if name.split('/')[^1] == unknown.get: return
  let folder = module.origin.folderName
  newCodeActionBuilder("Create " & folder & "/" & unknown.get & ".gleam").kind(cakQuickFix)
    .documentChanges(@[DocumentChange(kind: dcCreateFile,
                                      path: folder & "/" & unknown.get & ".gleam")])
    .pushTo(result)
