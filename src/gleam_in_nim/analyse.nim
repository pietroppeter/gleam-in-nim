## port-of: compiler-core/src/analyse.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/analyse.rs.

## The module analyser: it takes the untyped syntax tree of a module and gives
## back the typed tree and the module's interface, with the errors and
## warnings found on the way.
##
## The work is in passes over the definitions: imports first, then the types
## (custom types, then type aliases in dependency order), then a first look at
## every function's annotations, then the values of the custom types, and last
## the bodies of functions and constants, in the order of the call graph.
##
## Differences from upstream:
##
## - `Inferred` and `TargetSupport` live in the leaf module `analyse/inferred`
##   (decision 0014), exported again here.
## - `PackageConfig` is not ported yet (config.rs): the analyser takes an
##   `AnalysedPackage`, the three things it reads from it (name, Gleam version
##   range, internal module globs).
## - The warning emitter is a callback; `nil` drops the warnings (they are in
##   the interface's `warnings` all the same).
## - `direct_dependencies` is a set: upstream only asks it `contains_key`.

import std/[algorithm, options, sets, strutils, tables]
import ./analyse/[inferred, imports, name]
import ./[ast, build, call_graph, dep_tree, reference, rust_enum, src_span, uid, version_ranges]
import ./hexpm/version
import ./parse/lexer
import ./typ
import ./typ/[environment, error, expression, fields, hydrator, module_interface]

export inferred

const
  STDLIB_PACKAGE_NAME = "gleam_stdlib"
  GLEAM_CORE_PACKAGE_NAME = ""

type
  AnalysedPackage* = object
    ## What the analyser reads of upstream's `PackageConfig`.
    name*: string
    gleamVersion*: Option[Ranges[Version]]
    internalModules*: Option[seq[string]]

  WarningSink* = proc (warning: Warning)
    ## Upstream's `TypeWarningEmitter`, as far as the analyser uses it.

  ModuleAnalyzerConstructor* = object
    ## This struct is used to take the data required for analysis. It is used to
    ## construct the private ModuleAnalyzer which has this data plus any
    ## internal state.
    target*: Target
    ids*: UniqueIdGenerator
    origin*: Origin
    importableModules*: ImportableModules
    warnings*: WarningSink
    directDependencies*: HashSet[string]
    devDependencies*: HashSet[string]
    targetSupport*: TargetSupport
    packageConfig*: AnalysedPackage

  ModuleAnalyzer = object
    target: Target
    ids: UniqueIdGenerator
    origin: Origin
    importableModules: ImportableModules
    warnings: WarningSink
    directDependencies: HashSet[string]
    devDependencies: HashSet[string]
    targetSupport: TargetSupport
    packageConfig: AnalysedPackage
    lineNumbers: LineNumbers
    srcPath: string
    problems: ref Problems
    valueNames: Table[string, SrcSpan]
    hydrators: Table[string, Hydrator]
    moduleName: string
    minimumRequiredVersion: Version
      ## The minimum Gleam version required to compile the analysed module.

  Accessors = object
    sharedAccessors: Table[string, RecordAccessor]
    variantSpecificAccessors: seq[Table[string, RecordAccessor]]
    positionalAccessors: seq[seq[Type]]

# -- The package configuration, as far as the analyser needs it ---------------

proc globMatch(pattern, text: string): bool =
  ## The globs of `internal_modules`, as the `globset` crate matches them by
  ## default: `*` and `**` match any run of characters (`/` included), `?`
  ## one character, `[...]` a class; the rest is literal.
  proc go(p, t: int): bool =
    if p == pattern.len:
      return t == text.len
    case pattern[p]
    of '*':
      var q = p
      while q < pattern.len and pattern[q] == '*':
        inc q
      for k in t .. text.len:
        if go(q, k):
          return true
      false
    of '?':
      t < text.len and go(p + 1, t + 1)
    of '[':
      let close = pattern.find(']', p + 2)
      if close < 0 or t >= text.len:
        return t < text.len and pattern[p] == text[t] and go(p + 1, t + 1)
      var negate = false
      var i = p + 1
      if pattern[i] in {'!', '^'}:
        negate = true
        inc i
      var found = false
      while i < close:
        if i + 2 < close and pattern[i + 1] == '-':
          if text[t] >= pattern[i] and text[t] <= pattern[i + 2]:
            found = true
          i += 3
        else:
          if text[t] == pattern[i]:
            found = true
          inc i
      found != negate and go(close + 1, t + 1)
    else:
      t < text.len and pattern[p] == text[t] and go(p + 1, t + 1)
  go(0, 0)

func isInternalModule*(self: AnalysedPackage, module: string): bool =
  ## Upstream `PackageConfig::is_internal_module`.
  let globs =
    if self.internalModules.isSome: self.internalModules.get
    # If no patterns were specified in the config then we use a default value
    else: @[self.name & "/internal", self.name & "/internal/*"]
  for glob in globs:
    if globMatch(glob, module):
      return true
  false

# -- Upstream `TypeVariantConstructors::new` (type_.rs) -------------------------

proc newTypeVariantConstructors(
    variants: seq[TypeValueConstructor],
    typeParameters: seq[string],
    opaque: Opaque,
    hydrator: Hydrator,
): TypeVariantConstructors =
  ## Here rather than in typ.nim: it reads the hydrator, which comes later.
  let namedTypes = hydrator.namedTypeVariables
  var ids: seq[uint64]
  for p in typeParameters:
    doAssert p in namedTypes, "Type parameter not found in hydrator"
    let t = namedTypes[p].typ
    const error = "Hydrator must not store non generic types here"
    doAssert t.kind == tpVar and t.vVar.typ.kind == tvGeneric, error
    ids.add t.vVar.typ.vGeneric.id
  TypeVariantConstructors(typeParametersIds: ids, variants: variants, opaque: opaque)

# -- Helpers --------------------------------------------------------------------

func documentationText(doc: Option[(int, string)]): Option[string] =
  ## `doc.as_ref().map(|(_, doc)| doc.clone())`
  if doc.isSome: some(doc.get[1]) else: none(string)

func withoutLocation(external: Option[(string, string, SrcSpan)]): Option[(string, string)] =
  ## `.as_ref().map(|(m, f, _)| (m.clone(), f.clone()))`
  if external.isSome: some((external.get[0], external.get[1])) else: none((string, string))

proc allErrors[T](self: var ModuleAnalyzer, error: Error): Outcome[T, seq[Error]] =
  var errors = self.problems[].takeErrors()
  errors.add error
  Outcome[T, seq[Error]](kind: ocTotalFailure, vTotalFailure: errors)

proc recordIfError(self: var ModuleAnalyzer, error: Option[Error]) =
  if error.isSome:
    self.problems[].error(error.get)

proc checkNameCase(self: var ModuleAnalyzer, location: SrcSpan, name: string, kind: Named) =
  try:
    checkNameCase(location, name, kind)
  except TypeFailure as failure:
    self.problems[].error(failure.error)

proc trackFeatureUsage(self: var ModuleAnalyzer, featureKind: FeatureKind, location: SrcSpan) =
  let minimumRequiredVersion = featureKind.requiredVersion

  # Then if the required version is not in the specified version for the
  # range we emit a warning highlighting the usage of the feature.
  if self.packageConfig.gleamVersion.isSome:
    let lowestAllowedVersion = self.packageConfig.gleamVersion.get.lowestVersion
    # There is a version in the specified range that is lower than
    # the one required by this feature! This means that the
    # specified range is wrong and would allow someone to run a
    # compiler that is too old to know of this feature.
    if lowestAllowedVersion.isSome and minimumRequiredVersion > lowestAllowedVersion.get:
      self.problems[].warning variant(Warning, wa, FeatureRequiresHigherGleamVersion,
        location = location,
        featureKind = featureKind,
        minimumRequiredVersion = minimumRequiredVersion,
        wrongfullyAllowedVersion = lowestAllowedVersion.get)

  if minimumRequiredVersion > self.minimumRequiredVersion:
    self.minimumRequiredVersion = minimumRequiredVersion

proc trackInternalAnnotation(self: var ModuleAnalyzer, publicity: Publicity) =
  ## The `match publicity { .. }` that three definitions repeat.
  if publicity.kind == pbInternal and publicity.vInternal.attributeLocation.isSome:
    self.trackFeatureUsage(fkInternalAnnotation, publicity.vInternal.attributeLocation.get)

proc checkShadowImport(
    self: var ModuleAnalyzer, name: string, location: SrcSpan, environment: Environment
) =
  if name in environment.unqualifiedImportedNames:
    self.problems[].warning variant(Warning, wa, TopLevelDefinitionShadowsImport,
      location = location, name = name)

proc checkForTypeLeaks(self: var ModuleAnalyzer, value: ValueConstructor) =
  # A private value doesn't export anything so it can't leak anything.
  if value.publicity.isPrivate:
    return

  # If a private or internal value references a private type
  let leaked = value.typ.findPrivateType
  if leaked.isSome:
    self.problems[].error variant(Error, er, PrivateTypeLeak,
      location = value.variant.definitionLocation, leaked = leaked.get)

proc validateModuleName*(name: string) =
  ## Raises `TypeFailure`.
  if isPreludeModule(name):
    fail variant(Error, er, ReservedModuleName, name = name)
  for segment in name.split('/'):
    if stringToKeyword(segment).isSome:
      fail variant(Error, er, KeywordInModuleName, name = name, keyword = segment)

func targetFunctionImplementation(
    target: Target,
    externalErlang, externalJavascript: Option[(string, string, SrcSpan)],
): Option[(string, string, SrcSpan)] =
  case target
  of tgErlang: externalErlang
  of tgJavaScript: externalJavascript

proc assertUniqueName(names: var Table[string, SrcSpan], name: string, location: SrcSpan) =
  ## Raises `TypeFailure`.
  let previous = names.getOrDefault(name)
  let had = name in names
  names[name] = location
  if had:
    fail variant(Error, er, DuplicateName,
      locationA = location, locationB = previous, name = name)

# -- Accessors ------------------------------------------------------------------

proc getCompatibleRecordFields(constructors: seq[TypeValueConstructor]): seq[RecordAccessor] =
  ## Returns the fields that have the same label and type across all variants of
  ## the given type.
  if constructors.len == 0:
    return
  let first = constructors[0]

  for index, firstParameter in first.parameters:
    block nextArgument:
      # Fields without labels do not have accessors
      if firstParameter.label.isNone:
        break nextArgument
      let firstLabel = firstParameter.label.get

      var documentation =
        if constructors.len == 1:
          # If there is only one constructor, we simply show the documentation
          # for the field.
          firstParameter.documentation
        elif firstParameter.documentation.isSome:
          # If there are multiple constructors, we show the documentation of
          # this field for each of the variants.
          some("## " & first.name & "\n\n" & firstParameter.documentation.get)
        else:
          none(string)

      # Check each variant to see if they have an field in the same position
      # with the same label and the same type
      for constructor in constructors[1 .. ^1]:
        # The field must exist in all variants
        if index >= constructor.parameters.len:
          break nextArgument
        let parameter = constructor.parameters[index]

        # The labels must be the same
        if parameter.label.isNone or parameter.label.get != firstLabel:
          break nextArgument

        # The types must be the same
        if not parameter.typ.sameAs(firstParameter.typ):
          break nextArgument

        if parameter.documentation.isSome:
          let fieldDocumentation =
            "## " & constructor.name & "\n\n" & parameter.documentation.get
          if documentation.isNone:
            documentation = some(fieldDocumentation)
          else:
            documentation = some(documentation.get & "\n" & fieldDocumentation)

      # The previous loop did not find any incompatible fields in the other
      # variants so this field is compatible across variants and we should
      # generate an accessor for it.
      result.add RecordAccessor(
        index: uint64(index),
        label: firstLabel,
        typ: firstParameter.typ,
        documentation: documentation,
      )

proc customTypeAccessors(constructors: seq[TypeValueConstructor]): Accessors =
  for accessor in getCompatibleRecordFields(constructors):
    result.sharedAccessors[accessor.label] = accessor

  for constructor in constructors:
    var fields = initTable[string, RecordAccessor]()
    var positionalFields: seq[Type]
    for index, parameter in constructor.parameters:
      if parameter.label.isSome:
        let label = parameter.label.get
        fields[label] = RecordAccessor(
          index: uint64(index),
          label: label,
          typ: parameter.typ,
          documentation: parameter.documentation,
        )
      else:
        positionalFields.add parameter.typ
    result.variantSpecificAccessors.add fields
    result.positionalAccessors.add positionalFields

# -- Type aliases -----------------------------------------------------------------

proc getTypeDependencies(typ: TypeAst): seq[string] =
  ## Given a type, return a list of all the types it depends on
  case typ.kind
  of tyVar, tyHole:
    discard
  of tyConstructor:
    let name = typ.vConstructor.name
    case name.kind
    of tnUnqualified:
      result.add name.vUnqualified.name
    of tnQualified:
      if name.vQualified.name.isSome:
        result.add name.vQualified.module & "." & name.vQualified.name.get[0]
      else:
        result.add name.vQualified.module & "."
    for argument in typ.vConstructor.arguments:
      result.add getTypeDependencies(argument)
  of tyFn:
    for argument in typ.vFn.arguments:
      result.add getTypeDependencies(argument)
    result.add getTypeDependencies(typ.vFn.returns[])
  of tyTuple:
    for element in typ.vTuple.elements:
      result.add getTypeDependencies(element)

proc sortedTypeAliases(aliases: seq[UntypedTypeAlias]): seq[UntypedTypeAlias] =
  ## Raises `TypeFailure`.
  var deps: seq[(string, seq[string])]
  for alias in aliases:
    deps.add (alias.alias, getTypeDependencies(alias.typeAst))

  var sortedDeps: seq[string]
  try:
    sortedDeps = toposortDeps(deps)
  except DepTreeFailure as failure:
    let cycle = failure.error.vCycle
    doAssert cycle.len > 0, "Cycle should not be empty"
    let last = cycle[^1]
    var location: Option[SrcSpan]
    for alias in aliases:
      if alias.alias == last:
        location = some(alias.location)
        break
    doAssert location.isSome, "Could not find alias for cycle"
    fail variant(Error, er, RecursiveTypeAlias, cycle = cycle, location = location.get)

  # `sorted_by_key` is a stable sort; a name missing from the sorted list
  # (`None`) comes first, as in Rust.
  var keyed: seq[(int, int, UntypedTypeAlias)]
  for i, alias in aliases:
    keyed.add (sortedDeps.find(alias.alias), i, alias)
  keyed.sort(proc (a, b: (int, int, UntypedTypeAlias)): int =
    result = cmp(a[0], b[0])
    if result == 0: result = cmp(a[1], b[1]))
  for item in keyed:
    result.add item[2]

proc analyseTypeAlias(t: UntypedTypeAlias, environment: Environment): TypedTypeAlias =
  # There could be no type alias registered if it was invalid in some way.
  # analysis aims to be fault tolerant to get the best possible feedback for
  # the programmer in the language server, so the analyser gets here even
  # though there was previously errors.
  var typ: Type
  try:
    typ = environment.getTypeConstructor(none((string, SrcSpan)), t.alias).typ
  except UnknownTypeConstructorFailure:
    typ = environment.newGenericVar()

  TypedTypeAlias(
    documentation: t.documentation,
    location: t.location,
    publicity: t.publicity,
    alias: t.alias,
    nameLocation: t.nameLocation,
    parameters: t.parameters,
    typeAst: t.typeAst,
    typ: typ,
    deprecation: t.deprecation,
  )

# -- Registering types and values -------------------------------------------------

proc makeTypeVars(
    self: var ModuleAnalyzer,
    arguments: seq[SpannedString],
    hydrator: Hydrator,
    environment: Environment,
): seq[Type] =
  for (location, name) in arguments:
    self.checkNameCase(location, name, nmTypeVariable)
    let (ok, t) = hydrator.addTypeVariable(name, environment)
    if not ok:
      self.problems[].error variant(Error, er, DuplicateTypeParameter,
        location = location, name = name)
    result.add t

proc registerTypesFromCustomType(
    self: var ModuleAnalyzer, t: UntypedCustomType, environment: Environment
) =
  ## Raises `TypeFailure`.
  # We exit early here as we don't yet have a good way to handle the two
  # duplicate definitions in the later pass of the analyser which
  # register the constructor values for the types. The latter would end up
  # overwriting the former, but here in type registering we keep the
  # former. I think we want to really keep the former both times.
  # The fact we can't straightforwardly do this indicated to me that we
  # could improve our approach here somewhat.
  environment.assertUniqueTypeName(t.name, t.location)

  self.checkNameCase(t.nameLocation, t.name, nmType)

  let hydrator = newHydrator()
  let parameters = self.makeTypeVars(t.parameters, hydrator, environment)

  hydrator.clearRidgidTypeNames()

  # We check is the type comes from an internal module and restrict its
  # publicity.
  let publicity =
    # It's important we only restrict the publicity of public types.
    if t.publicity.kind == pbPublic and self.packageConfig.isInternalModule(self.moduleName):
      Publicity(kind: pbInternal)
    # If a type is private we don't want to make it internal just because
    # it comes from an internal module, so in that case the publicity is
    # left unchanged.
    else:
      t.publicity

  let typ = Type(kind: tpNamed, vNamed: TypeNamed(
    publicity: publicity,
    package: environment.currentPackage,
    module: self.moduleName,
    name: t.name,
    arguments: parameters,
    inferredVariant: none(int),
  ))
  self.hydrators[t.name] = hydrator
  try:
    environment.insertTypeConstructor(t.name, TypeConstructor(
      origin: t.location,
      module: self.moduleName,
      deprecation: t.deprecation,
      parameters: parameters,
      publicity: publicity,
      typ: typ,
      documentation: t.documentation.documentationText,
    ))
  except TypeFailure:
    raiseAssert "name uniqueness checked above"

  environment.names.namedTypeInScope(environment.currentModule, t.name, t.name)

  environment.references.registerType(
    t.name, EntityKind(kind: ekType), t.location, publicity)

  environment.references.registerTypeReference(
    environment.currentModule,
    t.name,
    t.name,
    t.nameLocation,
    ReferenceKind(kind: rkDefinition),
  )

  if t.opaque and t.constructors.len == 0:
    self.problems[].warning variant(Warning, wa, OpaqueExternalType, location = t.location)

  if t.opaque and publicity.isPrivate:
    self.problems[].error variant(Error, er, PrivateOpaqueType,
      location = SrcSpan(start: t.location.start, stop: t.location.start + 6))

proc registerTypeAlias(self: var ModuleAnalyzer, t: UntypedTypeAlias, environment: Environment) =
  let name = t.alias
  # A type alias must not have the same name as any other type in the module.
  try:
    environment.assertUniqueTypeName(name, t.location)
  except TypeFailure as failure:
    self.problems[].error(failure.error)
    # A type already exists with the name so we cannot continue and
    # register this new type with the same name.
    return

  self.checkNameCase(t.nameLocation, name, nmTypeAlias)

  environment.references.registerType(name, EntityKind(kind: ekType), t.location, t.publicity)

  # Use the hydrator to convert the AST into a type, erroring if the AST was invalid
  # in some fashion.
  let hydrator = newHydrator()
  let parameters = self.makeTypeVars(t.parameters, hydrator, environment)
  let arity = parameters.len

  proc tryblock(self: var ModuleAnalyzer): Option[Error] =
    hydrator.disallowNewTypeVariables()
    var hydratorError: Option[Error]
    var typ: Type
    try:
      typ = hydrator.typeFromAst(t.typeAst, environment, self.problems[])
    except TypeFailure as failure:
      hydratorError = some(failure.error)
      typ = environment.newUnboundVar()

    environment.names.typeInScope(name, typ, parameters)

    # Insert the alias so that it can be used by other code.
    try:
      environment.insertTypeConstructor(name, TypeConstructor(
        origin: t.location,
        module: self.moduleName,
        parameters: parameters,
        typ: typ,
        deprecation: t.deprecation,
        publicity: t.publicity,
        documentation: t.documentation.documentationText,
      ))
    except TypeFailure as failure:
      return some(failure.error)

    let alias = TypeAliasConstructor(
      origin: t.location,
      module: self.moduleName,
      typ: typ,
      publicity: t.publicity,
      deprecation: t.deprecation,
      documentation: t.documentation.documentationText,
      arity: arity,
      parameters: parameters,
    )

    environment.names.maybeRegisterReexportAlias(environment.currentPackage, name, alias)

    try:
      environment.insertTypeAlias(name, alias)
    except TypeFailure as failure:
      return some(failure.error)

    for unused in hydrator.unusedTypeVariables:
      return some(variant(Error, er, UnusedTypeAliasParameter,
        location = t.location, name = unused))

    hydratorError

  let error = self.tryblock()
  self.recordIfError(error)

proc registerValuesFromCustomType(
    self: var ModuleAnalyzer,
    t: UntypedCustomType,
    environment: Environment,
    typeParameters: seq[string],
) =
  ## Raises `TypeFailure`.
  doAssert t.name in self.hydrators,
    "Could not find hydrator for register_values custom type"
  var hydrator: Hydrator
  discard self.hydrators.pop(t.name, hydrator)
  hydrator.disallowNewTypeVariables()
  doAssert t.name in environment.moduleTypes, "Type for custom type not found in register_values"
  let typ = environment.moduleTypes[t.name].typ

  var constructorsData: seq[TypeValueConstructor]

  var index = 0
  for constructor in t.constructors:
    try:
      assertUniqueName(self.valueNames, constructor.name, constructor.location)
    except TypeFailure as failure:
      self.problems[].error(failure.error)
      continue

    # If the constructor belongs to an opaque type then it's going to be
    # considered as private.
    let valueConstructorPublicity =
      if t.opaque: Publicity(kind: pbPrivate) else: t.publicity

    environment.references.registerValue(
      constructor.name,
      EntityKind(kind: ekConstructor),
      constructor.location,
      valueConstructorPublicity,
    )

    environment.references.registerTypeReferenceInCallGraph(t.name)

    var fieldMapBuilder = newFieldMapBuilder(constructor.arguments.len)
    var argumentsTypes: seq[Type]
    var fields: seq[TypeValueConstructorField]

    for argument in constructor.arguments:
      # Build a type from the annotation AST
      var t: Type
      try:
        t = hydrator.typeFromAst(argument.ast, environment, self.problems[])
      except TypeFailure as failure:
        self.problems[].error(failure.error)
        t = environment.newUnboundVar()

      fields.add TypeValueConstructorField(
        typ: t,
        label: (if argument.label.isSome: some(argument.label.get[1]) else: none(string)),
        documentation: argument.doc.documentationText,
      )

      # Register the type for this parameter
      argumentsTypes.add t

      let (labelLocation, label) =
        if argument.label.isSome: (argument.label.get[0], some(argument.label.get[1]))
        else: (argument.location, none(string))

      if label.isSome:
        environment.references.registerLabelDefinition(
          LabelOwner(kind: loRecord, vRecord: LabelOwnerRecord(
            module: environment.currentModule, name: typ.vNamed.name)),
          label.get,
          labelLocation,
          some(constructor.name),
        )

      # Register the label for this parameter
      try:
        fieldMapBuilder.add(label, labelLocation)
      except TypeFailure as failure:
        self.problems[].error(failure.error)

    let fieldMap = fieldMapBuilder.finish()
    # Insert constructor function into module scope
    var variantType = typ
    variantType.setCustomTypeVariant(index)
    let constructorType =
      if constructor.arguments.len == 0: variantType
      else: fnType(argumentsTypes, variantType)
    let constructorInfo = variant(ValueConstructorVariant, vc, Record,
      documentation = constructor.documentation.documentationText,
      variantsCount = t.constructors.len,
      name = constructor.name,
      arity = constructor.arguments.len,
      fieldMap = fieldMap,
      location = constructor.location,
      module = self.moduleName,
      variantIndex = index)
    inc index

    # If the whole custom type is deprecated all of its varints are too.
    # Otherwise just the varint(s) attributed as deprecated are.
    let deprecateConstructor =
      if t.deprecation.isDeprecated: t.deprecation else: constructor.deprecation

    environment.insertModuleValue(constructor.name, ValueConstructor(
      publicity: valueConstructorPublicity,
      deprecation: deprecateConstructor,
      typ: constructorType,
      variant: constructorInfo,
    ))

    environment.references.registerValueReference(
      environment.currentModule,
      constructor.name,
      constructor.name,
      constructor.nameLocation,
      ReferenceKind(kind: rkDefinition),
    )

    constructorsData.add TypeValueConstructor(
      name: constructor.name,
      parameters: fields,
      documentation: constructor.documentation.documentationText,
      deprecation: constructor.deprecation,
    )
    environment.insertVariable(
      constructor.name,
      constructorInfo,
      constructorType,
      valueConstructorPublicity,
      deprecateConstructor,
    )

    environment.names.namedConstructorInScope(
      environment.currentModule, constructor.name, constructor.name)

  let accessors = customTypeAccessors(constructorsData)

  let map = AccessorsMap(
    publicity: (if t.opaque: Publicity(kind: pbPrivate) else: t.publicity),
    sharedAccessors: accessors.sharedAccessors,
    # TODO: improve the ownership here so that we can use the
    # `return_type_constructor` below rather than looking it up twice.
    typ: typ,
    variantSpecificAccessors: accessors.variantSpecificAccessors,
    variantPositionalAccessors: accessors.positionalAccessors,
  )
  environment.insertAccessors(t.name, map)

  let opaque = if t.opaque: opOpaque else: opNotOpaque
  # Now record the constructors for the type.
  environment.insertTypeToConstructors(
    t.name,
    newTypeVariantConstructors(constructorsData, typeParameters, opaque, hydrator),
  )

proc registerValueFromFunction(
    self: var ModuleAnalyzer, f: UntypedFunction, environment: Environment
) =
  doAssert f.name.isSome, "A module's function must be named"
  let (nameLocation, name) = f.name.get

  self.checkNameCase(nameLocation, name, nmFunction)
  # If the function's name matches an unqualified import, emit a warning:
  self.checkShadowImport(name, f.location, environment)

  environment.references.registerValue(
    name, EntityKind(kind: ekFunction), f.location, f.publicity)

  var builder = newFieldMapBuilder(f.arguments.len)
  for argument in f.arguments:
    checkArgumentNames(argument.names, self.problems[])

    let label = argument.names.getLabel

    try:
      builder.add(
        (if label.isSome: some(label.get[0]) else: none(string)), argument.location)
    except TypeFailure as failure:
      self.problems[].error(failure.error)

    # If this argument is labelled then register the label's definition so
    # the language server can find it when looking up references to
    # the label, or jumping to its definition
    if label.isSome:
      environment.references.registerLabelDefinition(
        LabelOwner(kind: loFunction, vFunction: LabelOwnerFunction(
          module: environment.currentModule, name: name)),
        label.get[0],
        label.get[1],
        none(string),
      )
  let fieldMap = builder.finish()
  let hydrator = newHydrator()

  # When external implementations are present then the type annotations
  # must be given in full, so we disallow holes in the annotations.
  hydrator.permitHoles(f.externalErlang.isNone and f.externalJavascript.isNone)

  var argumentsTypes: seq[Type]
  for argument in f.arguments:
    try:
      argumentsTypes.add hydrator.typeFromOptionAst(
        argument.annotation, environment, self.problems[])
    except TypeFailure as failure:
      self.problems[].error(failure.error)
      argumentsTypes.add environment.newUnboundVar()

  var returnType: Type
  try:
    returnType = hydrator.typeFromOptionAst(f.returnAnnotation, environment, self.problems[])
  except TypeFailure as failure:
    self.problems[].error(failure.error)
    returnType = environment.newUnboundVar()

  let typ = fnType(argumentsTypes, returnType)
  self.hydrators[name] = hydrator

  let variant = variant(ValueConstructorVariant, vc, ModuleFn,
    documentation = f.documentation.documentationText,
    name = name,
    fieldMap = fieldMap,
    externalErlang = f.externalErlang.withoutLocation,
    externalJavascript = f.externalJavascript.withoutLocation,
    module = environment.currentModule,
    arity = f.arguments.len,
    location = f.location,
    implementations = f.implementations,
    purity = f.purity)
  environment.insertVariable(name, variant, typ, f.publicity, f.deprecation)

# -- Imports and custom types -------------------------------------------------------

proc analyseImport(
    self: var ModuleAnalyzer, i: UntypedImport, environment: Environment
): Option[TypedImport] =
  # Find imported module
  if i.module notin environment.importableModules:
    # Here the module being imported doesn't exist. We don't emit an
    # error here as the `Importer` that was run earlier will have
    # already emitted an error for this.
    return none(TypedImport)
  template moduleInfo: untyped = environment.importableModules[i.module]  # no copy

  # Modules should belong to a package that is a direct dependency of the
  # current package to be imported.
  # Upgrade this to an error in future.
  if moduleInfo.package != GLEAM_CORE_PACKAGE_NAME and
      moduleInfo.package != self.packageConfig.name and
      moduleInfo.package notin self.directDependencies:
    if self.warnings != nil:
      self.warnings(variant(Warning, wa, TransitiveDependencyImported,
        location = i.location, module = moduleInfo.name, package = moduleInfo.package))

  some(TypedImport(
    documentation: i.documentation,
    location: i.location,
    moduleLocation: i.moduleLocation,
    module: i.module,
    asName: i.asName,
    unqualifiedValues: i.unqualifiedValues,
    unqualifiedTypes: i.unqualifiedTypes,
    package: moduleInfo.package,
  ))

proc doAnalyseCustomType(
    self: var ModuleAnalyzer, t: UntypedCustomType, environment: Environment
): TypedCustomType =
  ## Raises `TypeFailure`.
  var parameterNames: seq[string]
  for (_, name) in t.parameters:
    parameterNames.add name
  self.registerValuesFromCustomType(t, environment, parameterNames)

  self.trackInternalAnnotation(t.publicity)

  var constructors: seq[TypedRecordConstructor]
  for constructor in t.constructors:
    self.checkNameCase(constructor.nameLocation, constructor.name, nmCustomTypeVariant)
    if constructor.deprecation.isDeprecated:
      self.trackFeatureUsage(fkVariantWithDeprecatedAnnotation, constructor.location)

    let preregisteredFn = environment.getVariableRef(constructor.name)
    doAssert preregisteredFn != nil, "Could not find preregistered type for function"
    let preregisteredType = preregisteredFn.typ

    var arguments: seq[TypedRecordConstructorArg]
    let fnTypes = preregisteredType.fnTypes
    if fnTypes.isSome:
      let argumentsTypes = fnTypes.get[0]
      for k in 0 ..< min(constructor.arguments.len, argumentsTypes.len):
        let argument = constructor.arguments[k]
        if argument.label.isSome:
          self.checkNameCase(argument.label.get[0], argument.label.get[1], nmLabel)

        arguments.add TypedRecordConstructorArg(
          label: argument.label,
          ast: argument.ast,
          location: argument.location,
          typ: argumentsTypes[k],
          doc: argument.doc,
        )

    constructors.add TypedRecordConstructor(
      location: constructor.location,
      nameLocation: constructor.nameLocation,
      name: constructor.name,
      arguments: arguments,
      documentation: constructor.documentation,
      deprecation: constructor.deprecation,
    )
  var typedParameters: seq[Type]
  try:
    typedParameters = environment.getTypeConstructor(none((string, SrcSpan)), t.name).parameters
  except UnknownTypeConstructorFailure:
    raiseAssert "Could not find preregistered type constructor"

  # Check if all constructors are deprecated if so error.
  var allDeprecated = constructors.len > 0
  var anyDeprecated = false
  for record in constructors:
    if record.deprecation.isDeprecated: anyDeprecated = true
    else: allDeprecated = false
  if allDeprecated:
    self.problems[].error variant(Error, er, AllVariantsDeprecated, location = t.location)

  # If any constructor record/varient is deprecated while
  # the type is deprecated as a whole that is considered an error.
  if t.deprecation.isDeprecated and constructors.len > 0 and anyDeprecated:
    # Report error on all variants attibuted with deprecated
    for record in constructors:
      if record.deprecation.isDeprecated:
        self.problems[].error variant(Error, er, DeprecatedVariantOnDeprecatedType,
          location = record.location)

  if t.externalErlang.isSome or t.externalJavascript.isSome:
    self.trackFeatureUsage(fkExternalCustomType, t.location)

    if constructors.len > 0:
      self.problems[].error variant(Error, er, ExternalTypeWithConstructors,
        location = t.location)

  TypedCustomType(
    documentation: t.documentation,
    location: t.location,
    endPosition: t.endPosition,
    publicity: t.publicity,
    opaque: t.opaque,
    name: t.name,
    nameLocation: t.nameLocation,
    parameters: t.parameters,
    constructors: constructors,
    typedParameters: typedParameters,
    deprecation: t.deprecation,
    externalErlang: t.externalErlang,
    externalJavascript: t.externalJavascript,
  )

proc analyseCustomType(
    self: var ModuleAnalyzer, t: UntypedCustomType, environment: Environment
): Option[TypedCustomType] =
  try:
    some(self.doAnalyseCustomType(t, environment))
  except TypeFailure as failure:
    self.problems[].error(failure.error)
    none(TypedCustomType)

# -- Functions and constants ---------------------------------------------------------

proc assertValidJavascriptExternal(
    self: var ModuleAnalyzer,
    functionName: string,
    externalJavascript: Option[(string, string, SrcSpan)],
    location: SrcSpan,
) =
  if externalJavascript.isNone:
    return
  let (module, function, _) = externalJavascript.get
  # `^[@a-zA-Z0-9\./:_-]+$`
  var validModule = module.len > 0
  for c in module:
    if c notin {'@', 'a' .. 'z', 'A' .. 'Z', '0' .. '9', '.', '/', ':', '_', '-'}:
      validModule = false
  if not validModule:
    self.problems[].error variant(Error, er, InvalidExternalJavascriptModule,
      location = location, module = module, name = functionName)
  # `^[a-zA-Z_][a-zA-Z0-9_]*$`
  var validFunction = function.len > 0 and function[0] in {'a' .. 'z', 'A' .. 'Z', '_'}
  for c in function:
    if c notin {'a' .. 'z', 'A' .. 'Z', '0' .. '9', '_'}:
      validFunction = false
  if not validFunction:
    self.problems[].error variant(Error, er, InvalidExternalJavascriptFunction,
      location = location, function = function, name = functionName)

proc ensureAnnotationsPresent(
    self: var ModuleAnalyzer,
    arguments: seq[UntypedArg],
    returnAnnotation: Option[TypeAst],
    location: SrcSpan,
) =
  for arg in arguments:
    if arg.annotation.isNone:
      self.problems[].error variant(Error, er, ExternalMissingAnnotation,
        location = arg.location, kind = maParameter)
  if returnAnnotation.isNone:
    self.problems[].error variant(Error, er, ExternalMissingAnnotation,
      location = location, kind = maReturn)

proc ensureFunctionHasAnImplementation(
    self: var ModuleAnalyzer,
    body: seq[UntypedStatement],
    externalErlang, externalJavascript: Option[(string, string, SrcSpan)],
    location: SrcSpan,
): bool =
  if externalErlang.isNone and externalJavascript.isNone and body.len == 0:
    self.problems[].error variant(Error, er, NoImplementation, location = location)
    return false
  true

proc inferModuleConstant(
    self: var ModuleAnalyzer, c: UntypedModuleConstant, environment: Environment
): TypedModuleConstant =
  self.checkNameCase(c.nameLocation, c.name, nmConstant)
  # If the constant's name matches an unqualified import, emit a warning:
  self.checkShadowImport(c.name, c.location, environment)

  environment.references.beginConstant()

  let definition = FunctionDefinition(
    hasBody: true, hasErlangExternal: false, hasJavascriptExternal: false)
  var exprTyper = newExprTyper(environment, definition, self.problems)
  let typedExpr = exprTyper.inferConst(c.annotation, c.value[])
  let typ = typedExpr.typ
  let implementations = exprTyper.implementations

  let minimumRequiredVersion = exprTyper.minimumRequiredVersion
  if minimumRequiredVersion > self.minimumRequiredVersion:
    self.minimumRequiredVersion = minimumRequiredVersion

  self.trackInternalAnnotation(c.publicity)

  let variant = ValueConstructor(
    publicity: c.publicity,
    deprecation: c.deprecation,
    variant: variant(ValueConstructorVariant, vc, ModuleConstant,
      documentation = c.documentation.documentationText,
      location = c.location,
      literal = typedExpr,
      module = self.moduleName,
      name = c.name,
      implementations = implementations),
    typ: typ,
  )

  environment.insertVariable(
    c.name, variant.variant, typ, c.publicity, Deprecation(kind: dpNotDeprecated))
  environment.insertModuleValue(c.name, variant)

  environment.references.registerConstant(c.name, c.location, c.publicity)

  environment.references.registerValueReference(
    environment.currentModule,
    c.name,
    c.name,
    c.nameLocation,
    ReferenceKind(kind: rkDefinition),
  )

  TypedModuleConstant(
    documentation: c.documentation,
    location: c.location,
    name: c.name,
    nameLocation: c.nameLocation,
    annotation: c.annotation,
    publicity: c.publicity,
    value: box(typedExpr),
    typ: typ,
    deprecation: c.deprecation,
    implementations: implementations,
  )

proc inferFunction(
    self: var ModuleAnalyzer, f: UntypedFunction, environment: Environment
): TypedFunction =
  doAssert f.name.isSome, "Function in a definition must be named"
  let (nameLocation, name) = f.name.get
  let target = environment.target
  let bodyLocation =
    if f.body.len > 0: f.body[^1].location else: f.location
  let preregisteredFn = environment.getVariableRef(name)
  doAssert preregisteredFn != nil, "Could not find preregistered type for function"
  let fieldMap = preregisteredFn[].fieldMap
  let preregisteredType = preregisteredFn.typ
  let fnTypes = preregisteredType.fnTypes
  doAssert fnTypes.isSome, "Preregistered type for fn was not a fn"
  let (preregArgumentsTypes, preregReturnType) = fnTypes.get

  # Ensure that folks are not writing inline JavaScript expressions as
  # the implementation for JS externals.
  self.assertValidJavascriptExternal(name, f.externalJavascript, f.location)

  # Find the external implementation for the current target, if one has been given.
  let external =
    targetFunctionImplementation(target, f.externalErlang, f.externalJavascript)

  # The function must have at least one implementation somewhere.
  let hasImplementation = self.ensureFunctionHasAnImplementation(
    f.body, f.externalErlang, f.externalJavascript, f.location)

  if external.isSome:
    # There was an external implementation, so type annotations are
    # mandatory as the Gleam implementation may be absent, and because we
    # think you should always specify types for external functions for
    # clarity + to avoid accidental mistakes.
    self.ensureAnnotationsPresent(f.arguments, f.returnAnnotation, f.location)

  let hasBody = f.body.len > 0
  let definition = FunctionDefinition(
    hasBody: hasBody,
    hasErlangExternal: f.externalErlang.isSome,
    hasJavascriptExternal: f.externalJavascript.isSome,
  )

  # We have already registered the function in the `register_value_from_function`
  # method, but here we must set this as the current function again, so that anything
  # we reference in the body of it can be tracked properly in the call graph.
  environment.references.setCurrentNode(name)

  var typedArguments: seq[TypedArg]

  var typ: Type
  var body: seq[TypedStatement]
  var implementations: Implementations
  var requiredVersion: Version
  var purity: Purity
  # Infer the type using the preregistered args + return types as a starting point
  try:
    discard environment.inNewScope(self.problems[]):
      for k in 0 ..< min(f.arguments.len, preregArgumentsTypes.len):
        let argument = f.arguments[k]
        let typedArgument = TypedArg(
          names: argument.names,
          location: argument.location,
          annotation: argument.annotation,
          typ: preregArgumentsTypes[k],
        )

        # We track which arguments are discarded so we can provide nice
        # error messages when someone
        case typedArgument.names.kind
        of agNamed, agNamedLabelled:
          discard
        of agDiscard:
          environment.discardedNames[typedArgument.names.vDiscard.name] =
            typedArgument.names.vDiscard.location
        of agLabelledDiscard:
          environment.discardedNames[typedArgument.names.vLabelledDiscard.name] =
            typedArgument.names.vLabelledDiscard.nameLocation

        typedArguments.add typedArgument

      var exprTyper = newExprTyper(environment, definition, self.problems)
      doAssert name in self.hydrators, "Could not find hydrator for fn"
      discard self.hydrators.pop(name, exprTyper.hydrator)

      var (arguments, typedBody) = exprTyper.inferFnWithKnownTypes(
        some(name), typedArguments, f.body, some(preregReturnType))
      var argumentsTypes: seq[Type]
      for a in arguments:
        argumentsTypes.add a.typ
      let returnType =
        if typedBody.len > 0: typedBody[^1].typ else: preregReturnType

      # `dict.do_fold` is a bit special: since it belongs to the stdlib
      # it is considered pure by default.
      # However, since it ends up calling its function argument its
      # purity should actually be `Impure`. We need to special case it
      # and set the value ourselves.
      #
      # You might wonder why `do_fold` needs this but other similar
      # functions like `list.each` don't need this special handling.
      # The key difference is `list.each` calls the higher order function
      # in its gleam body (the compiler sees the call there), while
      # `do_fold` is an external, so the compiler can't know what is going
      # on with its function argument and keeps thinking it must be pure.
      purity =
        if exprTyper.environment.currentPackage == STDLIB_PACKAGE_NAME and
            exprTyper.environment.currentModule == "gleam/dict" and name == "do_fold":
          puImpure
        else:
          exprTyper.purity

      typ = fnType(argumentsTypes, returnType)
      body = move typedBody  # upstream moves the body into the function
      implementations = exprTyper.implementations
      requiredVersion = exprTyper.minimumRequiredVersion
      0
  except TypeFailure as failure:
    # If we could not successfully infer the type etc information of the
    # function then register the error and continue anaylsis using the best
    # information that we have, so we can still learn about the rest of the
    # module.
    self.problems[].error(failure.error)
    typ = preregisteredType
    body = @[TypedStatement(kind: stExpression, vExpression: variant(TypedExpr, te, Invalid,
      typ = preregReturnType,
      location = SrcSpan(start: bodyLocation.stop, stop: bodyLocation.stop),
      extraInformation = none(InvalidExpression)))]
    implementations = Implementations.supportingAll
    requiredVersion = Version.new(1, 0, 0)
    purity = puImpure

  if requiredVersion > self.minimumRequiredVersion:
    self.minimumRequiredVersion = requiredVersion

  self.trackInternalAnnotation(f.publicity)

  if f.externalJavascript.isSome and '@' in f.externalJavascript.get[0]:
    self.trackFeatureUsage(fkAtInJavascriptModules, f.externalJavascript.get[2])

  # Assert that the inferred type matches the type of any recursive call
  let unifyError = unify(preregisteredType, typ)
  if unifyError.isSome:
    self.problems[].error(convertUnifyError(unifyError.get, f.location))

  # Ensure that the current target has an implementation for the function.
  # This is done at the expression level while inferring the function body, but we do it again
  # here as externally implemented functions may not have a Gleam body.
  #
  # We don't emit this error if there is no implementation, as this would
  # have already emitted an error above.
  if hasImplementation and
      f.publicity.isImportable and
      environment.targetSupport.isEnforced and
      not implementations.supports(target) and
      # We don't emit this error if there is a body
      # since this would be caught at the statement level
      not hasBody:
    self.problems[].error variant(Error, er, UnsupportedPublicFunctionTarget,
      name = name, target = target, location = f.location)

  let variant = variant(ValueConstructorVariant, vc, ModuleFn,
    documentation = f.documentation.documentationText,
    name = name,
    externalErlang = f.externalErlang.withoutLocation,
    externalJavascript = f.externalJavascript.withoutLocation,
    fieldMap = fieldMap,
    module = environment.currentModule,
    arity = typedArguments.len,
    location = f.location,
    implementations = implementations,
    purity = purity)

  environment.insertVariable(name, variant, preregisteredType, f.publicity, f.deprecation)

  environment.references.registerValueReference(
    environment.currentModule,
    name,
    name,
    nameLocation,
    ReferenceKind(kind: rkDefinition),
  )

  let returnType = preregisteredType.returnType
  doAssert returnType.isSome, "Could not find return type for fn"
  TypedFunction(
    documentation: f.documentation,
    location: f.location,
    name: some((nameLocation, name)),
    publicity: f.publicity,
    deprecation: f.deprecation,
    arguments: typedArguments,
    bodyStart: f.bodyStart,
    endPosition: f.endPosition,
    returnAnnotation: f.returnAnnotation,
    returnType: returnType.get,
    body: body,
    externalErlang: f.externalErlang,
    externalJavascript: f.externalJavascript,
    implementations: implementations,
    purity: purity,
  )

proc generaliseModuleConstant(
    constant: TypedModuleConstant, environment: Environment
): TypedModuleConstant =
  let typ = generalise(constant.typ)

  let found = environment.getVariable(constant.name)
  doAssert found.isSome,
    "module constant not bound in the environment before being generalised"
  let constructor = found.get

  environment.insertVariable(
    constant.name, constructor.variant, typ, constant.publicity, constant.deprecation)

  environment.insertModuleValue(constant.name, ValueConstructor(
    publicity: constant.publicity,
    variant: constructor.variant,
    deprecation: constant.deprecation,
    typ: typ,
  ))

  result = constant
  result.typ = typ

proc generaliseFunction(
    function: sink TypedFunction, environment: Environment, moduleName: string
): TypedFunction =
  doAssert function.name.isSome, "Function in a definition must be named"
  let name = function.name.get[1]

  # Lookup the inferred function information
  let found = environment.getVariableRef(name)
  doAssert found != nil, "Could not find preregistered type for function"
  let fieldMap = found[].fieldMap
  let typ = generalise(found.typ)

  # Insert the function into the module's interface
  let variant = variant(ValueConstructorVariant, vc, ModuleFn,
    documentation = function.documentation.documentationText,
    name = name,
    fieldMap = fieldMap,
    externalErlang = function.externalErlang.withoutLocation,
    externalJavascript = function.externalJavascript.withoutLocation,
    module = moduleName,
    arity = function.arguments.len,
    location = function.location,
    implementations = function.implementations,
    purity = function.purity)
  environment.insertVariable(name, variant, typ, function.publicity, function.deprecation)
  environment.insertModuleValue(name, ValueConstructor(
    publicity: function.publicity,
    deprecation: function.deprecation,
    typ: typ,
    variant: variant,
  ))

  function

# -- The module ---------------------------------------------------------------------

proc inferModule(
    self: var ModuleAnalyzer, module: var UntypedModule
): Outcome[TypedModule, seq[Error]] =
  try:
    validateModuleName(self.moduleName)
  except TypeFailure as failure:
    return self.allErrors[:TypedModule](failure.error)

  let documentation = module.documentation
  var env = EnvironmentArguments(
    ids: self.ids,
    currentPackage: self.packageConfig.name,
    gleamVersion: self.packageConfig.gleamVersion,
    currentModule: self.moduleName,
    target: self.target,
    importableModules: self.importableModules,
    targetSupport: self.targetSupport,
    currentOrigin: self.origin,
    devDependencies: self.devDependencies,
  ).build()

  var definitions = module.takeGroupedDefinitions(self.target)

  # Register any modules, types, and values being imported
  # We process imports first so that anything imported can be referenced
  # anywhere in the module.
  env = imports.run(self.origin, env, definitions.imports, self.problems)

  # Register types so they can be used in constructors and functions
  # earlier in the module.
  for typ in definitions.customTypes:
    try:
      self.registerTypesFromCustomType(typ, env)
    except TypeFailure as failure:
      return self.allErrors[:TypedModule](failure.error)

  var sortedAliases: seq[UntypedTypeAlias]
  try:
    sortedAliases = sortedTypeAliases(definitions.typeAliases)
  except TypeFailure as failure:
    return self.allErrors[:TypedModule](failure.error)
  for typeAlias in sortedAliases:
    self.registerTypeAlias(typeAlias, env)

  for function in definitions.functions:
    self.registerValueFromFunction(function, env)

  # Infer the types of each statement in the module
  var typedImports: seq[TypedImport]
  for `import` in definitions.imports:
    let typed = self.analyseImport(`import`, env)
    if typed.isSome:
      typedImports.add typed.get

  var typedCustomTypes: seq[TypedCustomType]
  for customType in definitions.customTypes:
    let typed = self.analyseCustomType(customType, env)
    if typed.isSome:
      typedCustomTypes.add typed.get

  var typedTypeAliases: seq[TypedTypeAlias]
  for typeAlias in definitions.typeAliases:
    typedTypeAliases.add analyseTypeAlias(typeAlias, env)

  # Sort functions and constants into dependency order for inference.
  # Definitions that do not depend on other definitions are inferred
  # first, then ones that depend on those, etc.
  var typedFunctions: seq[TypedFunction]
  var typedConstants: seq[TypedModuleConstant]
  var definitionGroups: seq[seq[CallGraphNode]]
  try:
    definitionGroups = intoDependencyOrder(move definitions.functions, move definitions.constants)
  except TypeFailure as failure:
    return self.allErrors[:TypedModule](failure.error)

  var workingConstants: seq[TypedModuleConstant]
  var workingFunctions: seq[TypedFunction]
  for group in definitionGroups:
    # A group may have multiple functions and constants that depend on
    # each other by mutual reference.
    for definition in group:
      case definition.kind
      of cgnFunction:
        workingFunctions.add self.inferFunction(definition.vFunction, env)
      of cgnModuleConstant:
        workingConstants.add self.inferModuleConstant(definition.vModuleConstant, env)

    # Now that the entire group has been inferred, generalise their types.
    for i in 0 ..< workingConstants.len:
      typedConstants.add generaliseModuleConstant(move workingConstants[i], env)
    workingConstants.setLen 0
    for i in 0 ..< workingFunctions.len:
      typedFunctions.add generaliseFunction(move workingFunctions[i], env, self.moduleName)
    workingFunctions.setLen 0

  var typedDefinitions = TypedDefinitions(
    imports: move typedImports,
    constants: move typedConstants,
    customTypes: move typedCustomTypes,
    typeAliases: move typedTypeAliases,
    functions: move typedFunctions,
  )

  # Generate warnings for unused items
  let unusedDefinitionPositions = env.handleUnused(self.problems[])

  # Remove imported types and values to create the public interface
  # Private types and values are retained so they can be used in the language
  # server, but are filtered out when type checking to prevent using private
  # items.
  var imported: seq[string]
  for name, info in env.moduleTypes:
    if info.module != self.moduleName:
      imported.add name
  for name in imported:
    env.moduleTypes.del name

  # Ensure no exported values have private types in their type signature
  for value in env.moduleValues.values:
    self.checkForTypeLeaks(value)

  # Resolve deferred type variable aliases now that all unification is
  # done and link chains are stable.
  env.resolveDeferredTypeVariableAliases()

  let isInternal = self.packageConfig.isInternalModule(self.moduleName)

  # We sort warnings and errors to ensure they are emitted in a
  # deterministic order, making them easier to test and debug, and to
  # make the output predictable.
  self.problems[].sort()

  let warnings = self.problems[].takeWarnings()
  if self.warnings != nil:
    for warning in warnings:
      self.warnings(warning)

  var importedModules: HashSet[string]
  for (_, name) in env.importedModules.values:
    importedModules.incl name

  # The environment ends here: its tables move into the module, as upstream's do.
  let typedModule = TypedModule(
    documentation: documentation,
    name: self.moduleName,
    definitions: move typedDefinitions,
    names: move env.names,
    unusedDefinitionPositions: unusedDefinitionPositions,
    typeInfo: ModuleInterface(
      name: self.moduleName,
      types: move env.moduleTypes,
      typesValueConstructors: move env.moduleTypesConstructors,
      values: move env.moduleValues,
      accessors: move env.accessors,
      origin: self.origin,
      package: self.packageConfig.name,
      isInternal: isInternal,
      lineNumbers: self.lineNumbers,
      srcPath: self.srcPath,
      warnings: warnings,
      minimumRequiredVersion: self.minimumRequiredVersion,
      typeAliases: move env.moduleTypeAliases,
      documentation: documentation,
      containsEcho: env.echoFound,
      references: References(
        importedModules: importedModules,
        valueReferences: move env.references.valueReferences,
        typeReferences: move env.references.typeReferences,
        moduleReferences: move env.references.moduleReferences,
        labelReferences: move env.references.labelReferences,
        labelDefinitions: move env.references.labelDefinitions,
      ),
    ),
  )

  let errors = self.problems[].takeErrors()
  if errors.len == 0:
    Outcome[TypedModule, seq[Error]](kind: ocOk, vOk: typedModule)
  else:
    Outcome[TypedModule, seq[Error]](
      kind: ocPartialFailure, partial: typedModule, errors: errors)

proc inferModule*(
    self: ModuleAnalyzerConstructor,
    module: sink UntypedModule,
    lineNumbers: LineNumbers,
    srcPath: string,
): Outcome[TypedModule, seq[Error]] =
  ## Crawl the AST, annotating each node with the inferred type or
  ## returning an error.
  let problems = new Problems
  problems[] = initProblems()
  var analyzer = ModuleAnalyzer(
    target: self.target,
    ids: self.ids,
    origin: self.origin,
    importableModules: self.importableModules,
    warnings: self.warnings,
    directDependencies: self.directDependencies,
    devDependencies: self.devDependencies,
    targetSupport: self.targetSupport,
    packageConfig: self.packageConfig,
    lineNumbers: lineNumbers,
    srcPath: srcPath,
    problems: problems,
    moduleName: module.name,
    minimumRequiredVersion: Version.new(0, 1, 0),
  )
  var module = module
  analyzer.inferModule(module)
