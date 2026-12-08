## port-of: compiler-core/src/javascript.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/javascript.rs.

## The JavaScript code generator: a typed module in, a JavaScript module (and
## a TypeScript declaration file) out, as documents of the pretty printer.
##
## Upstream's `javascript.rs` has four submodules. Here `expression.rs` and
## `decision.rs` are files included into this one, because they and the
## module generator call each other; `import.rs` is a module of its own
## (`javascript/imports.nim`, as `import` is a keyword of Nim), and
## `typescript.rs` is included at the end. The parts of the source map are in
## `javascript/source_map.nim`.
##
## How this differs from the Rust:
##
## - There is no arena: a `Document` is a value of `pretty.nim`.
## - `UsageTracker` is a `ref`, because upstream lends `&mut` of it to every
##   expression generator a module makes.
## - Upstream's `imbl::HashMap` (a persistent map, cloned cheaply) is a
##   `Table`, copied when upstream clones.

import std/[algorithm, options, sets, strutils, tables]
from std/unicode import runeAt
import pkg/bigints
import ./[ast, build, pretty, sourcemap, src_span, strings, typ]
import ./exhaustiveness
import ./typ/module_interface
import ./javascript/[imports, source_map]
import ./rust_debug

export imports.JavaScriptCodegenTarget

const ECHO_TEMPLATE* = staticRead("templates/echo.mjs")
  ## Upstream's `templates/echo.mjs`, copied unchanged.
const PRELUDE* = staticRead("templates/prelude.mjs")
  ## Upstream's `templates/prelude.mjs`, copied unchanged: the module every
  ## generated JavaScript module imports. The build tool writes it as
  ## `build/<mode>/javascript/prelude.mjs`.
const PRELUDE_TS_DEF* = staticRead("templates/prelude.d.mts")
  ## Upstream's `templates/prelude.d.mts`, copied unchanged: its TypeScript
  ## declarations.

type
  TypedModule = Module[ModuleInterface, TypedDefinitions]

  StdlibPackage* = enum
    ## Upstream in `build/package_compiler.rs`: whether the standard library
    ## is among the packages being compiled.
    spPresent
    spMissing

  TypeScriptDeclarations* = enum
    ## Upstream in `codegen.rs`.
    tsNone
    tsEmit

  TypeVariant = object
    package: string
    module: string
    typeName: string
    name: string

  UsageTracker = ref object
    okUsed: bool
    toListUsed: bool
    listEmptyClassUsed: bool
    listEmptyConstUsed: bool
    listNonEmptyClassUsed: bool
    prependUsed: bool
    errorUsed: bool
    intRemainderUsed: bool
    makeErrorUsed: bool
    customTypeUsed: bool
    intDivisionUsed: bool
    floatDivisionUsed: bool
    objectEqualityUsed: bool
    bitArrayLiteralUsed: bool
    bitArraySliceUsed: bool
    bitArraySliceToFloatUsed: bool
    bitArraySliceToIntUsed: bool
    sizedIntegerSegmentUsed: bool
    stringBitArraySegmentUsed: bool
    stringUtf16BitArraySegmentUsed: bool
    stringUtf32BitArraySegmentUsed: bool
    codepointBitArraySegmentUsed: bool
    codepointUtf16BitArraySegmentUsed: bool
    codepointUtf32BitArraySegmentUsed: bool
    floatBitArraySegmentUsed: bool
    echoUsed: bool
    variantConstantsUsed: Table[TypeVariant, Option[string]]
      ## Keeps track of each time a fieldless variant is constructed, so we can
      ## import the singleton constant. Optionally contains an alias, if the variant
      ## was imported unqualified and aliased.
    variantsUsedInInstanceof: HashSet[TypeVariant]
      ## Fieldless variants that are used in `instanceof` checks during pattern
      ## matching or comparison. If we're only using a fieldless variant for
      ## construction, we don't need to import the variant class itself, just it
      ## singleton constant. However, if we are using `instanceof`, we still need
      ## to import it.

  Generator = ref object
    lineNumbers: LineNumbers
    module: TypedModule
    tracker: UsageTracker
    moduleScope: Table[string, int]
    currentModuleNameSegmentsCount: int
    typescript: TypeScriptDeclarations
    sourceMapBuilder: Option[SourceMapBuilder]
    stdlibPackage: StdlibPackage
    srcPath: string
      ## Relative path to the module, surrounded in `"`s to make it a string, and with `\`s escaped
      ## to `\\`.

  ModuleConfig* = object
    module*: TypedModule
    lineNumbers*: LineNumbers
    src*: string
    typescript*: TypeScriptDeclarations
    sourceMap*: bool
    stdlibPackage*: StdlibPackage
    path*: string
    projectRoot*: string

func `<`(a, b: TypeVariant): bool =
  (a.package, a.module, a.typeName, a.name) < (b.package, b.module, b.typeName, b.name)

func cmp(a, b: TypeVariant): int =
  cmp((a.package, a.module, a.typeName, a.name), (b.package, b.module, b.typeName, b.name))

func lastSegment(name: string): string = name.rsplit('/', maxsplit = 1)[^1]

# -- Free helpers ----------------------------------------------------------

func isUsableJsIdentifier(word: string): bool =
  word notin [
    # Keywords and reserved words
    # https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Lexical_grammar
    "await", "arguments", "break", "case", "catch", "class", "const", "continue",
    "debugger", "default", "delete", "do", "else", "enum", "export", "extends", "eval",
    "false", "finally", "for", "function", "if", "implements", "import", "in",
    "instanceof", "interface", "let", "new", "null", "package", "private", "protected",
    "public", "return", "static", "super", "switch", "this", "throw", "true", "try",
    "typeof", "var", "void", "while", "with", "yield",
    # `undefined` to avoid any unintentional overriding.
    "undefined",
    # `then` to avoid a module that defines a `then` function being
    # used as a `thenable` in JavaScript when the module is imported
    # dynamically, which results in unexpected behaviour.
    # It is rather unfortunate that we have to do this.
    "then"]

func isUsableJsProperty(label: string): bool =
  # `then` to avoid a custom type that defines a `then` function being
  # used as a `thenable` in Javascript.
  # `constructor` to avoid unintentional overriding of the constructor of
  # records, leading to potential runtime crashes while using `withFields`.
  # `prototype` and `__proto__` to avoid unintentionally overriding the
  # prototype chain.
  label notin ["then", "constructor", "prototype", "__proto__"]

func escapeIdentifier(word: string): string = word & "$"

func maybeEscapeIdentifierString(word: string): string =
  if isUsableJsIdentifier(word): word else: escapeIdentifier(word)

func maybeEscapeIdentifier(word: string): string =
  if isUsableJsIdentifier(word): word else: escapeIdentifier(word)

func maybeEscapeProperty(label: string): string =
  if isUsableJsProperty(label): label else: escapeIdentifier(label)

proc jsBool(b: bool): Document =
  ## Upstream `bool`.
  if b: trueLowercaseDocument else: falseLowercaseDocument

const SAFE_INT_SEGMENT_MAX_SIZE = 48
  ## Int segments <= 48 bits wide in bit arrays are within JavaScript's safe range and are evaluated
  ## at compile time when all inputs are known. This is done for both bit array expressions and
  ## pattern matching.
  ##
  ## Int segments of any size could be evaluated at compile time, but currently aren't due to the
  ## potential for causing large generated JS for inputs such as `<<0:8192>>`.

proc bitArraySegmentIntValueToBytes(value: BigInt, size: BigInt,
    endianness: ast.Endianness): seq[uint8] =
  ## Evaluates the value of an Int segment in a bit array into its corresponding bytes. This avoids
  ## needing to do the evaluation at runtime when all inputs are known at compile-time.
  var value = value
  # Clamp negative sizes to zero
  let clamped = max(size, initBigInt(0))
  # Convert size to u32. This is safe because this function isn't called with a size greater
  # than `SAFE_INT_SEGMENT_MAX_SIZE`.
  let size = toInt[int](clamped).get
  # Convert negative number to two's complement representation
  if value < initBigInt(0):
    let valueModulus = pow(initBigInt(2), size)
    # Rust's `%` keeps the sign of the dividend, as `bigints`' `mod` does not.
    var remainder = value mod valueModulus
    if remainder > initBigInt(0): remainder -= valueModulus
    value = valueModulus + remainder
  # Convert value to the desired number of bytes
  var bytes = newSeq[uint8](size div 8)
  for byte in bytes.mitems:
    byte = uint8(toInt[int](value mod initBigInt(256)).get)
    value = value div initBigInt(256)
  if endianness.isBig:
    bytes.reverse
  bytes

proc wrapArguments(arguments: openArray[Document]): Document =
  emptyBreakDocument
    .append(join(arguments, commaBreakDocument))
    .nest(INDENT)
    .append(emptyBreakDocument)
    .surround(openParenDocument, closeParenDocument)
    .group

proc wrapObject(items: openArray[(Document, Option[Document])]): Document =
  var fields: seq[Document]
  for (key, value) in items:
    if value.isSome: fields.add docvec(key, colonSpaceDocument, value.get)
    else: fields.add key
  if items.len == 0:
    openCloseCurlyDocument
  else:
    docvec(
      docvec(openCurlyDocument, breakableSpaceDocument, join(fields, commaBreakDocument))
        .nest(INDENT)
        .append(breakableSpaceDocument)
        .group,
      closeCurlyDocument)

proc funArguments(arguments: openArray[TypedArg], tailRecursionUsed: bool): Document =
  var discards = 0
  var docs: seq[Document]
  for argument in arguments:
    let name = argument.getVariableName
    if name.isNone:
      docs.add(if discards == 0: underscoreDocument else: toDoc("_" & $discards))
      inc discards
    elif tailRecursionUsed:
      docs.add toDoc("loop$" & name.get)
    else:
      docs.add toDoc(maybeEscapeIdentifier(name.get))
  wrapArguments(docs)

proc jsdocComment(documentation: string, publicity: Publicity): Document =
  # We start with the documentation of the function
  var lines: seq[Document]
  for line in documentation.strip(leading = false).split('\n'):
    # Each comment line is turned into a zero width string.
    # We actually don't need to know how long a comment string is
    # because comments will never be split anyway.
    # So this saves us a lot of useless grapheme counting that would
    # otherwise have to happen if we just turned the string into a
    # regular document.
    lines.add zeroWidthStr(" *" & line.replace("*/", "*\\/"))
  let docBody = join(lines, lineDocument)
  var doc = docvec(slashTimesTimesDocument, lineDocument, docBody, lineDocument)
  if not publicity.isPublic:
    # If the function is not public we hide the documentation using
    # the `@ignore` tag: https://jsdoc.app/tags-ignore
    doc = docvec(doc, spaceTimesSpaceDocument, lineDocument, spaceTimesAtIgnoreDocument,
      lineDocument)
  # And finally we close the doc comment
  docvec(doc, spaceTimesSlashDocument)


include ./javascript/expression
include ./javascript/decision
include ./javascript/typescript

# -- The module generator --------------------------------------------------

proc newGenerator(config: ModuleConfig): Generator =
  let module = config.module
  let currentModuleNameSegmentsCount = module.name.split('/').len
  var srcPath = module.typeInfo.srcPath
  # `Utf8Path::strip_prefix`: only whole components of the path.
  let root = config.projectRoot.strip(leading = false, chars = {'/'})
  if root.len == 0 and not srcPath.startsWith("/"):
    discard
  elif srcPath == root:
    srcPath = ""
  elif srcPath.startsWith(root & "/"):
    srcPath = srcPath[root.len + 1 .. ^1]
  let quoted = ("\"" & srcPath & "\"").replace("\\", "\\\\")
  Generator(currentModuleNameSegmentsCount: currentModuleNameSegmentsCount,
    lineNumbers: config.lineNumbers, module: module, srcPath: quoted,
    tracker: UsageTracker(), typescript: config.typescript,
    sourceMapBuilder:
      if config.sourceMap: some(moduleSourceMapBuilder(module.name))
      else: none(SourceMapBuilder),
    stdlibPackage: config.stdlibPackage)

proc typeReference(self: Generator): Document =
  if self.typescript == tsNone:
    return emptyDocument
  # Get the name of the module relative the directory (similar to basename)
  let module = self.module.name.lastSegment
  docvec(referenceTypesDocument, module, dotDDotMtsCloseQuoteCloseTagDocument, lineDocument)

proc sourceMapTracker(self: Generator, startIndex: int): Document =
  createCursorPositionObserver(self.sourceMapBuilder, self.lineNumbers, startIndex)

proc importPath(self: Generator, package, module: string): string =
  # TODO: strip shared prefixed between current module and imported
  # module to avoid descending and climbing back out again
  if package == self.module.typeInfo.package or package.len == 0:
    # Same package
    if self.currentModuleNameSegmentsCount == 1:
      "./" & module & ".mjs"
    else:
      "../".repeat(self.currentModuleNameSegmentsCount - 1) & module & ".mjs"
  else:
    # Different package
    "../".repeat(self.currentModuleNameSegmentsCount) & package & "/" & module & ".mjs"

proc registerInScope(self: Generator, name: string) =
  self.moduleScope[name] = 0

proc registerPreludeUsage(self: Generator, imports: var Imports, name: string,
    alias: Option[string]) =
  let path = self.importPath(self.module.typeInfo.package, PRELUDE_MODULE_NAME)
  let member = Member(name: name,
    alias: if alias.isSome: some(alias.get.toDoc) else: none(Document))
  imports.registerModule(path, [], [member])

proc registerImport(self: Generator, imports: var Imports, package, module: string,
    asName: Option[(AssignName, SrcSpan)], unqualified: openArray[UnqualifiedImport]) =
  var discarded = false
  var moduleName = module.lastSegment
  if asName.isSome:
    case asName.get[0].kind
    of anDiscard: discarded = true
    of anVariable: moduleName = asName.get[0].vVariable
  moduleName = "$" & moduleName
  let path = self.importPath(package, module)
  var unqualifiedImports: seq[Member]
  for i in unqualified:
    var alias = none(Document)
    if i.asName.isSome:
      self.registerInScope(i.asName.get)
      alias = some(maybeEscapeIdentifier(i.asName.get).toDoc)
    let name = maybeEscapeIdentifier(i.name)
    unqualifiedImports.add Member(name: name, alias: alias)
  let aliases = if discarded: @[] else: @[moduleName]
  imports.registerModule(path, aliases, unqualifiedImports)

proc registerExternalFunction(self: Generator, imports: var Imports, publicity: Publicity,
    name, module, fun: string) =
  let needsEscaping = not isUsableJsIdentifier(name)
  let member = Member(name: fun,
    alias:
      if name == fun and not needsEscaping: none(Document)
      elif needsEscaping: some(escapeIdentifier(name).toDoc)
      else: some(name.toDoc))
  if publicity.isImportable:
    imports.registerExport(maybeEscapeIdentifierString(name))
  imports.registerModule(module, [], [member])

proc collectImports(self: Generator): Imports =
  var imports = newImports()
  for i in self.module.definitions.imports:
    self.registerImport(imports, i.package, i.module, i.asName, i.unqualifiedValues)
  for function in self.module.definitions.functions:
    if function.name.isSome and function.externalJavascript.isSome:
      let (module, externalFunction, _) = function.externalJavascript.get
      self.registerExternalFunction(imports, function.publicity, function.name.get[1],
        module, externalFunction)
  imports

proc registerModuleDefinitionsInScope(self: Generator) =
  for constant in self.module.definitions.constants:
    self.registerInScope(constant.name)
  for function in self.module.definitions.functions:
    if function.name.isSome:
      self.registerInScope(function.name.get[1])
  for i in self.module.definitions.imports:
    for unqualifiedValue in i.unqualifiedValues:
      self.registerInScope(unqualifiedValue.usedName)

proc variantClassDefinition(self: Generator, constructor: TypedRecordConstructor,
    publicity: Publicity): Document =
  proc parameter(i: int, arg: TypedRecordConstructorArg): Document =
    if arg.label.isSome: maybeEscapeIdentifier(arg.label.get[1]).toDoc
    else: toDoc("$" & $i)
  let doc =
    if constructor.documentation.isSome:
      let (start, documentation) = constructor.documentation.get
      # 3 is the length of the "///" documentation marker.
      # Start is the index of the actual content, so we need to subtract
      # the length of the marker.
      docvec(self.sourceMapTracker(start - 3), jsdocComment(documentation, publicity),
        lineDocument)
    else:
      emptyDocument
  let head = if publicity.isPublic: exportClassSpaceDocument else: classSpaceDocument
  let headDoc = docvec(self.sourceMapTracker(constructor.location.start), head,
    constructor.name, spaceExtendsCustomTypeOpenCurlyDocument)
  if constructor.arguments.len == 0:
    return docvec(doc, headDoc, closeCurlyDocument)
  var parameters, body: seq[Document]
  for i, arg in constructor.arguments:
    parameters.add parameter(i, arg)
  for i, arg in constructor.arguments:
    let variable = parameter(i, arg)
    if arg.label.isNone:
      body.add docvec(thisOpenSquareDocument, i, closeSquareSpaceEqualSpaceDocument, variable,
        semicolonDocument)
    else:
      body.add docvec(thisDotDocument, maybeEscapeProperty(arg.label.get[1]),
        spaceEqualSpaceDocument, variable, semicolonDocument)
  let classBody = docvec(lineDocument, constructorOpenParenDocument,
    join(parameters, commaBreakDocument), closeParenSpaceOpenCurlyDocument,
    docvec(lineDocument, superCallSemicolonDocument, lineDocument,
      join(body, lineDocument)).nest(INDENT),
    lineDocument, closeCurlyDocument).nest(INDENT)
  docvec(doc, headDoc, classBody, lineDocument, "}")

proc variantConstructorConstant(self: Generator, constructor: TypedRecordConstructor,
    typeName: string, publicity: Publicity): Document =
  ## Generate a singleton constant for a variant with no fields. This means
  ## that all values of a particular variant are the same underlying reference,
  ## allowing them to be compared more efficiently.
  let keyword = if publicity.isImportable: exportConstSpaceDocument else: constSpaceDocument
  docvec(self.sourceMapTracker(constructor.location.start), keyword, typeName,
    dollarDocument, constructor.name, dollarConstDocument, spaceEqualDocument,
    docvec(breakableSpaceDocument, newSpaceDocument, constructor.name,
      openCloseParenSemicolonDocument).group.nest(INDENT))

proc variantConstructorDefinition(self: Generator, constructor: TypedRecordConstructor,
    typeName: string): Document =
  # If the constructor has no fields, return the singleton constant
  # instead.
  if constructor.arguments.len == 0:
    return docvec(exportConstSpaceDocument, typeName, dollarDocument, constructor.name,
      spaceEqualOpenCloseParenSpaceArrowDocument,
      docvec(breakableSpaceDocument, typeName, dollarDocument, constructor.name,
        dollarConstSemicolonDocument).group.nest(INDENT))
  var arguments: seq[Document]
  for index, parameter in constructor.arguments:
    if parameter.label.isSome:
      arguments.add maybeEscapeIdentifier(parameter.label.get[1]).toDoc
    else:
      arguments.add toDoc("$" & $index)
  let construction = docvec(breakableSpaceDocument, newSpaceDocument, constructor.name,
    openParenDocument, join(arguments, commaBreakDocument).group,
    closeParenSemicolonDocument).group
  docvec(self.sourceMapTracker(constructor.location.start), exportConstSpaceDocument,
    typeName, dollarDocument, constructor.name, spaceEqualSpaceOpenParenDocument,
    join(arguments, commaBreakDocument), closeParenArrowDocument, construction.nest(INDENT))

proc variantCheckDefinition(self: Generator, constructor: TypedRecordConstructor,
    typeName: string): Document =
  let construction = docvec(breakableSpaceDocument, valueInstanceOfSpaceDocument,
    constructor.name, semicolonDocument).group
  docvec(self.sourceMapTracker(constructor.location.start), exportConstSpaceDocument,
    typeName, dollarIsDocument, constructor.name, spaceEqualSpaceValueSpaceArrow,
    construction.nest(INDENT))

proc variantFieldsDefinition(self: Generator, constructor: TypedRecordConstructor,
    typeName: string): Document =
  var functions: seq[Document]
  for index, argument in constructor.arguments:
    # Always generate the accessor for the value at this index. Although
    # this is not necessary when a label is present, we want to make sure
    # that adding a label to a record isn't a breaking change. For this
    # reason, we need to generate an index getter even when a label is
    # present to ensure consistent behaviour between labelled and unlabelled
    # field access.
    let functionName = typeName & "$" & constructor.name & "$" & $index
    var contents: Document
    # If the argument is labelled, also generate a getter for the labelled
    # argument.
    if argument.label.isSome:
      let label = argument.label.get[1]
      let labelFunctionName = typeName & "$" & constructor.name & "$" & label
      contents = docvec(breakableSpaceDocument, valueDotDocument, maybeEscapeProperty(label),
        semicolonDocument).group
      functions.add docvec(lineDocument, self.sourceMapTracker(constructor.location.start),
        exportConstSpaceDocument, labelFunctionName, spaceEqualSpaceValueSpaceArrow,
        contents.nest(INDENT))
    else:
      contents = docvec(breakableSpaceDocument, valueOpenSquareDocument, index,
        closeSquareSemicolonDocument).group
    functions.add docvec(lineDocument, self.sourceMapTracker(constructor.location.start),
      exportConstSpaceDocument, functionName, spaceEqualSpaceValueSpaceArrow,
      contents.nest(INDENT))
  concat(functions)

proc variantDefinition(self: Generator, constructor: TypedRecordConstructor,
    typeName: string, publicity: Publicity): Document =
  let classDefinition = self.variantClassDefinition(constructor, publicity)
  # Singleton constants are used internally by the compiler, so they aren't
  # part of the public JS API and need to be generated even for private
  # types.
  let constructorSingleton =
    if constructor.arguments.len == 0:
      docvec(lineDocument,
        self.variantConstructorConstant(constructor, typeName, publicity))
    else:
      emptyDocument
  # If the custom type is private or opaque, we don't need to generate API
  # functions for it.
  if publicity.isPrivate:
    return classDefinition.append(constructorSingleton)
  let constructorDefinition = self.variantConstructorDefinition(constructor, typeName)
  let variantCheckDefinition = self.variantCheckDefinition(constructor, typeName)
  let fieldsDefinition = self.variantFieldsDefinition(constructor, typeName)
  docvec(classDefinition, constructorSingleton, lineDocument, constructorDefinition,
    lineDocument, variantCheckDefinition, fieldsDefinition)

proc sharedCustomTypeFields(self: Generator, typeName: string,
    sharedAccessors: Table[string, RecordAccessor]): Document =
  var fields: seq[string]
  for field in sharedAccessors.keys: fields.add field
  var accessors: seq[Document]
  for field in fields.sorted:
    let functionName = typeName & "$" & field
    let contents = docvec(breakableSpaceDocument, valueDotDocument, maybeEscapeProperty(field),
      semicolonDocument).group
    accessors.add docvec(exportConstSpaceDocument, functionName,
      spaceEqualSpaceValueSpaceArrow, contents.nest(INDENT))
  join(accessors, lineDocument)

proc customTypeDefinition(self: Generator, customType: TypedCustomType): Option[seq[Document]] =
  if customType.location.start in self.module.unusedDefinitionPositions:
    return none(seq[Document])
  let name = customType.name
  let constructors = customType.constructors
  # If there's no constructors then there's nothing to do here.
  if constructors.len == 0:
    return some(newSeq[Document]())
  self.tracker.customTypeUsed = true
  let constructorPublicity =
    if customType.opaque or customType.publicity.isPrivate: Publicity(kind: pbPrivate)
    else: Publicity(kind: pbPublic)
  var definitions: seq[Document]
  for constructor in constructors:
    definitions.add self.variantDefinition(constructor, name, constructorPublicity)
  # Generate getters for fields shared between variants
  if name in self.module.typeInfo.accessors:
    let accessorsMap = self.module.typeInfo.accessors[name]
    if accessorsMap.sharedAccessors.len > 0 and
        # Don't bother generating shared getters when there's only one variant,
        # since the specific accessors can always be uses instead.
        constructors.len != 1 and
        # Only generate accessors for the API if the constructors are public
        constructorPublicity.isPublic:
      definitions.add self.sharedCustomTypeFields(name, accessorsMap.sharedAccessors)
  # Add start and end position source map trackers to the first and last
  # definition in place. This is to prevent extra new lines from being added
  # to the output Since each definition is a separate statement in the output.
  let startLocation =
    if customType.documentation.isSome:
      # 3 is the length of the "///" documentation marker.
      # Start is the index of the actual content, so we need to subtract
      # the length of the marker.
      customType.documentation.get[0] - 3
    else:
      customType.location.start
  definitions[0] = self.sourceMapTracker(startLocation).append(definitions[0])
  definitions[^1] = definitions[^1].append(self.sourceMapTracker(customType.endPosition))
  some(definitions)

proc moduleConstant(self: Generator, constant: TypedModuleConstant): Option[Document] =
  # We don't generate any code for unused constants.
  if constant.location.start in self.module.unusedDefinitionPositions:
    return none(Document)
  let head =
    if constant.publicity.isPrivate: constSpaceDocument else: exportConstSpaceDocument
  let generator = newExprGenerator(self.module.name, self.srcPath, self.lineNumbers, "",
    @[], self.tracker, self.moduleScope, self.sourceMapBuilder)
  let document = generator.constantExpression(cxConstant, constant.value[])
  let jsdoc =
    if constant.documentation.isSome:
      let (start, documentation) = constant.documentation.get
      # 3 is the length of the "///" documentation marker.
      # Start is the index of the actual content, so we need to subtract
      # the length of the marker.
      docvec(self.sourceMapTracker(start - 3), jsdocComment(documentation,
        constant.publicity), lineDocument)
    else:
      emptyDocument
  some(docvec(jsdoc, self.sourceMapTracker(constant.location.start), head,
    maybeEscapeIdentifier(constant.name), spaceEqualSpaceDocument, document,
    semicolonDocument, self.sourceMapTracker(constant.value[].location.stop)))

proc moduleFunction(self: Generator, function: TypedFunction): Option[Document] =
  # We don't generate any code for unused functions.
  if function.location.start in self.module.unusedDefinitionPositions:
    return none(Document)
  # If there's an external JavaScript implementation then it will be imported,
  # so we don't need to generate a function definition.
  if function.externalJavascript.isSome:
    return none(Document)
  # If the function does not support JavaScript then we don't need to generate
  # a function definition.
  if not function.implementations.supports(tgJavaScript):
    return none(Document)
  let functionSourceMapping = self.sourceMapTracker(function.location.start)
  let name = function.name.get[1] # A module's function must be named
  var argumentNames: seq[Option[string]]
  for arg in function.arguments: argumentNames.add arg.names.getVariableName
  let functionDoc =
    if function.documentation.isSome:
      let (start, documentation) = function.documentation.get
      # 3 is the length of the "///" documentation marker.
      # Start is the index of the actual content, so we need to subtract
      # the length of the marker.
      docvec(self.sourceMapTracker(start - 3), jsdocComment(documentation,
        function.publicity), lineDocument)
    else:
      emptyDocument
  let generator = newExprGenerator(self.module.name, self.srcPath, self.lineNumbers, name,
    argumentNames, self.tracker, self.moduleScope, self.sourceMapBuilder)
  let head =
    if function.publicity.isPrivate: functionSpaceDocument else: exportFunctionSpaceDocument
  let body = generator.functionBody(function.body, function.arguments)
  some(docvec(functionDoc, functionSourceMapping, head, maybeEscapeIdentifier(name),
    funArguments(function.arguments, generator.tailRecursionUsed), spaceOpenCurlyDocument,
    docvec(lineDocument, body).nest(INDENT).group, lineDocument, closeCurlyDocument,
    self.sourceMapTracker(function.endPosition)))

proc definitions(self: Generator): seq[Document] =
  for customType in self.module.definitions.customTypes:
    let newDefinitions = self.customTypeDefinition(customType)
    if newDefinitions.isSome:
      result.add newDefinitions.get
  for constant in self.module.definitions.constants:
    let definition = self.moduleConstant(constant)
    if definition.isSome:
      result.add definition.get
  for function in self.module.definitions.functions:
    let definition = self.moduleFunction(function)
    if definition.isSome:
      result.add definition.get

proc filepathDefinition(self: Generator): Document =
  if not self.tracker.makeErrorUsed:
    return emptyDocument
  docvec(constFilepathEqualsDocument, self.srcPath, semicolonDocument, twoLinesDocument)

proc echoDefinition(self: Generator, imports: var Imports): Document =
  if not self.tracker.echoUsed:
    return emptyDocument
  if self.stdlibPackage == spPresent:
    let value = some((AssignName(kind: anVariable, vVariable: "stdlib$dict"), SrcSpan()))
    self.registerImport(imports, "gleam_stdlib", "gleam/dict", value, [])
  self.registerPreludeUsage(imports, "BitArray", some("$BitArray"))
  self.registerPreludeUsage(imports, "List", some("$List"))
  self.registerPreludeUsage(imports, "UtfCodepoint", some("$UtfCodepoint"))
  docvec(lineDocument, ECHO_TEMPLATE, lineDocument)

proc compile(self: Generator): Document =
  # Determine what JavaScript imports we need to generate
  var imports = self.collectImports()
  # Determine what names are defined in the module scope so we know to
  # rename any variables that are defined within functions using the same
  # names.
  self.registerModuleDefinitionsInScope()
  # Generate JavaScript code for each statement.
  let statementDocs = self.definitions()
  # Two lines between each statement
  let noStatements = statementDocs.len == 0
  let statements = join(statementDocs, twoLinesDocument)
  # Import any prelude functions that have been used
  let t = self.tracker
  template prelude(used: bool, name: string, alias = none(string)) =
    if used: self.registerPreludeUsage(imports, name, alias)
  prelude(t.okUsed, "Ok")
  prelude(t.errorUsed, "Error")
  prelude(t.toListUsed, "toList")
  prelude(t.listEmptyClassUsed or t.echoUsed, "Empty", some("$Empty"))
  prelude(t.listEmptyConstUsed, "List$Empty$const", some("$List$Empty$const"))
  prelude(t.listNonEmptyClassUsed or t.echoUsed, "NonEmpty", some("$NonEmpty"))
  prelude(t.prependUsed, "prepend", some("listPrepend"))
  prelude(t.customTypeUsed or t.echoUsed, "CustomType", some("$CustomType"))
  prelude(t.makeErrorUsed, "makeError")
  prelude(t.intRemainderUsed, "remainderInt")
  prelude(t.floatDivisionUsed, "divideFloat")
  prelude(t.intDivisionUsed, "divideInt")
  prelude(t.objectEqualityUsed, "isEqual")
  prelude(t.bitArrayLiteralUsed, "toBitArray")
  prelude(t.bitArraySliceUsed or t.echoUsed, "bitArraySlice")
  prelude(t.bitArraySliceToFloatUsed, "bitArraySliceToFloat")
  prelude(t.bitArraySliceToIntUsed or t.echoUsed, "bitArraySliceToInt")
  prelude(t.sizedIntegerSegmentUsed, "sizedInt")
  prelude(t.stringBitArraySegmentUsed, "stringBits")
  prelude(t.stringUtf16BitArraySegmentUsed, "stringToUtf16")
  prelude(t.stringUtf32BitArraySegmentUsed, "stringToUtf32")
  prelude(t.codepointBitArraySegmentUsed, "codepointBits")
  prelude(t.codepointUtf16BitArraySegmentUsed, "codepointToUtf16")
  prelude(t.codepointUtf32BitArraySegmentUsed, "codepointToUtf32")
  prelude(t.floatBitArraySegmentUsed, "sizedFloat")
  # Sorted so that the imports we generate are the same on every
  # compilation.
  var variantConstants: seq[(TypeVariant, Option[string])]
  for variant, alias in t.variantConstantsUsed: variantConstants.add (variant, alias)
  variantConstants.sort(proc (a, b: (TypeVariant, Option[string])): int =
    result = cmp(a[0], b[0])
    if result == 0: result = cmp(a[1].get(""), b[1].get("")) + cmp(a[1].isSome, b[1].isSome))
  for (variant, alias) in variantConstants:
    let path = self.importPath(variant.package, variant.module)
    let member = Member(name: variant.typeName & "$" & variant.name & "$const",
      alias: if alias.isSome: some(alias.get.toDoc) else: none(Document))
    imports.registerModule(path, [], [member])
  # If we have some Gleam code that looks something like this:
  # ```gleam
  # import option.{None}
  #
  # pub fn main() {
  #   None
  # }
  # ```
  #
  # Here, the generated JavaScript code for `main` will look something
  # like this:
  #
  # ```javascript
  # export function main() {
  #   return Option$None$const;
  # }
  # ```
  #
  # The `None` variant is technically being imported, but we don't
  # actually use the generated `None` class in the JavaScript code, so
  # we don't want to import it.
  #
  # However, if we are pattern matching on the `None` variant, there
  # will be some code that looks like `if (value instanceof None)`, in
  # which case we still need to import `None`. Therefore we remove all
  # variants which are used as singleton constants, and that are not used
  # in pattern matching.
  var unused: seq[(string, string)]
  for variant in t.variantConstantsUsed.keys:
    if variant notin t.variantsUsedInInstanceof:
      unused.add (self.importPath(variant.package, variant.module), variant.name)
  imports.filterUnusedVariants(unused)
  let echoDefinition = self.echoDefinition(imports)
  let sourcemapReference = sourcemapReference(self.sourceMapBuilder, self.module.name)
  let typeReference = self.typeReference()
  let filepathDefinition = self.filepathDefinition()
  # Put it all together
  if imports.isEmpty and noStatements:
    docvec(sourcemapReference, typeReference, filepathDefinition,
      exportSpaceOpenCloseCurlyDocument, lineDocument, echoDefinition)
  elif imports.isEmpty:
    docvec(sourcemapReference, typeReference, filepathDefinition,
      statements.append(lineDocument), echoDefinition)
  elif noStatements:
    docvec(sourcemapReference, typeReference, imports.intoDoc(jtJavaScript),
      filepathDefinition, echoDefinition)
  else:
    docvec(sourcemapReference, typeReference, imports.intoDoc(jtJavaScript), lineDocument,
      filepathDefinition, statements, lineDocument, echoDefinition)

proc module*(config: ModuleConfig): (string, Option[SourceMap]) =
  ## The JavaScript of a module, and its source map when one was asked for.
  let generator = newGenerator(config)
  let document = generator.compile().toPrettyString(80)
  let sourceMap =
    if generator.sourceMapBuilder.isSome: some(generator.sourceMapBuilder.get.intoSourcemap)
    else: none(SourceMap)
  (document, sourceMap)
