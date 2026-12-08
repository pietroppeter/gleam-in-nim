## port-of: compiler-core/src/analyse/imports.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/analyse/imports.rs.

## The first pass of the module analyser: every `import` of the module puts
## the imported module, and its unqualified types and values, in scope.
##
## Upstream's `Importer` owns the environment for the pass and gives it back;
## here the environment is a `ref`, so `run` changes it in place and returns it.

import std/[options, sets, tables]
import ../[ast, build, reference, rust_enum, src_span]
import ../typ
import ../typ/[environment, error, module_interface]

type
  Importer* = object
    origin: Origin
    environment: Environment
    problems: ref Problems

proc newImporter*(origin: Origin, environment: Environment, problems: ref Problems): Importer =
  Importer(origin: origin, environment: environment, problems: problems)

proc registerImport(self: var Importer, `import`: UntypedImport)

proc run*(
    origin: Origin, env: Environment, imports: seq[UntypedImport], problems: ref Problems
): Environment =
  var importer = newImporter(origin, env, problems)
  for `import` in imports:
    importer.registerImport(`import`)
  importer.environment

proc checkForInvalidImports(self: Importer, moduleInfo: ModuleInterface, location: SrcSpan)
proc registerModule(self: var Importer, `import`: UntypedImport, importInfo: ModuleInterface)
proc registerUnqualifiedType(
  self: var Importer, `import`: ast.UnqualifiedImport, moduleName: string, module: ModuleInterface)
proc registerUnqualifiedValue(
  self: var Importer, `import`: ast.UnqualifiedImport, moduleName: string, module: ModuleInterface)

proc registerImport(self: var Importer, `import`: UntypedImport) =
  let location = `import`.location
  let name = `import`.module

  # Find imported module
  if name notin self.environment.importableModules:
    self.problems[].error variant(Error, er, UnknownModule,
      location = location,
      name = name,
      suggestions = self.environment.suggestModules(name, Imported(kind: imModule)))
    return
  template moduleInfo: untyped = self.environment.importableModules[name]  # no copy

  try:
    self.checkForInvalidImports(moduleInfo, location)
  except TypeFailure as failure:
    self.problems[].error(failure.error)

  try:
    self.registerModule(`import`, moduleInfo)
  except TypeFailure as failure:
    self.problems[].error(failure.error)
    return

  # Insert unqualified imports into scope
  let moduleName = moduleInfo.name
  for typ in `import`.unqualifiedTypes:
    self.registerUnqualifiedType(typ, moduleName, moduleInfo)
  for value in `import`.unqualifiedValues:
    self.registerUnqualifiedValue(value, moduleName, moduleInfo)

proc registerUnqualifiedType(
    self: var Importer, `import`: ast.UnqualifiedImport, moduleName: string, module: ModuleInterface
) =
  let importedName = `import`.asName.get(`import`.name)
  let importLocation = `import`.location

  # Register the unqualified import if it is a type constructor
  var typeInfo: TypeConstructor
  if `import`.name in module.types and module.types[`import`.name].publicity.isImportable:
    typeInfo = module.types[`import`.name]
  elif `import`.name in module.types and self.environment.currentPackage == module.package:
    # If the type belongs to current package, but isn't importable,
    # then we produce error message about usage of private type.
    self.problems[].error variant(Error, er, PrivateTypeUse,
      location = `import`.location, name = `import`.name, moduleName = module.name)
    return
  else:
    # Otherwise, the type either doesn't exist or is from another
    # module, where we do not want to expose information, we produce
    # error message about usage of unknown type.
    self.problems[].error variant(Error, er, UnknownModuleType,
      location = `import`.location,
      name = `import`.name,
      moduleName = module.name,
      typeConstructors = module.publicTypeNames,
      valueWithSameName = module.getImportableValue(`import`.name).isSome)
    return

  typeInfo = typeInfo.withLocation(`import`.location)

  self.environment.names.typeInScope(importedName, typeInfo.typ, typeInfo.parameters)

  self.environment.references.registerType(
    importedName,
    EntityKind(kind: ekImportedType, module: moduleName),
    `import`.location,
    Publicity(kind: pbPrivate),
  )

  let aliasLocation = SrcSpan(start: `import`.nameLocation.stop, stop: `import`.location.stop)

  self.environment.references.registerTypeReference(
    typeInfo.module,
    `import`.name,
    importedName,
    `import`.nameLocation,
    ReferenceKind(kind: rkImport, vImport: aliasLocation),
  )

  # Register the type so we know whether it was imported with an import
  # alias
  self.environment.unqualifiedImportedTypes[importedName] =
    environment.UnqualifiedImport(location: importLocation, hasAlias: `import`.asName.isSome)

  try:
    self.environment.insertTypeConstructor(importedName, typeInfo)
  except TypeFailure as failure:
    self.problems[].error(failure.error)

proc registerUnqualifiedValue(
    self: var Importer, `import`: ast.UnqualifiedImport, moduleName: string, module: ModuleInterface
) =
  let importName = `import`.name
  let location = `import`.location
  let usedName = `import`.asName.get(`import`.name)

  # Register the unqualified import if it is a value
  var valueVariant: ValueConstructorVariant
  if importName in module.values and module.values[importName].publicity.isImportable:
    let value = module.values[importName]
    let implementations = value.variant.implementations
    # Check the target support of the imported value
    if self.environment.targetSupport.isEnforced and
        not implementations.supports(self.environment.target):
      self.problems[].error variant(Error, er, UnsupportedExpressionTarget,
        target = self.environment.target, location = location)

    self.environment.insertVariable(
      usedName, value.variant, value.typ, value.publicity, value.deprecation)
    valueVariant = value.variant
  elif importName in module.values and self.environment.currentPackage == module.package:
    # If the value belongs to current package, but isn't importable,
    # then we produce error message about usage of private value.
    self.problems[].error variant(Error, er, PrivateValueUse,
      location = location, name = importName, moduleName = module.name)
    return
  else:
    # Otherwise, the value either doesn't exist or is from another
    # module, where we do not want to expose information, we produce
    # error message about usage of unknown value.
    self.problems[].error variant(Error, er, UnknownModuleValue,
      location = location,
      name = importName,
      moduleName = module.name,
      valueConstructors = module.publicValueNames,
      typeWithSameName = module.getImportableType(importName).isSome,
      context = mvuUnqualifiedImport)
    return

  case valueVariant.kind
  of vcRecord:
    self.environment.names.namedConstructorInScope(
      valueVariant.vRecord.module, valueVariant.vRecord.name, usedName)
    self.environment.references.registerValue(
      usedName,
      EntityKind(kind: ekImportedConstructor, module: moduleName),
      location,
      Publicity(kind: pbPrivate),
    )

    let aliasLocation =
      SrcSpan(start: `import`.nameLocation.stop, stop: `import`.location.stop)

    self.environment.references.registerValueReference(
      valueVariant.vRecord.module,
      importName,
      usedName,
      `import`.nameLocation,
      ReferenceKind(kind: rkImport, vImport: aliasLocation),
    )
  of vcModuleConstant, vcModuleFn:
    let module =
      if valueVariant.kind == vcModuleConstant: valueVariant.vModuleConstant.module
      else: valueVariant.vModuleFn.module
    self.environment.references.registerValue(
      usedName,
      EntityKind(kind: ekImportedValue, module: moduleName),
      location,
      Publicity(kind: pbPrivate),
    )

    let aliasLocation =
      SrcSpan(start: `import`.nameLocation.stop, stop: `import`.location.stop)

    self.environment.references.registerValueReference(
      module,
      importName,
      usedName,
      `import`.nameLocation,
      ReferenceKind(kind: rkImport, vImport: aliasLocation),
    )
  of vcLocalVariable:
    discard

  # Check if value already was imported
  if usedName in self.environment.unqualifiedImportedNames:
    let previous = self.environment.unqualifiedImportedNames[usedName].location
    self.problems[].error variant(Error, er, DuplicateImport,
      location = location, previousLocation = previous, name = importName)
    return

  # Register the name as imported so it can't be imported a
  # second time in future and so we know whether it was imported with an
  # import alias
  self.environment.unqualifiedImportedNames[usedName] =
    environment.UnqualifiedImport(location: location, hasAlias: `import`.asName.isSome)

proc checkForInvalidImports(self: Importer, moduleInfo: ModuleInterface, location: SrcSpan) =
  ## Check for invalid imports, such as `src` importing `test` or `dev`.
  ## Raises `TypeFailure`.
  if self.origin.isSrc and moduleInfo.package in self.environment.devDependencies:
    fail variant(Error, er, SrcImportingDevDependency,
      importingModule = self.environment.currentModule,
      importedModule = moduleInfo.name,
      package = moduleInfo.package,
      location = location)

  var kind: InvalidImportKind
  if self.origin == orSrc and moduleInfo.origin == orTest:
    # `src` cannot import `test` or `dev`
    kind = iikSrcImportingTest
  elif self.origin == orSrc and moduleInfo.origin == orDev:
    kind = iikSrcImportingDev
  elif self.origin == orDev and moduleInfo.origin == orTest:
    # `dev` cannot import `test`
    kind = iikDevImportingTest
  else:
    return

  fail variant(Error, er, InvalidImport,
    location = location,
    importingModule = self.environment.currentModule,
    importedModule = moduleInfo.name,
    kind = kind)

proc checkNotADuplicateImport(self: Importer, usedName: string, location: SrcSpan) =
  ## Raises `TypeFailure`.
  # Check if a module was already imported with this name
  if usedName in self.environment.importedModules:
    let previousLocation = self.environment.importedModules[usedName][0]
    fail variant(Error, er, DuplicateImport,
      location = location, previousLocation = previousLocation, name = usedName)

proc registerModule(self: var Importer, `import`: UntypedImport, importInfo: ModuleInterface) =
  ## Raises `TypeFailure`.
  let usedName = `import`.usedName
  if usedName.isNone:
    return
  let name = usedName.get

  self.checkNotADuplicateImport(name, `import`.location)

  let aliasLocation = `import`.aliasLocation
  if aliasLocation.isSome:
    self.environment.references.registerAliasedModule(
      name, `import`.module, aliasLocation.get, `import`.location, `import`.moduleLocation)
  else:
    self.environment.references.registerModule(
      name, `import`.module, `import`.location, `import`.moduleLocation, none(SrcSpan))

  # Insert imported module into scope
  self.environment.importedModules[name] = (`import`.location, importInfo.name)

  # Register this module as being imported
  #
  # Emit a warning if the module had already been imported.
  # This isn't an error so long as the modules have different local aliases. In Gleam v2
  # this will likely become an error.
  let previous = self.environment.names.importedModule(`import`.module, name, `import`.location)
  if previous.isSome:
    self.problems[].warning variant(Warning, wa, ModuleImportedTwice,
      name = `import`.module, first = previous.get, second = `import`.location)
