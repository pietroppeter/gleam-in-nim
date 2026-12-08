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

import std/[algorithm, options, sets, strutils, tables]
import pkg/bigints
import ../[ast, located, rust_enum, src_span, typ]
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
