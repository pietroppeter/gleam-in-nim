## port-part-of: compiler-core/src/type_/environment.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/environment.rs.

## The environment of the type checker, and unification.
##
## The environment is what the checker knows while it reads one module: the
## modules it may import, the types and values in scope, the variables of
## the current function and how often each is used, the references between
## names, and the counter that numbers new type variables.
##
## Also here: `unify_unbound_type` and `match_fun_type` of `type_.rs`, which
## only the checker calls. Upstream's `Result<(), UnifyError>` is
## `Option[UnifyError]`: `none` is `Ok(())` (as in `typ/error.nim`). A
## function that fails with another error raises it, inside a `Failure`
## exception (`UnknownValueConstructorFailure`, `MatchFunTypeFailure`), as
## the rest of the type checker does: exceptions inside, values outside (see
## the porting guide).
##
## How the environment differs from the Rust:
##
## - `Environment` is a `ref object`: the expression typer and the hydrator
##   hold it for their whole life, as upstream holds a `&mut`. It inherits
##   the exhaustiveness checker's `CaseEnvironment`, which has two of its
##   fields (`currentModule`, `names`).
## - `imbl::HashMap` (a map that is cheap to copy) is a `Table`: opening a
##   scope copies the scope's table, which costs more but means the same.
## - The `&'a` references to the importable modules are copies of the
##   tables: they are not changed while a module is analysed.
## - Where upstream returns the keys of a `HashMap` (`local_value_names`, the
##   hint of an unknown type), it gives them in a random order, and who shows
##   them sorts or ranks them. Here they come in the table's order.
##
## How `unify` differs from the Rust:
##
## - `t1 == t2` is `equals` (upstream's derived `PartialEq`), not Nim's `==`.
## - Upstream holds a `RefCell` borrow of the right hand side's link while it
##   unifies through it, and later tries `try_borrow_mut` on a link to shorten
##   it: that fails, and the link stays long, when the cell is one of those
##   still borrowed. Nim has no borrows, so `unify` keeps the list of the cells
##   that upstream would hold borrowed (`held`) and skips the shortening for
##   them, as upstream does.

import std/[algorithm, options, sets, tables, unicode]
import ../analyse/inferred
import ../[build, exhaustiveness, reference_tracker, reinterpret, src_span, typ, uid, version_ranges]
import ../hexpm/version
import ../error/edit_distance
import ./[error, module_interface, type_printer]

export module_interface, reference_tracker, type_printer

proc unifyUnboundType*(typ: Type, ownId: uint64): Option[UnifyError] =
  ## This function makes sure that the type variable being unified
  ## doesn't occur within the type it is being unified with. This
  ## prevents the algorithm from inferring recursive types, which
  ## could cause naively-implemented type checking to diverge.
  ## While traversing the type tree.
  if typ.kind == tpVar:
    let variable = typ.vVar.typ
    return
      case variable.kind
      of tvLink:
        unifyUnboundType(variable.vLink.typ, ownId)
      of tvUnbound:
        if variable.vUnbound.id == ownId:
          some(UnifyError(kind: uniRecursiveType))
        else:
          none(UnifyError)
      of tvGeneric:
        none(UnifyError)

  case typ.kind
  of tpNamed:
    for argument in typ.vNamed.arguments:
      let error = unifyUnboundType(argument, ownId)
      if error.isSome: return error
    none(UnifyError)
  of tpFn:
    for argument in typ.vFn.arguments:
      let error = unifyUnboundType(argument, ownId)
      if error.isSome: return error
    unifyUnboundType(typ.vFn.returns, ownId)
  of tpTuple:
    for element in typ.vTuple.elements:
      let error = unifyUnboundType(element, ownId)
      if error.isSome: return error
    none(UnifyError)
  of tpVar:
    raiseAssert "unreachable"

func couldNotUnify(expected, given: Type): UnifyError =
  UnifyError(
    kind: uniCouldNotUnify,
    vCouldNotUnify: UnifyErrorCouldNotUnify(
      expected: expected, given: given, situation: none(UnifyErrorSituation)
    ),
  )

func isHeld(held: seq[TypeVar], cell: TypeVar): bool =
  for h in held:
    if h == cell: # the same cell: `==` on a `ref`
      return true
  false

proc unify(t1, t2: Type, held: var seq[TypeVar]): Option[UnifyError] =
  if t1.equals(t2):
    return none(UnifyError)

  # Collapse right hand side type links. Left hand side will be collapsed in the next block.
  if t2.kind == tpVar and t2.vVar.typ.kind == tvLink:
    # Upstream holds this cell borrowed until the call returns.
    held.add t2.vVar.typ
    result = unify(t1, t2.vVar.typ.vLink.typ, held)
    discard held.pop()
    return

  if t1.kind == tpVar:
    let cell = t1.vVar.typ
    case cell.kind
    of tvLink:
      let t = cell.vLink.typ
      let error = unify(t, t2, held)
      if error.isSome:
        return error
      # Note that the cell is always a Link in this branch.
      # unify may replace t's inner value with another link
      # (See the tvUnbound branch just below)
      # This can cause the compiler to build up an ever-growing chain of links.
      # Therefore, we try to collapse the links. However, the cell
      # may already be borrowed by collapsing the links in t2 at the start
      # of the function, in which case accept the extra link.
      if not held.isHeld(cell):
        cell[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: collapseLinks(t)))
      return none(UnifyError)
    of tvUnbound:
      let error = unifyUnboundType(t2, cell.vUnbound.id)
      if error.isSome:
        return error
      var t2 = t2
      t2.generaliseCustomTypeVariant()
      cell[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: t2))
      return none(UnifyError)
    of tvGeneric:
      if t2.kind == tpVar and t2.vVar.typ.isUnbound:
        t2.vVar.typ[] = TypeVarObj(kind: tvGeneric, vGeneric: TypeVarGeneric(id: cell.vGeneric.id))
        return none(UnifyError)
      return some(couldNotUnify(t1, t2))

  if t2.kind == tpVar:
    let error = unify(t2, t1, held)
    return (if error.isSome: some(flipUnifyError(error.get)) else: error)

  if t1.kind == tpNamed and t2.kind == tpNamed and t1.vNamed.module == t2.vNamed.module and
      t1.vNamed.name == t2.vNamed.name and
      t1.vNamed.arguments.len == t2.vNamed.arguments.len:
    for i in 0 ..< t1.vNamed.arguments.len:
      let error = unifyEnclosedType(
        t1, t2, unify(t1.vNamed.arguments[i], t2.vNamed.arguments[i], held)
      )
      if error.isSome: return error
    return none(UnifyError)

  if t1.kind == tpTuple and t2.kind == tpTuple and
      t1.vTuple.elements.len == t2.vTuple.elements.len:
    for i in 0 ..< t1.vTuple.elements.len:
      let error = unifyEnclosedType(
        t1, t2, unify(t1.vTuple.elements[i], t2.vTuple.elements[i], held)
      )
      if error.isSome: return error
    return none(UnifyError)

  if t1.kind == tpFn and t2.kind == tpFn:
    let (arguments1, arguments2) = (t1.vFn.arguments, t2.vFn.arguments)
    if arguments1.len != arguments2.len:
      return some(unifyWrongArity(t1, arguments1.len, t2, arguments2.len))
    for i in 0 ..< arguments1.len:
      if unify(arguments1[i], arguments2[i], held).isSome:
        return some(unifyWrongArguments(t1, arguments1[i], t2, arguments2[i], i))
    if unify(t1.vFn.returns, t2.vFn.returns, held).isSome:
      return some(unifyWrongReturns(t1, t1.vFn.returns, t2, t2.vFn.returns))
    return none(UnifyError)

  some(couldNotUnify(t1, t2))

proc unify*(t1, t2: Type): Option[UnifyError] =
  ## Unify two types that should be the same.
  ## Any unbound type variables will be linked to the other type as they are the same.
  ##
  ## It two types are found to not be the same an error is returned.
  var held: seq[TypeVar]
  unify(t1, t2, held)

# ---------------------------------------------------------------------------
# The scope, with an undo log.
#
# Upstream's scope is an `imbl::HashMap`, a persistent map: opening a scope
# clones it in constant time, closing one puts the clone back. A Nim `Table`
# copy costs as much as the table, and the scope holds the prelude and every
# value of the module, so here a scope remembers what it changed instead: each
# write logs the name and the value it replaced, and closing a scope undoes the
# writes made since it opened (side quest *Where the time goes*). Reads are a
# plain `Table` lookup; writes go through `[]=` and `setType`, so none is missed.

type
  Scope* = object
    table: Table[string, ValueConstructor]
    trail: seq[(string, Option[ValueConstructor])]

  ScopeMark* = distinct int

func initScope*(values: Table[string, ValueConstructor]): Scope =
  Scope(table: values)

func contains*(self: Scope, name: string): bool {.inline.} = name in self.table

func `[]`*(self: Scope, name: string): lent ValueConstructor {.inline.} =
  self.table[name]

iterator keys*(self: Scope): string =
  for name in self.table.keys: yield name

func len*(self: Scope): int {.inline.} = self.table.len

proc `[]=`*(self: var Scope, name: string, value: sink ValueConstructor) =
  # The old value moves to the trail: it is replaced right after.
  var old = none(ValueConstructor)
  self.table.withValue(name, slot):
    old = some(move slot[])
  self.trail.add (name, move old)
  self.table[name] = value

proc setType*(self: var Scope, name: string, typ: Type) =
  ## Upstream mutates the value in place (`get_mut`); logged like a write.
  var value = self.table[name]
  value.typ = typ
  self[name] = value

func mark*(self: Scope): ScopeMark {.inline.} = ScopeMark(self.trail.len)

proc rollback*(self: var Scope, mark: ScopeMark) =
  ## Undo every write made since `mark`, newest first.
  while self.trail.len > int(mark):
    let (name, previous) = self.trail.pop()
    if previous.isSome: self.table[name] = previous.get
    else: self.table.del(name)

# ---------------------------------------------------------------------------
# The environment.

type
  UnqualifiedImport* = object
    location*: SrcSpan
      ## The location of the import. For example:
      ## ```gleam
      ## import gleam/result.{type Result as MyResult}
      ## //                   ^^^^^^^^^^^^^^^^^^^^^^^
      ## ```
    hasAlias*: bool ## Whether the unqualified import has been aliased.

  VariableUsage* = object
    origin: VariableOrigin
    location: SrcSpan
    usages: int
    recursiveUsages: int

  Environment* = ref object of CaseEnvironment
    ## `currentModule` and `names` are `CaseEnvironment`'s.
    currentPackage*: string
    origin*: Origin
    gleamVersion*: Option[Ranges[Version]]
      ## The gleam version range required by the current package as stated in its
      ## gleam.toml
    target*: Target
    ids*: UniqueIdGenerator
    previousId: uint64
    unqualifiedImportedNames*: Table[string, UnqualifiedImport]
      ## Names of types or values that have been imported in unqualified fashion
      ## from other modules. Used to prevent multiple imports using the same
      ## name and to check if an item has an import alias.
    unqualifiedImportedTypes*: Table[string, UnqualifiedImport]
    importableModules*: ImportableModules
    importedModules*: Table[string, (SrcSpan, string)]
      ## Upstream keeps a `&ModuleInterface`; we keep the module's name and
      ## find its interface in `importableModules` (`importedModule`): a copy
      ## of a whole interface per import was a tenth of a first build.
      ## Modules that have been imported by the current module, along with the
      ## location of the import statement where they were imported.
    scope*: Scope
      ## Values defined in the current function (or the prelude)
    discardedNames*: Table[string, SrcSpan]
      ## The names of all the ignored variables and arguments in scope:
      ## `let _var = 10` `pub fn main(_var) { todo }`.
    moduleTypes*: Table[string, TypeConstructor]
      ## Types defined in the current module (or the prelude)
    moduleTypesConstructors*: Table[string, TypeVariantConstructors]
      ## Mapping from types to constructor names in the current module (or the prelude)
    moduleTypeAliases*: Table[string, TypeAliasConstructor]
    moduleValues*: Table[string, ValueConstructor]
      ## Values defined in the current module (or the prelude)
    accessors*: Table[string, AccessorsMap]
      ## Accessors defined in the current module
    localVariableUsages*: seq[Table[string, VariableUsage]]
      ## local_variable_usages is a stack of scopes. When a local variable is created it is
      ## added to the top scope. When a local variable is used we crawl down the scope
      ## stack for a variable with that name and mark it as used.
    targetSupport*: TargetSupport
      ## Used to determine if all functions/constants need to support the current
      ## compilation target.
    deferredTypeVariableAliases*: seq[(uint64, Type)]
      ## Deferred type variable aliases: `(source_generic_id, instantiated_type)`.
      ## During `instantiate`, when a generic type variable is replaced with a new
      ## unbound var, we record the pair here. After type checking, we resolve
      ## these by following link chains in the types to find the final unbound var
      ## IDs and register the original names for them.
    echoFound*: bool
      ## Wether we ran into an `echo` or not while analysing the current module.
    references*: ReferenceTracker
    devDependencies*: HashSet[string]

  EnvironmentArguments* = object
    ids*: UniqueIdGenerator
    currentPackage*: string
    gleamVersion*: Option[Ranges[Version]]
    currentModule*: string
    target*: Target
    importableModules*: ImportableModules
    targetSupport*: TargetSupport
    currentOrigin*: Origin
    devDependencies*: HashSet[string]

  ScopeResetData* = object
    localValues: ScopeMark
    discardedNames: Table[string, SrcSpan]

  ImportedKind* = enum
    ## An imported name, for looking up a module which exports it
    imModule ## An imported module, with no extra information
    imType ## An imported type
    imValue ## An imported value

  Imported* = object
    case kind*: ImportedKind
    of imModule: discard
    of imType: vType*: string
    of imValue: vValue*: string

  UnknownValueConstructorFailure* = object of CatchableError
    ## Upstream's `Err(UnknownValueConstructorError)`.
    error*: UnknownValueConstructorError

  UnknownTypeConstructorFailure* = object of CatchableError
    ## Upstream's `Err(UnknownTypeConstructorError)`.
    error*: UnknownTypeConstructorError

  MatchFunTypeFailure* = object of CatchableError
    ## Upstream's `Err(MatchFunTypeError)`.
    error*: MatchFunTypeError

template importedModule*(self: Environment, alias: string): untyped =
  ## The interface of the module imported as `alias`, in place (no copy).
  self.importableModules[self.importedModules[alias][1]]

proc failWith(error: UnknownValueConstructorError) {.noreturn.} =
  raise (ref UnknownValueConstructorFailure)(msg: "unknown value constructor", error: error)

proc failWith(error: UnknownTypeConstructorError) {.noreturn.} =
  raise (ref UnknownTypeConstructorFailure)(msg: "unknown type constructor", error: error)

proc failWith(error: MatchFunTypeError) {.noreturn.} =
  raise (ref MatchFunTypeFailure)(msg: "not the function expected", error: error)

proc buildNames(prelude: ModuleInterface, importableModules: ImportableModules): Names =
  result = initNames()

  # Insert prelude types and values into scope
  for name in prelude.values.keys:
    result.namedConstructorInScope(PRELUDE_MODULE_NAME, name, name)
  for name in prelude.types.keys:
    result.namedTypeInScope(PRELUDE_MODULE_NAME, name, name)

  # Find potential type aliases which reexport internal types
  for module in importableModules.values:
    # Internal modules are not part of the public API so they are also
    # not considered.
    if module.isInternal:
      continue
    for aliasName, alias in module.typeAliases:
      # An alias can only be a public reexport if it is public.
      if alias.publicity.isPublic:
        result.maybeRegisterReexportAlias(module.package, aliasName, alias)

proc newEnvironment*(arguments: EnvironmentArguments): Environment =
  ## Upstream `Environment::new` (and `EnvironmentArguments::build`).
  if PRELUDE_MODULE_NAME notin arguments.importableModules:
    raiseAssert "Unable to find prelude in importable modules"
  template prelude: untyped = arguments.importableModules[PRELUDE_MODULE_NAME]  # no copy
  let names = buildNames(prelude, arguments.importableModules)
  Environment(
    currentPackage: arguments.currentPackage,
    gleamVersion: arguments.gleamVersion,
    previousId: arguments.ids.next(),
    ids: arguments.ids,
    origin: arguments.currentOrigin,
    target: arguments.target,
    moduleTypes: prelude.types,
    moduleTypesConstructors: prelude.typesValueConstructors,
    accessors: prelude.accessors,
    scope: initScope(prelude.values),
    importableModules: arguments.importableModules,
    currentModule: arguments.currentModule,
    localVariableUsages: @[initTable[string, VariableUsage]()],
    targetSupport: arguments.targetSupport,
    names: names,
    echoFound: false,
    references: newReferenceTracker(),
    devDependencies: arguments.devDependencies,
  )

proc build*(arguments: EnvironmentArguments): Environment =
  newEnvironment(arguments)

proc handleUnusedVariables(
    self: Environment, unused: Table[string, VariableUsage], problems: var Problems
) =
  ## The warnings come in the table's order; upstream's in its `HashMap`'s,
  ## and `Problems::sort` orders them by location.
  for usage in unused.values:
    if usage.usages == 0:
      problems.warning(Warning(
        kind: waUnusedVariable,
        vUnusedVariable: WarningUnusedVariable(location: usage.location, origin: usage.origin),
      ))
    # If the function parameter is actually used somewhere, but all the
    # usages are just passing it along in a recursive call, then it
    # counts as being unused too.
    elif usage.origin.isFunctionParameter and usage.recursiveUsages == usage.usages:
      problems.warning(Warning(
        kind: waUnusedRecursiveArgument,
        vUnusedRecursiveArgument: WarningUnusedRecursiveArgument(location: usage.location),
      ))

proc openNewScope*(self: Environment): ScopeResetData =
  result = ScopeResetData(localValues: self.scope.mark, discardedNames: self.discardedNames)
  self.localVariableUsages.add initTable[string, VariableUsage]()

proc closeScope*(
    self: Environment, data: ScopeResetData, wasSuccessful: bool, problems: var Problems
) =
  if self.localVariableUsages.len == 0:
    raiseAssert "There was no top entity scope."
  let unused = self.localVariableUsages.pop()
  # We only check for unused entities if the scope was successfully
  # processed. If it was not then any seemingly unused entities may have
  # been used beyond the point where the error occurred, so we don't want
  # to incorrectly warn about them.
  if wasSuccessful:
    self.handleUnusedVariables(unused, problems)
  self.scope.rollback(data.localValues)
  self.discardedNames = data.discardedNames

template inNewScope*(self: Environment, problems: var Problems, body: untyped): untyped =
  ## Upstream `in_new_scope`: runs `body` in a new scope, and closes it
  ## whether `body` returns or raises (a raise is upstream's `Err`).
  let initial = self.openNewScope()
  var successful = false
  try:
    let value = body
    successful = true
    value
  finally:
    self.closeScope(initial, successful, problems)

proc nextUid*(self: Environment): uint64 =
  let id = self.ids.next()
  self.previousId = id
  id

proc previousUid*(self: Environment): uint64 =
  self.previousId

proc resolveTypeVarId(typ: Type): Option[uint64] =
  ## Follow link chains in a type to find the final unbound or generic var ID.
  case typ.kind
  of tpVar:
    let v = typ.vVar.typ
    case v.kind
    of tvUnbound: some(v.vUnbound.id)
    of tvGeneric: some(v.vGeneric.id)
    of tvLink: resolveTypeVarId(v.vLink.typ)
  of tpNamed, tpFn, tpTuple:
    none(uint64)

proc resolveDeferredTypeVariableAliases*(self: Environment) =
  ## Resolve deferred type variable aliases. During `instantiate`, generic
  ## type variables are replaced with new unbound vars, but those vars may
  ## later get linked to other vars during unification. This method follows
  ## the link chains to find the final unbound var IDs and registers the
  ## original names for them.
  let deferred = move self.deferredTypeVariableAliases
  self.deferredTypeVariableAliases = @[]
  for (sourceId, typ) in deferred:
    let alias = self.names.getTypeVariable(sourceId)
    if alias.isSome:
      let finalId = resolveTypeVarId(typ)
      if finalId.isSome:
        # Only register if the target doesn't already have a name.
        # This avoids overwriting user-provided names (e.g. from
        # annotations) with names from instantiated type parameters.
        if self.names.getTypeVariable(finalId.get).isNone:
          self.names.typeVariableInScope(finalId.get, alias.get)

proc newUnboundVar*(self: Environment): Type =
  ## Create a new unbound type that is a specific type, we just don't
  ## know which one yet.
  unboundVar(self.nextUid())

proc newGenericVar*(self: Environment): Type =
  ## Create a new generic type that can stand in for any type.
  genericVar(self.nextUid())

proc insertLocalVariable*(
    self: Environment, name: string, location: SrcSpan, origin: VariableOrigin, typ: Type
) =
  ## Insert a variable in the current scope.
  self.scope[name] = localVariable(location, origin, typ)

proc insertVariable*(
    self: Environment,
    name: string,
    variant: sink ValueConstructorVariant,
    typ: Type,
    publicity: Publicity,
    deprecation: Deprecation,
) =
  ## Insert a variable in the current scope.
  self.scope[name] = ValueConstructor(
    publicity: publicity, deprecation: deprecation, variant: variant, typ: typ
  )

proc insertModuleValue*(self: Environment, name: string, value: sink ValueConstructor) =
  ## Insert a value into the current module.
  ## Errors if the module already has a value with that name.
  self.moduleValues[name] = value

proc getVariable*(self: Environment, name: string): Option[ValueConstructor] =
  ## Lookup a variable in the current scope.
  if name in self.scope: some(self.scope[name]) else: none(ValueConstructor)

proc getVariableRef*(self: Environment, name: string): Borrowed[ValueConstructor] =
  ## `get_variable` as upstream has it, a reference into the scope (nil for
  ## none): valid until the scope is next written. `getVariable` copies.
  self.scope.table.withValue(name, value):
    result = value[].borrow

proc incrementUsage*(self: Environment, name: string) =
  ## Increments an entity's usage in the current or nearest enclosing scope
  for i in countdown(self.localVariableUsages.high, 0):
    if name in self.localVariableUsages[i]:
      self.localVariableUsages[i][name].usages += 1
      return

proc incrementRecursiveUsage*(self: Environment, name: string) =
  for i in countdown(self.localVariableUsages.high, 0):
    if name in self.localVariableUsages[i]:
      self.localVariableUsages[i][name].recursiveUsages += 1
      return

proc getModuleConst*(self: Environment, name: string): Option[ValueConstructor] =
  ## Lookup a module constant in the current scope.
  self.incrementUsage(name)
  if name in self.moduleValues and self.moduleValues[name].variant.kind == vcModuleConstant:
    some(self.moduleValues[name])
  else:
    none(ValueConstructor)

func duplicateTypeName(name: string, location, previousLocation: SrcSpan): Error =
  Error(
    kind: erDuplicateTypeName,
    vDuplicateTypeName: ErrorDuplicateTypeName(
      name: name, location: location, previousLocation: previousLocation
    ),
  )

proc insertTypeConstructor*(self: Environment, typeName: string, info: TypeConstructor) =
  ## Map a type in the current scope. Errors (raises `TypeFailure`) if the
  ## module already has a type with that name, unless the type is from the
  ## prelude.
  let previous = if typeName in self.moduleTypes: some(self.moduleTypes[typeName]) else: none(TypeConstructor)
  self.moduleTypes[typeName] = info
  if previous.isSome and not isPreludeModule(previous.get.module):
    fail(duplicateTypeName(typeName, info.origin, previous.get.origin))

proc insertTypeAlias*(self: Environment, typeName: string, info: TypeAliasConstructor) =
  ## Map a type alias in the current scope. Errors (raises `TypeFailure`) if
  ## the module already has a type with that name, unless the type is from
  ## the prelude.
  let previous =
    if typeName in self.moduleTypeAliases: some(self.moduleTypeAliases[typeName])
    else: none(TypeAliasConstructor)
  self.moduleTypeAliases[typeName] = info
  if previous.isSome and not isPreludeModule(previous.get.module):
    fail(duplicateTypeName(typeName, info.origin, previous.get.origin))

proc assertUniqueTypeName*(self: Environment, name: string, location: SrcSpan) =
  ## Raises `TypeFailure` when the module already has a type of that name
  ## that is not the prelude's.
  if name in self.moduleTypes:
    let previous = self.moduleTypes[name]
    if not isPreludeModule(previous.module):
      fail(duplicateTypeName(name, location, previous.origin))

proc insertTypeToConstructors*(
    self: Environment, typeName: string, constructors: TypeVariantConstructors
) =
  ## Map a type to constructors in the current scope.
  self.moduleTypesConstructors[typeName] = constructors

proc localValueNames*(self: Environment): seq[string] =
  for name in self.scope.keys:
    if name != PIPE_VARIABLE:
      result.add name

proc rfind(s: string, c: char): int =
  for i in countdown(s.high, 0):
    if s[i] == c:
      return i
  -1

proc lastSegment(module: string): string =
  ## `module.split('/').next_back().unwrap_or(module)`
  let slash = module.rfind('/')
  if slash < 0: module else: module[slash + 1 .. ^1]

func `<`(a, b: ModuleSuggestion): bool =
  ## Upstream's derived `Ord`: by variant (`Importable` first), then name.
  if a.kind != b.kind:
    return a.kind < b.kind
  case a.kind
  of msImportable: a.vImportable < b.vImportable
  of msImported: a.vImported < b.vImported

proc suggestModules*(self: Environment, module: string, imported: Imported): seq[ModuleSuggestion] =
  var suggestions: seq[ModuleSuggestion]
  for importable in self.importableModules.keys:
    # `pairs` would copy every interface.
    template moduleInfo: untyped = self.importableModules[importable]
    if moduleInfo.isInternal and moduleInfo.package != self.currentPackage:
      continue
    # Don't suggest importing modules if they are already imported
    if lastSegment(importable) in self.importedModules:
      continue
    case imported.kind
    of imType:
      if moduleInfo.getPublicType(imported.vType).isSome:
        suggestions.add ModuleSuggestion(kind: msImportable, vImportable: importable)
    of imValue:
      if moduleInfo.getPublicValue(imported.vValue).isSome:
        suggestions.add ModuleSuggestion(kind: msImportable, vImportable: importable)
    of imModule:
      discard
  for name in self.importedModules.keys:
    suggestions.add ModuleSuggestion(kind: msImported, vImported: name)

  let threshold = max(module.runeLen div 3, 1)

  # Filter and sort options based on edit distance.
  suggestions.sort(proc(a, b: ModuleSuggestion): int =
    if a < b: -1 elif b < a: 1 else: 0)
  var ranked: seq[(ModuleSuggestion, int)]
  for suggestion in suggestions:
    let distance = editDistance(module, suggestion.lastNameComponent, threshold)
    if distance.isSome:
      ranked.add (suggestion, distance.get)
  # A stable sort by distance, as `sorted_by_key`.
  ranked.sort(proc(a, b: (ModuleSuggestion, int)): int = cmp(a[1], b[1]))
  for (suggestion, _) in ranked:
    result.add suggestion

proc unknownTypeHint(self: Environment, typeName: string): UnknownTypeHint =
  if typeName in self.scope:
    UnknownTypeHint(kind: uthValueInScopeWithSameName)
  else:
    var names: seq[string]
    for name in self.moduleTypes.keys:
      names.add name
    UnknownTypeHint(kind: uthAlternativeTypes, vAlternativeTypes: names)

proc getTypeConstructor*(
    self: Environment, module: Option[(string, SrcSpan)], name: string
): TypeConstructor =
  ## Lookup a type in the current scope. Raises
  ## `UnknownTypeConstructorFailure`.
  if module.isNone:
    if name notin self.moduleTypes:
      failWith(UnknownTypeConstructorError(
        kind: utcType,
        vType: UnknownTypeConstructorErrorType(name: name, hint: self.unknownTypeHint(name)),
      ))
    return self.moduleTypes[name]

  let moduleName = module.get[0]
  if moduleName notin self.importedModules:
    failWith(UnknownTypeConstructorError(
      kind: utcModule,
      vModule: UnknownTypeConstructorErrorModule(
        name: moduleName,
        suggestions: self.suggestModules(moduleName, Imported(kind: imType, vType: name)),
      ),
    ))
  template moduleInterface: untyped = self.importedModule(moduleName)  # no copy
  self.references.registerModuleReferenceByAlias(moduleName)

  if name in moduleInterface.types:
    let typeInfo = moduleInterface.types[name]
    if typeInfo.publicity.isImportable:
      return typeInfo
    # If the type belongs to current package, but isn't importable,
    # then we produce error message about usage of private type.
    if self.currentPackage == moduleInterface.package:
      failWith(UnknownTypeConstructorError(
        kind: utcPrivateModuleType,
        vPrivateModuleType: UnknownTypeConstructorErrorPrivateModuleType(
          name: name, moduleName: moduleInterface.name
        ),
      ))
  # Otherwise, the type either doesn't exist or is from another
  # module, where we do not want to expose information, we produce
  # error message about usage of unknown type.
  failWith(UnknownTypeConstructorError(
    kind: utcModuleType,
    vModuleType: UnknownTypeConstructorErrorModuleType(
      name: name,
      moduleName: moduleInterface.name,
      typeConstructors: moduleInterface.publicTypeNames,
      importedTypeAsValue: false,
    ),
  ))

proc getConstructorsForTypeOrFail*(
    self: Environment, module, name: string
): TypeVariantConstructors =
  ## Upstream `get_constructors_for_type`: lookup constructors for type in
  ## the current scope. Raises `UnknownTypeConstructorFailure`.
  let module = if module.len == 0 or module == self.currentModule: none(string) else: some(module)
  if module.isNone:
    if name notin self.moduleTypesConstructors:
      failWith(UnknownTypeConstructorError(
        kind: utcType,
        vType: UnknownTypeConstructorErrorType(name: name, hint: self.unknownTypeHint(name)),
      ))
    return self.moduleTypesConstructors[name]
  let m = module.get
  if m notin self.importableModules:
    failWith(UnknownTypeConstructorError(
      kind: utcModule,
      vModule: UnknownTypeConstructorErrorModule(
        name: name, suggestions: self.suggestModules(m, Imported(kind: imType, vType: name))
      ),
    ))
  template moduleInterface: untyped = self.importableModules[m]  # no copy
  if name notin moduleInterface.typesValueConstructors:
    failWith(UnknownTypeConstructorError(
      kind: utcModuleType,
      vModuleType: UnknownTypeConstructorErrorModuleType(
        name: name,
        moduleName: moduleInterface.name,
        typeConstructors: moduleInterface.publicTypeNames,
        importedTypeAsValue: false,
      ),
    ))
  moduleInterface.typesValueConstructors[name]

method getConstructorsForType*(
    self: Environment, module, name: string
): ptr TypeVariantConstructors =
  ## The exhaustiveness checker's question: the constructors in place, or nil
  ## where `getConstructorsForTypeOrFail` would fail.
  if module.len == 0 or module == self.currentModule:
    if name in self.moduleTypesConstructors:
      return addr self.moduleTypesConstructors[name]
    return nil
  if module notin self.importableModules: return nil
  if name notin self.importableModules[module].typesValueConstructors: return nil
  addr self.importableModules[module].typesValueConstructors[name]

proc getPossibleModulesWithValue*(self: Environment, name: string): seq[string] =
  ## The imported modules that have a value of that name that the current
  ## module may use, sorted.
  for moduleName, (_, fullName) in self.importedModules:
    template module: untyped = self.importableModules[fullName]  # no copy
    let found =
      if module.package == self.currentPackage: module.getImportableValue(name)
      else: module.getPublicValue(name)
    if found.isSome:
      result.add moduleName
  result.sort()

proc getPossibleModulesWithFunction*(self: Environment, name: string, arity: int): seq[string] =
  ## The imported modules that have a function of that name and arity that
  ## the current module may use, sorted.
  for moduleName, (_, fullName) in self.importedModules:
    template module: untyped = self.importableModules[fullName]  # no copy
    let found =
      if module.package == self.currentPackage: module.getImportableFunction(name, arity)
      else: module.getPublicFunction(name, arity)
    if found.isSome:
      result.add moduleName
  result.sort()

proc getValueConstructor*(
    self: Environment, module: Option[string], name: string
): ValueConstructor =
  ## Lookup a value constructor in the current scope. Raises
  ## `UnknownValueConstructorFailure`.
  if module.isNone:
    if name notin self.scope:
      failWith(UnknownValueConstructorError(
        kind: uvcVariable,
        vVariable: UnknownValueConstructorErrorVariable(
          name: name,
          variables: self.localValueNames,
          typeWithNameInScope: name in self.moduleTypes,
          possibleModules: self.getPossibleModulesWithValue(name),
        ),
      ))
    return self.scope[name]

  let moduleName = module.get
  if moduleName notin self.importedModules:
    failWith(UnknownValueConstructorError(
      kind: uvcModule,
      vModule: UnknownValueConstructorErrorModule(
        name: moduleName,
        suggestions: self.suggestModules(moduleName, Imported(kind: imValue, vValue: name)),
      ),
    ))
  template moduleInterface: untyped = self.importedModule(moduleName)  # no copy
  self.references.registerModuleReferenceByAlias(moduleName)
  let value = moduleInterface.getImportableValue(name)
  if value.isNone:
    failWith(UnknownValueConstructorError(
      kind: uvcModuleValue,
      vModuleValue: UnknownValueConstructorErrorModuleValue(
        name: name,
        moduleName: moduleInterface.name,
        valueConstructors: moduleInterface.publicValueNames,
        importedValueAsType: false,
      ),
    ))
  value.get

proc typeValueConstructorToConstructor(
    self: Environment, module: string, variant: TypeValueConstructor
): Option[ValueConstructor] =
  if module == self.currentModule:
    if variant.name in self.scope: some(self.scope[variant.name]) else: none(ValueConstructor)
  else:
    if module notin self.importedModules:
      return none(ValueConstructor)
    self.importedModule(module).getImportableValue(variant.name)

proc getTypeVariantsFields*(self: Environment, module, name: string): seq[string] =
  ## The labels of the fields of every variant of a type. Upstream walks
  ## the field maps' `HashMap`s, in their order: here it is the tables'.
  var constructors: TypeVariantConstructors
  try:
    constructors = self.getConstructorsForTypeOrFail(module, name)
  except UnknownTypeConstructorFailure:
    return @[]
  for variant in constructors.variants:
    let constructor = self.typeValueConstructorToConstructor(module, variant)
    if constructor.isNone:
      continue
    let fieldMap = constructor.get.variant.recordFieldMap
    if fieldMap.isNone:
      continue
    for label in fieldMap.get.fields.keys:
      result.add label

proc insertAccessors*(self: Environment, typeName: string, accessors: AccessorsMap) =
  self.accessors[typeName] = accessors

proc instantiate*[H](
    self: Environment, t: Type, ids: var Table[uint64, Type], hydrator: H
): Type =
  ## Instantiate converts generic variables into unbound ones. `hydrator` is
  ## upstream's `&Hydrator` (generic here, because `typ/hydrator.nim` imports
  ## this module): only its `isRigid` is asked.
  ##
  ## Upstream builds a new `Arc` for every named, function and tuple type.
  ## A type is never changed after it is built (only its variables are), so
  ## when nothing inside changed this returns `t` itself: the same type,
  ## without copying its strings.
  mixin isRigid
  case t.kind
  of tpNamed:
    template n: untyped = t.vNamed  # no copy of its arguments, replaced below
    if n.arguments.len == 0:
      return t
    var arguments: seq[Type]
    var unchanged = true
    for typ in n.arguments:
      let instantiated = self.instantiate(typ, ids, hydrator)
      unchanged = unchanged and instantiated == typ  # the same `ref`
      arguments.add instantiated
    if unchanged:
      return t
    Type(kind: tpNamed, vNamed: TypeNamed(publicity: n.publicity, package: n.package,
      module: n.module, name: n.name, arguments: move arguments,
      inferredVariant: n.inferredVariant))
  of tpVar:
    let variable = t.vVar.typ
    case variable.kind
    of tvLink:
      return self.instantiate(variable.vLink.typ, ids, hydrator)
    of tvUnbound:
      return t  # upstream: a new `Arc` around the same variable
    of tvGeneric:
      let id = variable.vGeneric.id
      if id in ids:
        return ids[id]
      if not hydrator.isRigid(id):
        # Check this in the hydrator, i.e. is it a created type
        let v = self.newUnboundVar()
        ids[id] = v
        # Record this pairing so that after type checking
        # we can resolve any link chains and register the
        # original name for the final unbound variable.
        self.deferredTypeVariableAliases.add (id, v)
        return v
    t  # a rigid generic: upstream a new `Arc` around the same variable
  of tpFn:
    var arguments: seq[Type]
    var unchanged = true
    for typ in t.vFn.arguments:
      let instantiated = self.instantiate(typ, ids, hydrator)
      unchanged = unchanged and instantiated == typ
      arguments.add instantiated
    let returns = self.instantiate(t.vFn.returns, ids, hydrator)
    if unchanged and returns == t.vFn.returns:
      return t
    fnType(arguments, returns)
  of tpTuple:
    var elements: seq[Type]
    var unchanged = true
    for typ in t.vTuple.elements:
      let instantiated = self.instantiate(typ, ids, hydrator)
      unchanged = unchanged and instantiated == typ
      elements.add instantiated
    if unchanged:
      return t
    tupleType(elements)

proc initUsage*(
    self: Environment,
    name: string,
    origin: VariableOrigin,
    location: SrcSpan,
    problems: var Problems,
) =
  if self.localVariableUsages.len == 0:
    raiseAssert "Attempted to access non-existent entity usages scope"
  let previous =
    if name in self.localVariableUsages[^1]: some(self.localVariableUsages[^1][name])
    else: none(VariableUsage)
  self.localVariableUsages[^1][name] =
    VariableUsage(origin: origin, location: location, usages: 0, recursiveUsages: 0)
  if previous.isSome and previous.get.usages == 0:
    # an entity was overwritten in the top most scope without being used
    var unused = initTable[string, VariableUsage]()
    unused[name] = previous.get
    self.handleUnusedVariables(unused, problems)

proc handleUnused*(self: Environment, problems: var Problems): HashSet[int] =
  ## Emits the warnings about unused variables, values, types and imports;
  ## returns the start of the unused definitions. In the order of upstream's
  ## loops over tables, as `handleUnusedVariables`.
  if self.localVariableUsages.len == 0:
    raiseAssert "Expected a bottom level of entity usages."
  let unused = self.localVariableUsages.pop()
  self.handleUnusedVariables(unused, problems)

  # We have to handle unused imported entites a bit differently when
  # emitting warning: when an import list is unused all its items and
  # the import itself are unused:
  #
  # ```
  # import wibble.{unused, also_unused}
  #        ^^^^^^  ^^^^^^  ^^^^^^^^^^^ Everything is unused here
  # ```
  #
  # But instead of emitting three warnings, what we really want is to
  # emit just a single warning encompassing the entire line! So we have
  # to hold on all unused imported entities and emit a warning for those
  # only if the module they come from is not also unused.
  var unusedModules: HashSet[string]
  var unusedImportedItems: seq[(string, Warning)]

  for entity, info in self.references.unused:
    let name = entity.name
    let location = info.origin
    var warning: Warning
    case info.kind.kind
    of ekFunction:
      result.incl location.start
      warning = Warning(kind: waUnusedPrivateFunction,
        vUnusedPrivateFunction: WarningUnusedPrivateFunction(location: location, name: name))
    of ekConstant:
      result.incl location.start
      warning = Warning(kind: waUnusedPrivateModuleConstant,
        vUnusedPrivateModuleConstant: WarningUnusedPrivateModuleConstant(
          location: location, name: name))
    of ekConstructor:
      warning = Warning(kind: waUnusedConstructor,
        vUnusedConstructor: WarningUnusedConstructor(location: location, name: name, imported: false))
    of ekType:
      result.incl location.start
      warning = Warning(kind: waUnusedType,
        vUnusedType: WarningUnusedType(name: name, imported: false, location: location))
    of ekImportedModule:
      unusedModules.incl info.kind.moduleName
      warning = Warning(kind: waUnusedImportedModule,
        vUnusedImportedModule: WarningUnusedImportedModule(name: name, location: location))
    of ekImportedType:
      unusedImportedItems.add (info.kind.module, Warning(kind: waUnusedType,
        vUnusedType: WarningUnusedType(name: name, imported: true, location: location)))
      continue
    of ekImportedConstructor:
      unusedImportedItems.add (info.kind.module, Warning(kind: waUnusedConstructor,
        vUnusedConstructor: WarningUnusedConstructor(name: name, imported: true, location: location)))
      continue
    of ekImportedValue:
      unusedImportedItems.add (info.kind.module, Warning(kind: waUnusedImportedValue,
        vUnusedImportedValue: WarningUnusedImportedValue(name: name, location: location)))
      continue
    of ekModuleAlias:
      unusedImportedItems.add (info.kind.module, Warning(kind: waUnusedImportedModuleAlias,
        vUnusedImportedModuleAlias: WarningUnusedImportedModuleAlias(
          moduleName: info.kind.module, alias: name, location: location)))
      continue
    problems.warning(warning)

  for (module, warning) in unusedImportedItems:
    if module notin unusedModules:
      problems.warning(warning)

proc typeVariantName*(
    self: Environment, typeModule, typeName: string, variantIndex: int
): Option[string] =
  let typeConstructors =
    if typeModule == self.currentModule:
      self.moduleTypesConstructors
    elif typeModule in self.importableModules:
      self.importableModules[typeModule].typesValueConstructors
    else:
      return none(string)
  if typeName notin typeConstructors:
    return none(string)
  let variants = typeConstructors[typeName].variants
  if variantIndex < variants.len: some(variants[variantIndex].name) else: none(string)

proc matchFunType*(typ: Type, arity: int, environment: Environment): (seq[Type], Type) =
  ## Upstream `match_fun_type` of `type_.rs`: the argument and return types
  ## of a function type of `arity` arguments, turning an unbound variable
  ## into one. Raises `MatchFunTypeFailure`.
  if typ.kind == tpVar:
    let variable = typ.vVar.typ
    case variable.kind
    of tvLink:
      return matchFunType(variable.vLink.typ, arity, environment)
    of tvUnbound:
      var arguments: seq[Type]
      for _ in 0 ..< arity:
        arguments.add environment.newUnboundVar()
      let returns = environment.newUnboundVar()
      variable[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: fnType(arguments, returns)))
      return (arguments, returns)
    of tvGeneric:
      discard

  if typ.kind == tpFn:
    if typ.vFn.arguments.len != arity:
      failWith(MatchFunTypeError(
        kind: mftIncorrectArity,
        vIncorrectArity: MatchFunTypeErrorIncorrectArity(
          expected: typ.vFn.arguments.len,
          given: arity,
          arguments: typ.vFn.arguments,
          returnType: typ.vFn.returns,
        ),
      ))
    return (typ.vFn.arguments, typ.vFn.returns)

  failWith(MatchFunTypeError(kind: mftNotFn, vNotFn: MatchFunTypeErrorNotFn(typ: typ)))

proc namedTypeArguments*(
    self: Type,
    publicity: Publicity,
    package, module, name: string,
    arity: int,
    environment: Environment,
): Option[seq[Type]] =
  ## Upstream `Type::named_type_arguments`: get the args for the type if the
  ## type is a specific `Type::Named`. Returns None if the type is not a
  ## `Type::Named` or is an incorrect `Type:Named`. This function is
  ## currently only used for finding the `List` type.
  case self.kind
  of tpNamed:
    if module == self.vNamed.module and name == self.vNamed.name and
        self.vNamed.arguments.len == arity:
      some(self.vNamed.arguments)
    else:
      none(seq[Type])
  of tpVar:
    let variable = self.vVar.typ
    var arguments: seq[Type]
    case variable.kind
    of tvLink:
      return variable.vLink.typ.namedTypeArguments(publicity, package, module, name, arity, environment)
    of tvUnbound:
      for _ in 0 ..< arity:
        arguments.add environment.newUnboundVar()
    of tvGeneric:
      return none(seq[Type])
    # We are an unbound type variable! So convert us to a type link
    # to the desired type.
    variable[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: Type(
      kind: tpNamed,
      vNamed: TypeNamed(
        name: name,
        package: package,
        module: module,
        arguments: arguments,
        publicity: publicity,
        inferredVariant: none(int),
      ),
    )))
    some(arguments)
  of tpFn, tpTuple:
    none(seq[Type])
