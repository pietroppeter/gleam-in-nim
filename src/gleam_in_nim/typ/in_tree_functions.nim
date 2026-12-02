## port-part-of: compiler-core/src/type_.rs
## (the functions of `type_.rs` that the functions of the syntax tree call)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_.rs.

## What upstream implements in `type_.rs` (and, for `Inferred`, in
## `analyse.rs`) for the types that live in the tree, as far as the tree's own
## functions need it. Included by `ast.nim` (decision 0013); the rest of
## `type_.rs` comes with the `types` step.

func isInt*(self: Type): bool

func isInt*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isInt
  of tvUnbound, tvGeneric: false

func isInt*(self: Type): bool =
  case self.kind
  of tpNamed:
    "Int" == self.vNamed.name and isPreludeModule(self.vNamed.module)
  of tpVar:
    self.vVar.typ.isInt
  of tpFn, tpTuple:
    false

template preludeTypePredicate(predicate: untyped, typeName: string) =
  ## `is_float`, `is_string` and friends of `Type` and `TypeVar`: the same
  ## shape as `isInt`, for another type of the prelude.
  func predicate*(self: Type): bool

  func predicate*(self: TypeVar): bool =
    case self.kind
    of tvLink: self.vLink.typ.predicate
    of tvUnbound, tvGeneric: false

  func predicate*(self: Type): bool =
    case self.kind
    of tpNamed:
      typeName == self.vNamed.name and isPreludeModule(self.vNamed.module)
    of tpVar:
      self.vVar.typ.predicate
    of tpFn, tpTuple:
      false

preludeTypePredicate(isFloat, "Float")
preludeTypePredicate(isString, "String")
preludeTypePredicate(isBitArray, "BitArray")
preludeTypePredicate(isUtfCodepoint, "UtfCodepoint")

func namedTypeName*(self: Type): Option[(string, string)]

func namedTypeName*(self: TypeVar): Option[(string, string)] =
  case self.kind
  of tvLink: self.vLink.typ.namedTypeName
  of tvUnbound, tvGeneric: none((string, string))

func namedTypeName*(self: Type): Option[(string, string)] =
  ## The module and name of a named type.
  case self.kind
  of tpNamed: some((self.vNamed.module, self.vNamed.name))
  of tpVar: self.vVar.typ.namedTypeName
  of tpFn, tpTuple: none((string, string))

func namedTypePublicity*(self: Type): Option[Publicity] =
  ## Unlike `namedTypeName`, upstream does not follow a type variable here.
  case self.kind
  of tpNamed: some(self.vNamed.publicity)
  of tpFn, tpVar, tpTuple: none(Publicity)

func isRecord*(self: ValueConstructorVariant): bool =
  ## Returns `true` if the variant is `Record`.
  self.kind == vcRecord

func location*(self: ModuleValueConstructor): SrcSpan =
  case self.kind
  of mvFn: self.vFn.location
  of mvRecord: self.vRecord.location
  of mvConstant: self.vConstant.location

func getDocumentation*(self: ModuleValueConstructor): Option[string] =
  case self.kind
  of mvRecord: self.vRecord.documentation
  of mvFn: self.vFn.documentation
  of mvConstant: self.vConstant.documentation

func calledFunctionPurity*(self: ModuleValueConstructor): Purity =
  ## Returns the purity of this value constructor if it is called as a function.
  ## Referencing a module value by itself is always pure, but calling is as a
  ## function might not be.
  case self.kind
  of mvConstant:
    # If we call a module constant or local variable as a function, we
    # no longer have enough information to determine its purity. For
    # example:
    #
    # ```gleam
    # const function1 = io.println
    # const function2 = function.identity
    #
    # pub fn main() {
    #   function1("Hello")
    #   function2("Hello")
    # }
    # ```
    #
    # At this point, we don't have any information about the purity of
    # the `function1` and `function2` functions, and must return
    # `Purity::Unknown`. See the documentation for the `Purity` type
    # for more information on why this is the case.
    puUnknown
  of mvRecord:
    # Constructing records is always pure
    puPure
  of mvFn:
    self.vFn.purity

func definitionLocation*(self: PatternConstructor): Option[DefinitionLocation] =
  some(DefinitionLocation(module: some(self.module), span: self.location))

func getDocumentation*(self: PatternConstructor): Option[string] =
  self.documentation

func definitionLocation*(self: Inferred[PatternConstructor]): Option[DefinitionLocation] =
  ## Upstream in `analyse.rs`.
  case self.kind
  of inKnown: self.vKnown.definitionLocation
  of inUnknown: none(DefinitionLocation)

func getDocumentation*(self: Inferred[PatternConstructor]): Option[string] =
  ## Upstream in `analyse.rs`.
  case self.kind
  of inKnown: self.vKnown.getDocumentation
  of inUnknown: none(string)

func fieldMap*(self: Inferred[PatternConstructor]): Option[FieldMap] =
  ## Upstream in `analyse.rs`.
  case self.kind
  of inKnown: self.vKnown.fieldMap
  of inUnknown: none(FieldMap)

func definitionLocation*(self: ValueConstructor): DefinitionLocation =
  case self.variant.kind
  of vcRecord:
    DefinitionLocation(
      module: some(self.variant.vRecord.module), span: self.variant.vRecord.location
    )
  of vcModuleConstant:
    DefinitionLocation(
      module: some(self.variant.vModuleConstant.module),
      span: self.variant.vModuleConstant.location,
    )
  of vcModuleFn:
    DefinitionLocation(
      module: some(self.variant.vModuleFn.module), span: self.variant.vModuleFn.location
    )
  of vcLocalVariable:
    DefinitionLocation(module: none(string), span: self.variant.vLocalVariable.location)

func getDocumentation*(self: ValueConstructor): Option[string] =
  case self.variant.kind
  of vcLocalVariable:
    some("A locally defined variable.")
  of vcModuleFn:
    self.variant.vModuleFn.documentation
  of vcRecord:
    self.variant.vRecord.documentation
  of vcModuleConstant:
    self.variant.vModuleConstant.documentation

func calledFunctionPurity*(self: ValueConstructor): Purity =
  ## Returns the purity of this value constructor if it is called as a function.
  ## Referencing a value constructor by itself is always pure, but calling is as a
  ## function might not be.
  case self.variant.kind
  of vcLocalVariable, vcModuleConstant:
    # See `calledFunctionPurity` of `ModuleValueConstructor`, above: once a
    # constant or a variable is called, nothing is known about its purity.
    puUnknown
  of vcRecord:
    # Constructing records is always pure
    puPure
  of vcModuleFn:
    self.variant.vModuleFn.purity

func fieldMap*(self: ValueConstructor): Option[FieldMap] =
  case self.variant.kind
  of vcModuleFn: self.variant.vModuleFn.fieldMap
  of vcRecord: self.variant.vRecord.fieldMap
  of vcLocalVariable, vcModuleConstant: none(FieldMap)

func fnTypes*(self: Type): Option[(seq[Type], Type)]

func fnTypes*(self: TypeVar): Option[(seq[Type], Type)] =
  case self.kind
  of tvLink: self.vLink.typ.fnTypes
  of tvUnbound, tvGeneric: none((seq[Type], Type))

func fnTypes*(self: Type): Option[(seq[Type], Type)] =
  case self.kind
  of tpFn: some((self.vFn.arguments, self.vFn.returns))
  of tpVar: self.vVar.typ.fnTypes
  of tpNamed, tpTuple: none((seq[Type], Type))

func constructorTypes*(self: Type): Option[seq[Type]]

func constructorTypes*(self: TypeVar): Option[seq[Type]] =
  case self.kind
  of tvLink: self.vLink.typ.constructorTypes
  of tvUnbound, tvGeneric: none(seq[Type])

func constructorTypes*(self: Type): Option[seq[Type]] =
  ## Gets the argument types for a type constructor. Returns `None` if the type
  ## does not lead to a type constructor.
  case self.kind
  of tpNamed: some(self.vNamed.arguments)
  of tpVar: self.vVar.typ.constructorTypes
  of tpFn, tpTuple: none(seq[Type])
