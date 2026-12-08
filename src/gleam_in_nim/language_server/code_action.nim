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

import std/[algorithm, options, sets, strutils, tables, unicode]
import pkg/bigints
import ../[ast, located, rust_enum, src_span, strings, typ]
import ../parse/lexer
import ../typ/[fields, printer]
import ../ast/visit
import ../typ/[error, module_interface]
import ./[lib, reference]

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
