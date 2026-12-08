## port-of: compiler-core/src/type_/hydrator.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/hydrator.rs.

## The Hydrator takes an AST representing a type (i.e. a type annotation
## for a function argument) and returns a Type for that annotation.
##
## If a valid Type cannot be constructed it raises `TypeFailure` (upstream
## returns `Err(Error)`).
##
## It keeps track of any type variables created. This is useful for:
##
## - Determining if a generic type variable should be made into an
##   unbound type variable during type instantiation.
## - Ensuring that the same type is constructed if the programmer
##   uses the same name for a type variable multiple times.
##
## Upstream's `imbl::HashMap`s are `Table`s: a scope is saved by copying
## them, as upstream clones its persistent maps. Upstream's `ScopeResetData`
## is `HydratorScopeResetData` here, because the environment has one too and
## both are used side by side.

import std/[options, sets, tables]
import ../[ast, reference, rust_enum, src_span, typ]
import ../analyse/name
import ./[environment, error]

type
  CreatedTypeVariable* = object
    typ*: Type
    usageCount*: int

  Hydrator* = ref object
    ## A `ref`: upstream lends `&mut Hydrator` to the type checker, which
    ## keeps it in a field.
    createdTypeVariables: Table[string, CreatedTypeVariable]
    rigidTypeNames: Table[uint64, string]
      ## A rigid type is a generic type that was specified as being generic in
      ## an annotation. As such it should never be instantiated into an unbound
      ## variable. This type_id => name map is used for reporting the original
      ## annotated name on error.
    permitNewTypeVariables: bool
    permitHoles: bool

  HydratorScopeResetData* = object
    createdTypeVariables: Table[string, CreatedTypeVariable]
    rigidTypeNames: Table[uint64, string]

func newHydrator*(): Hydrator =
  Hydrator(permitNewTypeVariables: true, permitHoles: false)

func namedTypeVariables*(self: Hydrator): Table[string, CreatedTypeVariable] =
  self.createdTypeVariables

func openNewScope*(self: Hydrator): HydratorScopeResetData =
  HydratorScopeResetData(
    createdTypeVariables: self.createdTypeVariables,
    rigidTypeNames: self.rigidTypeNames,
  )

proc closeScope*(self: Hydrator, data: HydratorScopeResetData) =
  self.createdTypeVariables = data.createdTypeVariables
  self.rigidTypeNames = data.rigidTypeNames

proc disallowNewTypeVariables*(self: Hydrator) =
  self.permitNewTypeVariables = false

proc permitHoles*(self: Hydrator, flag: bool) =
  self.permitHoles = flag

func isRigid*(self: Hydrator, id: uint64): bool =
  ## A rigid type is a generic type that was specified as being generic in
  ## an annotation. As such it should never be instantiated into an unbound
  ## variable.
  id in self.rigidTypeNames

func rigidNames*(self: Hydrator): Table[uint64, string] =
  self.rigidTypeNames

func typeParameterName(index: int): string =
  ## `0 -> "a"`, `25 -> "z"`, `26 -> "aa"`, ...
  const alphabetLength = 26
  const charOffset = 97
  var chars: seq[char]
  var rest = index
  while true:
    let n = rest mod alphabetLength
    rest = rest div alphabetLength
    chars.add char(n + charOffset)
    if rest == 0:
      break
    rest -= 1
  for i in countdown(chars.high, 0):
    result.add chars[i]

func generateParameterNames(arguments: seq[TypeAst]): seq[string] =
  ## Names for the parameters of an unknown type, used to suggest a definition.
  ## Type variables keep their name; other parameters get a generated one.

  # Reserve the type variable names so generated ones don't collide with them.
  var used: HashSet[string]
  for argument in arguments:
    if argument.kind == tyVar:
      used.incl argument.vVar.name

  var next = 0
  for argument in arguments:
    case argument.kind
    of tyVar:
      result.add argument.vVar.name
    of tyConstructor, tyFn, tyTuple, tyHole:
      while true:
        let candidate = typeParameterName(next)
        next += 1
        if not used.containsOrIncl(candidate):
          result.add candidate
          break

func location(ast: TypeAst): SrcSpan =
  ## Upstream `TypeAst::location`.
  case ast.kind
  of tyConstructor: ast.vConstructor.location
  of tyFn: ast.vFn.location
  of tyVar: ast.vVar.location
  of tyTuple: ast.vTuple.location
  of tyHole: ast.vHole.location

proc typeFromAst*(
    self: Hydrator, ast: TypeAst, environment: Environment, problems: var Problems
): Type =
  ## Construct a Type from an AST Type annotation. Raises `TypeFailure`.
  case ast.kind
  of tyConstructor:
    let constructor = ast.vConstructor
    let location = constructor.location
    let arguments = constructor.arguments
    # Hydrate the type argument AST into types
    var argumentTypes: seq[(SrcSpan, Type)]
    for argument in arguments:
      let typ = self.typeFromAst(argument, environment, problems)
      argumentTypes.add (argument.location, typ)

    let module =
      case constructor.name.kind
      of tnUnqualified: none((string, SrcSpan))
      of tnQualified:
        some((constructor.name.vQualified.module, constructor.name.vQualified.moduleLocation))

    # If the constructor has been typed incorrectly with no name,
    # we can't figure out what type it's supposed to be, so it's
    # going to be an error: `wibble.` <- the name is missing!
    var name: string
    var nameLocation: SrcSpan
    case constructor.name.kind
    of tnUnqualified:
      name = constructor.name.vUnqualified.name
      nameLocation = constructor.name.vUnqualified.location
    of tnQualified:
      let qualified = constructor.name.vQualified
      if qualified.name.isNone:
        fail variant(Error, er, QualifiedTypeMissingName,
          location = SrcSpan(start: qualified.moduleLocation.start, stop: qualified.dotLocation))
      (name, nameLocation) = qualified.name.get

    # Look up the constructor
    let typeConstructor =
      try:
        environment.getTypeConstructor(module, name)
      except UnknownTypeConstructorFailure as failure:
        let parameterNames = generateParameterNames(arguments)
        let moduleLocation =
          if module.isSome: some(module.get[1]) else: none(SrcSpan)
        fail convertGetTypeConstructorError(
          failure.error, location, moduleLocation, parameterNames)
    let parameters = typeConstructor.parameters
    let returnType = typeConstructor.typ

    let namedName = returnType.namedTypeName
    if namedName.isSome:
      let (typeModule, typeName) = namedName.get
      let referenceKind =
        if module.isSome:
          ReferenceKind(kind: rkQualified, vQualified: ReferenceKindQualified(
            moduleAlias: module.get[0], moduleLocation: module.get[1]))
        elif name in environment.unqualifiedImportedTypes and
            environment.unqualifiedImportedTypes[name].hasAlias:
          ReferenceKind(kind: rkAlias)
        else:
          ReferenceKind(kind: rkUnqualified)
      environment.references.registerTypeReference(
        typeModule, typeName, name, nameLocation, referenceKind)
    else:
      environment.references.registerTypeReferenceInCallGraph(name)

    case typeConstructor.deprecation.kind
    of dpNotDeprecated: discard
    of dpDeprecated:
      problems.warning variant(Warning, wa, DeprecatedItem,
        location = location,
        message = typeConstructor.deprecation.vDeprecated.message,
        layer = laType)

    # Register the type constructor as being used if it is unqualified.
    # We do not track use of qualified type constructors as they may be
    # used in another module.
    if module.isNone:
      environment.incrementUsage(name)

    # Ensure that the correct number of arguments have been given
    # to the constructor.
    #
    # This is a special case for when a type is being called as a
    # type constructor. For example: `Int()` or `Bool(a, b)`
    if constructor.startParentheses.isSome and parameters.len == 0:
      fail variant(Error, er, TypeUsedAsAConstructor,
        location = SrcSpan(start: constructor.startParentheses.get, stop: location.stop),
        name = name)
    elif arguments.len != parameters.len:
      fail variant(Error, er, IncorrectTypeArity,
        location = location, name = name,
        expected = parameters.len, given = arguments.len)

    # Instantiate the constructor type for this specific usage
    var typeVars: Table[uint64, Type]
    var parameterTypes: seq[Type]
    for typ in parameters:
      parameterTypes.add environment.instantiate(typ, typeVars, self)

    let instantiatedReturn = environment.instantiate(returnType, typeVars, self)

    # Unify argument types with instantiated parameter types so that the correct types
    # are inserted into the return type
    for i, parameter in parameterTypes:
      let (location, argument) = argumentTypes[i]
      let error = unify(parameter, argument)
      if error.isSome:
        fail convertUnifyError(error.get, location)

    instantiatedReturn

  of tyTuple:
    var elements: seq[Type]
    for typ in ast.vTuple.elements:
      elements.add self.typeFromAst(typ, environment, problems)
    tupleType(elements)

  of tyFn:
    var arguments: seq[Type]
    for typ in ast.vFn.arguments:
      arguments.add self.typeFromAst(typ, environment, problems)
    let returns = self.typeFromAst(ast.vFn.returns[], environment, problems)
    fnType(arguments, returns)

  of tyVar:
    let name = ast.vVar.name
    let location = ast.vVar.location
    if name in self.createdTypeVariables:
      self.createdTypeVariables[name].usageCount += 1
      self.createdTypeVariables[name].typ
    elif self.permitNewTypeVariables:
      try:
        checkNameCase(location, name, nmTypeVariable)
      except TypeFailure as failure:
        problems.error(failure.error)
      let t = environment.newGenericVar()
      self.rigidTypeNames[environment.previousUid()] = name
      environment.names.typeVariableInScope(environment.previousUid(), name)
      self.createdTypeVariables[name] = CreatedTypeVariable(typ: t, usageCount: 1)
      t
    else:
      let hint =
        if name in environment.scope:
          UnknownTypeHint(kind: uthValueInScopeWithSameName)
        else:
          var types: seq[string]
          for typeName in environment.moduleTypes.keys:
            types.add typeName
          UnknownTypeHint(kind: uthAlternativeTypes, vAlternativeTypes: types)
      fail variant(Error, er, UnknownType,
        name = name, location = location, hint = hint, parameterNames = @[])

  of tyHole:
    if self.permitHoles:
      environment.newUnboundVar()
    else:
      fail variant(Error, er, UnexpectedTypeHole, location = ast.vHole.location)

proc typeFromOptionAst*(
    self: Hydrator, ast: Option[TypeAst], environment: Environment, problems: var Problems
): Type =
  ## Raises `TypeFailure`.
  if ast.isSome:
    self.typeFromAst(ast.get, environment, problems)
  else:
    environment.newUnboundVar()

proc clearRidgidTypeNames*(self: Hydrator) =
  self.rigidTypeNames.clear()

iterator unusedTypeVariables*(self: Hydrator): string =
  ## All the type variables that were created but never used. Upstream's
  ## order is the hash map's; so is this one, and neither is to be relied on.
  for name, variable in self.createdTypeVariables:
    if variable.usageCount == 0:
      yield name

proc addTypeVariable*(self: Hydrator, name: string, environment: Environment): (bool, Type) =
  ## Create a new type variable with the given name. Upstream returns
  ## `Result<Arc<Type>, Arc<Type>>`, `Err` when the name was taken: here
  ## `(false, t)` is that `Err(t)`, `(true, t)` is `Ok(t)`.
  let t = environment.newGenericVar()
  let v = CreatedTypeVariable(typ: t, usageCount: 0)
  environment.names.typeVariableInScope(environment.previousUid(), name)
  let taken = name in self.createdTypeVariables
  self.createdTypeVariables[name] = v
  (not taken, t)
