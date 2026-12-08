## port-part-of: compiler-core/src/type_.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_.rs.

## The types of the type checker.
##
## Upstream `type_.rs` and `ast.rs` use each other's types. Here this module
## imports `ast` and exports it, and the types that both need are defined on
## the tree's side (decision 0013): `Type`, `TypeVar`, `PatternConstructor`
## and `Deprecation` in `typ/in_tree.nim`, `ValueConstructor` and
## `ValueConstructorVariant` in `ast/constant.nim`, `ModuleValueConstructor`
## in `ast/typed.nim`. So `import typ` gives everything `type_.rs` has.
##
## Ported so far: the functions on `Type` and `TypeVar` (the `is_*`
## questions, `same_as`, `collapse_links`, `generalise`), the record
## accessors, the type and alias constructors, and what upstream implements
## for `ValueConstructorVariant`, `ValueConstructor` and `Deprecation`. The few
## functions of `type_.rs` that the tree's own functions call (`isInt`,
## `fnTypes`, `constructorTypes`...) are in `typ/in_tree_functions.nim`.
## `ModuleInterface` and `References` are in `typ/module_interface.nim`: they
## hold warnings, and `typ/error.nim` cannot be imported here (it imports the
## exhaustiveness checker, which imports this module). `unify_unbound_type`,
## `match_fun_type` and `named_type_arguments`, which need the environment,
## are in `typ/environment.nim`. Still to come, with the build: the main
## function's checks (`get_main_function`, `assert_suitable_main_function`),
## which return the compiler's top-level `Error`.
##
## How this differs from the Rust:
##
## - `Type::list_type` is `listInnerType`: `listType` builds a list type, as
##   upstream's `Type::list` and `type_::list` do.
## - `Type::is_nil` is `isNilType`: a proc `isNil` on a `ref` type replaces
##   the system's, which `std/options` calls on every `Option[Type]`, and
##   crashes on the `nil` that a `none` holds.
## - `set_custom_type_variant` and `generalise_custom_type_variant` take a
##   `var Type`. Upstream calls them through `Arc::make_mut`, which copies a
##   type that is shared before changing it: here they always build a new
##   `Type` and assign it, so whoever else holds the old one still sees it
##   unchanged. A type variable is the exception, as upstream: it lives in a
##   `RefCell` that every holder shares, and changing it changes it for all.
## - `TypeVar::same_as` and `same_as_other_type` are private, as upstream; the
##   private helpers of `ValueConstructorVariant` are exported, because
##   upstream's `type_/environment.rs` can see them and here it is another
##   module.

import std/[hashes, tables]
import ./[ast, rust_debug]
import ./typ/constructors

export ast, constructors

func isDeprecated*(self: Deprecation): bool =
  ## Returns `true` if the deprecation is `Deprecated`.
  self.kind == dpDeprecated

func `==`*(a, b: Deprecation): bool =
  a.kind == b.kind and (a.kind == dpNotDeprecated or a.vDeprecated == b.vDeprecated)

func hash*(self: Deprecation): Hash =
  case self.kind
  of dpNotDeprecated: hash(0)
  of dpDeprecated: hash(self.vDeprecated.message)

# ---------------------------------------------------------------------------
# Type and TypeVar. Each question is asked of a `Type` and, through a link,
# of a `TypeVar`: the two call each other, so the `Type` ones are declared
# first.

func isResultConstructor*(self: Type): bool
func isResult*(self: Type): bool
func resultOkType*(self: Type): Option[Type]
func resultTypes*(self: Type): Option[(Type, Type)]
func isUnbound*(self: Type): bool
func isVariable*(self: Type): bool
func returnType*(self: Type): Option[Type]
func tupleTypes*(self: Type): Option[seq[Type]]
func isFun*(self: Type): bool
func isNilType*(self: Type): bool
func isBitArray*(self: Type): bool
func isUtfCodepoint*(self: Type): bool
func isBool*(self: Type): bool
func isFloat*(self: Type): bool
func isString*(self: Type): bool
func isList*(self: Type): bool
func namedTypeName*(self: Type): Option[(string, string)]
func namedTypeInformation*(self: Type): Option[(string, string, seq[Type])]
func namedTypeNameAndPackage*(self: Type): Option[(string, string, string)]
proc setCustomTypeVariant*(self: var Type, index: int)
proc generaliseCustomTypeVariant*(self: var Type)
func customTypeInferredVariant*(self: Type): Option[int]
func sameAs*(self, other: Type): bool

func isUnbound*(self: TypeVar): bool =
  case self.kind
  of tvUnbound: true
  of tvLink: self.vLink.typ.isUnbound
  of tvGeneric: false

func isVariable*(self: TypeVar): bool =
  case self.kind
  of tvUnbound, tvGeneric: true
  of tvLink: self.vLink.typ.isVariable

func returnType*(self: TypeVar): Option[Type] =
  case self.kind
  of tvLink: self.vLink.typ.returnType
  of tvUnbound, tvGeneric: none(Type)

func tupleTypes*(self: TypeVar): Option[seq[Type]] =
  case self.kind
  of tvLink: self.vLink.typ.tupleTypes
  of tvUnbound, tvGeneric: none(seq[Type])

func customTypeInferredVariant*(self: TypeVar): Option[int] =
  case self.kind
  of tvLink: self.vLink.typ.customTypeInferredVariant
  of tvUnbound, tvGeneric: none(int)

func isResult*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isResult
  of tvUnbound, tvGeneric: false

func isResultConstructor*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isResultConstructor
  of tvUnbound, tvGeneric: false

func isList*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isList
  of tvUnbound, tvGeneric: false

func resultOkType*(self: TypeVar): Option[Type] =
  case self.kind
  of tvLink: self.vLink.typ.resultOkType
  of tvUnbound, tvGeneric: none(Type)

func resultTypes*(self: TypeVar): Option[(Type, Type)] =
  case self.kind
  of tvLink: self.vLink.typ.resultTypes
  of tvUnbound, tvGeneric: none((Type, Type))

func isFun*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isFun
  of tvUnbound, tvGeneric: false

func isNilType*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isNilType
  of tvUnbound, tvGeneric: false

func isBool*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isBool
  of tvUnbound, tvGeneric: false

func isFloat*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isFloat
  of tvUnbound, tvGeneric: false

func isString*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isString
  of tvUnbound, tvGeneric: false

func isBitArray*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isBitArray
  of tvUnbound, tvGeneric: false

func isUtfCodepoint*(self: TypeVar): bool =
  case self.kind
  of tvLink: self.vLink.typ.isUtfCodepoint
  of tvUnbound, tvGeneric: false

func namedTypeName*(self: TypeVar): Option[(string, string)] =
  case self.kind
  of tvLink: self.vLink.typ.namedTypeName
  of tvUnbound, tvGeneric: none((string, string))

func namedTypeNameAndPackage*(self: TypeVar): Option[(string, string, string)] =
  case self.kind
  of tvLink: self.vLink.typ.namedTypeNameAndPackage
  of tvUnbound, tvGeneric: none((string, string, string))

func namedTypeInformation*(self: TypeVar): Option[(string, string, seq[Type])] =
  case self.kind
  of tvLink: self.vLink.typ.namedTypeInformation
  of tvUnbound, tvGeneric: none((string, string, seq[Type]))

proc setCustomTypeVariant*(self: TypeVar, index: int) =
  ## Changes the variable itself, for everyone who holds it (upstream's
  ## `borrow_mut`); the type it links to is copied, not changed.
  case self.kind
  of tvLink: self.vLink.typ.setCustomTypeVariant(index)
  of tvUnbound, tvGeneric: discard

proc generaliseCustomTypeVariant*(self: TypeVar) =
  case self.kind
  of tvLink: self.vLink.typ.generaliseCustomTypeVariant()
  of tvUnbound, tvGeneric: discard

func sameAs(self, other: TypeVar): bool

func sameAsOtherType(self: TypeVar, other: Type): bool =
  case self.kind
  of tvUnbound:
    true
  of tvLink:
    self.vLink.typ.sameAs(other)
  of tvGeneric:
    case other.kind
    of tpNamed, tpFn, tpTuple: false
    of tpVar: self.sameAs(other.vVar.typ)

func sameAs(self, other: TypeVar): bool =
  if self.kind == tvUnbound or other.kind == tvUnbound:
    return true
  case self.kind
  of tvUnbound:
    true # handled above
  of tvLink:
    case other.kind
    of tvLink: self.vLink.typ.sameAs(other.vLink.typ)
    of tvGeneric: other.sameAsOtherType(self.vLink.typ)
    of tvUnbound: true # handled above
  of tvGeneric:
    case other.kind
    of tvGeneric: self.vGeneric.id == other.vGeneric.id
    of tvLink: self.sameAsOtherType(other.vLink.typ)
    of tvUnbound: true # handled above

func isPreludeNamed(self: Type, name: string): bool =
  ## Not upstream: the guard its `is_*` functions repeat.
  name == self.vNamed.name and isPreludeModule(self.vNamed.module)

func isResultConstructor*(self: Type): bool =
  case self.kind
  of tpFn: self.vFn.returns.isResult
  of tpVar: self.vVar.typ.isResultConstructor
  of tpNamed, tpTuple: false

func isResult*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("Result")
  of tpVar: self.vVar.typ.isResult
  of tpFn, tpTuple: false

func isNamed*(self: Type): bool =
  case self.kind
  of tpNamed: true
  of tpVar, tpFn, tpTuple: false

func resultOkType*(self: Type): Option[Type] =
  case self.kind
  of tpNamed:
    if self.isPreludeNamed("Result") and self.vNamed.arguments.len > 0:
      some(self.vNamed.arguments[0])
    else:
      none(Type)
  of tpVar: self.vVar.typ.resultOkType
  of tpTuple, tpFn: none(Type)

func resultTypes*(self: Type): Option[(Type, Type)] =
  case self.kind
  of tpNamed:
    if self.isPreludeNamed("Result") and self.vNamed.arguments.len >= 2:
      some((self.vNamed.arguments[0], self.vNamed.arguments[1]))
    else:
      none((Type, Type))
  of tpVar: self.vVar.typ.resultTypes
  of tpTuple, tpFn: none((Type, Type))

func isUnbound*(self: Type): bool =
  case self.kind
  of tpVar: self.vVar.typ.isUnbound
  of tpNamed, tpFn, tpTuple: false

func isVariable*(self: Type): bool =
  case self.kind
  of tpVar: self.vVar.typ.isVariable
  of tpNamed, tpFn, tpTuple: false

func returnType*(self: Type): Option[Type] =
  case self.kind
  of tpFn: some(self.vFn.returns)
  of tpVar: self.vVar.typ.returnType
  of tpNamed, tpTuple: none(Type)

func tupleTypes*(self: Type): Option[seq[Type]] =
  ## Gets the types inside of a tuple. Returns `None` if the type is not a tuple.
  case self.kind
  of tpTuple: some(self.vTuple.elements)
  of tpVar: self.vVar.typ.tupleTypes
  of tpNamed, tpFn: none(seq[Type])

func listInnerType*(self: Type): Option[Type] =
  ## If the type is a Gleam's prelude's List this will return its wrapped
  ## type. Upstream `Type::list_type`.
  ##
  ## Unlike `isList` this does not follow links, and it asks for the prelude's
  ## package and a public type too, as upstream.
  case self.kind
  of tpNamed:
    let named = self.vNamed
    if named.publicity.kind == pbPublic and named.package == PRELUDE_PACKAGE_NAME and
        named.module == PRELUDE_MODULE_NAME and named.name == LIST:
      if named.arguments.len == 1: some(named.arguments[0]) else: none(Type)
    else:
      none(Type)
  of tpFn, tpVar, tpTuple:
    none(Type)

func isFun*(self: Type): bool =
  ## Private upstream; `typ/error.nim` needs it.
  case self.kind
  of tpFn: true
  of tpVar: self.vVar.typ.isFun
  of tpNamed, tpTuple: false

func isNilType*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("Nil")
  of tpVar: self.vVar.typ.isNilType
  of tpFn, tpTuple: false

func isBitArray*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("BitArray")
  of tpVar: self.vVar.typ.isBitArray
  of tpFn, tpTuple: false

func isUtfCodepoint*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("UtfCodepoint")
  of tpVar: self.vVar.typ.isUtfCodepoint
  of tpFn, tpTuple: false

func isBool*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("Bool")
  of tpVar: self.vVar.typ.isBool
  of tpFn, tpTuple: false

func isFloat*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("Float")
  of tpVar: self.vVar.typ.isFloat
  of tpFn, tpTuple: false

func isString*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("String")
  of tpVar: self.vVar.typ.isString
  of tpFn, tpTuple: false

func isList*(self: Type): bool =
  case self.kind
  of tpNamed: self.isPreludeNamed("List")
  of tpVar: self.vVar.typ.isList
  of tpFn, tpTuple: false

func namedTypeName*(self: Type): Option[(string, string)] =
  case self.kind
  of tpNamed: some((self.vNamed.module, self.vNamed.name))
  of tpVar: self.vVar.typ.namedTypeName
  of tpFn, tpTuple: none((string, string))

func namedTypeInformation*(self: Type): Option[(string, string, seq[Type])] =
  case self.kind
  of tpNamed: some((self.vNamed.module, self.vNamed.name, self.vNamed.arguments))
  of tpVar: self.vVar.typ.namedTypeInformation
  of tpFn, tpTuple: none((string, string, seq[Type]))

func namedTypeNameAndPackage*(self: Type): Option[(string, string, string)] =
  case self.kind
  of tpNamed: some((self.vNamed.package, self.vNamed.module, self.vNamed.name))
  of tpVar: self.vVar.typ.namedTypeNameAndPackage
  of tpFn, tpTuple: none((string, string, string))

proc setCustomTypeVariant*(self: var Type, index: int) =
  ## Assigns a new `Type` to `self` (see the notes at the top).
  case self.kind
  of tpNamed:
    var named = self.vNamed
    named.inferredVariant = some(index)
    self = Type(kind: tpNamed, vNamed: named)
  of tpVar:
    self.vVar.typ.setCustomTypeVariant(index)
  of tpFn, tpTuple:
    discard

proc generaliseCustomTypeVariant*(self: var Type) =
  ## Assigns a new `Type` to `self` (see the notes at the top).
  case self.kind
  of tpNamed:
    var named = self.vNamed
    named.inferredVariant = none(int)
    self = Type(kind: tpNamed, vNamed: named)
  of tpVar:
    self.vVar.typ.generaliseCustomTypeVariant()
  of tpTuple:
    var elements = self.vTuple.elements
    for element in elements.mitems:
      element.generaliseCustomTypeVariant()
    self = Type(kind: tpTuple, vTuple: TypeTuple(elements: elements))
  of tpFn:
    var arguments = self.vFn.arguments
    for argument in arguments.mitems:
      argument.generaliseCustomTypeVariant()
    var returns = self.vFn.returns
    returns.generaliseCustomTypeVariant()
    self = Type(kind: tpFn, vFn: TypeFn(arguments: arguments, returns: returns))

func customTypeInferredVariant*(self: Type): Option[int] =
  case self.kind
  of tpNamed: self.vNamed.inferredVariant
  of tpVar: self.vVar.typ.customTypeInferredVariant
  of tpFn, tpTuple: none(int)

func findPrivateType*(self: Type): Option[Type] =
  case self.kind
  of tpNamed:
    if self.vNamed.publicity.kind == pbPrivate:
      return some(self)
    for typ in self.vNamed.arguments:
      let found = typ.findPrivateType
      if found.isSome: return found
    none(Type)
  of tpTuple:
    for typ in self.vTuple.elements:
      let found = typ.findPrivateType
      if found.isSome: return found
    none(Type)
  of tpFn:
    let found = self.vFn.returns.findPrivateType
    if found.isSome: return found
    for typ in self.vFn.arguments:
      let found = typ.findPrivateType
      if found.isSome: return found
    none(Type)
  of tpVar:
    let variable = self.vVar.typ
    case variable.kind
    of tvUnbound: none(Type)
    of tvGeneric: none(Type)
    of tvLink: variable.vLink.typ.findPrivateType

func findInternalType*(self: Type): Option[Type] =
  case self.kind
  of tpNamed:
    if self.vNamed.publicity.isInternal:
      return some(self)
    for typ in self.vNamed.arguments:
      let found = typ.findInternalType
      if found.isSome: return found
    none(Type)
  of tpTuple:
    for typ in self.vTuple.elements:
      let found = typ.findInternalType
      if found.isSome: return found
    none(Type)
  of tpFn:
    let found = self.vFn.returns.findInternalType
    if found.isSome: return found
    for typ in self.vFn.arguments:
      let found = typ.findInternalType
      if found.isSome: return found
    none(Type)
  of tpVar:
    let variable = self.vVar.typ
    case variable.kind
    of tvUnbound, tvGeneric: none(Type)
    of tvLink: variable.vLink.typ.findInternalType

func fnArity*(self: Type): Option[int] =
  ## Does not follow links, as upstream.
  case self.kind
  of tpFn: some(self.vFn.arguments.len)
  of tpNamed, tpVar, tpTuple: none(int)

func namedTypePublicity*(self: Type): Option[Publicity] =
  ## If the type is named, return its publicity.
  case self.kind
  of tpNamed: some(self.vNamed.publicity)
  of tpFn, tpVar, tpTuple: none(Publicity)

func allSameAs(ones, others: seq[Type]): bool =
  ## Not upstream: `one.len == other.len && zip(..).all(same_as)`.
  if ones.len != others.len:
    return false
  for i in 0 ..< ones.len:
    if not ones[i].sameAs(others[i]):
      return false
  true

func sameAs*(self, other: Type): bool =
  ## Returns `true` is the two types are the same. This differs from the
  ## standard `Eq` implementation as it also follows all links to check if
  ## two types are really the same.
  case self.kind
  of tpVar:
    self.vVar.typ.sameAsOtherType(other)
  of tpNamed:
    case other.kind
    of tpFn, tpTuple:
      false
    of tpVar:
      other.vVar.typ.sameAsOtherType(self)
    of tpNamed:
      # When comparing two types we don't care about the inferred variant:
      # `True` has the same type as `False`, even if the inferred variants
      # differ.
      let (one, two) = (self.vNamed, other.vNamed)
      one.publicity == two.publicity and one.package == two.package and
        one.module == two.module and one.name == two.name and
        allSameAs(one.arguments, two.arguments)
  of tpFn:
    case other.kind
    of tpNamed, tpTuple:
      false
    of tpVar:
      other.vVar.typ.sameAsOtherType(self)
    of tpFn:
      allSameAs(self.vFn.arguments, other.vFn.arguments) and
        self.vFn.returns.sameAs(other.vFn.returns)
  of tpTuple:
    case other.kind
    of tpFn, tpNamed:
      false
    of tpVar:
      other.vVar.typ.sameAsOtherType(self)
    of tpTuple:
      allSameAs(self.vTuple.elements, other.vTuple.elements)

func equals*(a, b: TypeVar): bool

func equals*(a, b: Type): bool =
  ## Upstream's derived `PartialEq` on `Type` (`t1 == t2`): the two types are
  ## made the same way, inferred variants and publicity included, and their
  ## variables hold equal things. Not Nim's `==`, which on a `ref` asks
  ## whether two values are one object. Unlike `sameAs`, a link is not the
  ## type it links to.
  if a.kind != b.kind:
    return false
  case a.kind
  of tpNamed:
    template x: untyped = a.vNamed  # no copy
    template y: untyped = b.vNamed
    if not (x.publicity == y.publicity and x.package == y.package and
        x.module == y.module and x.name == y.name and
        x.arguments.len == y.arguments.len and x.inferredVariant == y.inferredVariant):
      return false
    for i in 0 ..< x.arguments.len:
      if not x.arguments[i].equals(y.arguments[i]):
        return false
    true
  of tpFn:
    if a.vFn.arguments.len != b.vFn.arguments.len:
      return false
    for i in 0 ..< a.vFn.arguments.len:
      if not a.vFn.arguments[i].equals(b.vFn.arguments[i]):
        return false
    a.vFn.returns.equals(b.vFn.returns)
  of tpVar:
    a.vVar.typ.equals(b.vVar.typ)
  of tpTuple:
    if a.vTuple.elements.len != b.vTuple.elements.len:
      return false
    for i in 0 ..< a.vTuple.elements.len:
      if not a.vTuple.elements[i].equals(b.vTuple.elements[i]):
        return false
    true

func equals*(a, b: TypeVar): bool =
  ## Upstream compares the `RefCell`s by what they hold.
  if a.kind != b.kind:
    return false
  case a.kind
  of tvUnbound: a.vUnbound.id == b.vUnbound.id
  of tvGeneric: a.vGeneric.id == b.vGeneric.id
  of tvLink: a.vLink.typ.equals(b.vLink.typ)

func collapseLinks*(t: Type): Type =
  if t.kind == tpVar and t.vVar.typ.kind == tvLink:
    return collapseLinks(t.vVar.typ.vLink.typ)
  t

func generalise*(t: Type): Type =
  case t.kind
  of tpVar:
    let variable = t.vVar.typ
    case variable.kind
    of tvUnbound: genericVar(variable.vUnbound.id)
    of tvLink: generalise(variable.vLink.typ)
    of tvGeneric: Type(kind: tpVar, vVar: TypeVarFields(typ: variable))
  of tpNamed:
    var arguments: seq[Type]
    for typ in t.vNamed.arguments:
      arguments.add generalise(typ)
    var named = t.vNamed
    named.arguments = arguments
    named.inferredVariant = none(int)
    Type(kind: tpNamed, vNamed: named)
  of tpFn:
    var arguments: seq[Type]
    for typ in t.vFn.arguments:
      arguments.add generalise(typ)
    fnType(arguments, generalise(t.vFn.returns))
  of tpTuple:
    var elements: seq[Type]
    for typ in t.vTuple.elements:
      elements.add generalise(typ)
    tupleType(elements)

# ---------------------------------------------------------------------------
# Record accessors, type constructors, aliases.

type
  RecordAccessor* = object
    index*: uint64 # TODO: smaller int. Doesn't need to be this big
    label*: string
    typ*: Type
    documentation*: Option[string]

  AccessorsMap* = object
    publicity*: Publicity
    typ*: Type
    sharedAccessors*: Table[string, RecordAccessor]
    variantSpecificAccessors*: seq[Table[string, RecordAccessor]]
    variantPositionalAccessors*: seq[seq[Type]]

  TypeConstructor* = object
    publicity*: Publicity
    origin*: SrcSpan
    module*: string
    parameters*: seq[Type]
    typ*: Type
    deprecation*: Deprecation
    documentation*: Option[string]

  TypeAliasConstructor* = object
    publicity*: Publicity
    module*: string
    typ*: Type
    arity*: int
    deprecation*: Deprecation
    documentation*: Option[string]
    origin*: SrcSpan
    parameters*: seq[Type]

  ValueUsageKind* = enum
    vuCall ## Used as `function(..)`, `Record(..)`, `left |> right` or `left |> right(..)`
    vuOther ## Used as `variable`

  ValueUsageCall* = object of StructVariant
    arity*: int

  ValueUsage* = object
    ## This is used to know when a value is used as a call or not.
    case kind*: ValueUsageKind
    of vuCall: vCall*: ValueUsageCall
    of vuOther: discard

func accessorsForVariant*(
    self: AccessorsMap, inferredVariant: Option[int]
): lent Table[string, RecordAccessor] =
  # `lent`: upstream returns a reference, a copy would copy every accessor.
  if inferredVariant.isSome and inferredVariant.get < self.variantSpecificAccessors.len:
    return self.variantSpecificAccessors[inferredVariant.get]
  return self.sharedAccessors

func positionalAccessors*(self: AccessorsMap, inferredVariant: int): Option[seq[Type]] =
  if inferredVariant < self.variantPositionalAccessors.len:
    some(self.variantPositionalAccessors[inferredVariant])
  else:
    none(seq[Type])

func withLocation*(self: TypeConstructor, location: SrcSpan): TypeConstructor =
  result = self
  result.origin = location

# ---------------------------------------------------------------------------
# ValueConstructorVariant and ValueConstructor.

func toModuleValueConstructor*(
    self: ValueConstructorVariant, typ: Type, moduleName, functionName: string
): ModuleValueConstructor =
  case self.kind
  of vcRecord:
    let r = self.vRecord
    ModuleValueConstructor(
      kind: mvRecord,
      vRecord: ModuleValueConstructorRecord(
        name: r.name,
        variantIndex: r.variantIndex,
        fieldMap: r.fieldMap,
        arity: r.arity,
        typ: typ,
        location: r.location,
        documentation: r.documentation,
      ),
    )
  of vcModuleConstant:
    let c = self.vModuleConstant
    ModuleValueConstructor(
      kind: mvConstant,
      vConstant: ModuleValueConstructorConstant(
        literal: c.literal, location: c.location, documentation: c.documentation
      ),
    )
  of vcLocalVariable:
    ModuleValueConstructor(
      kind: mvFn,
      vFn: ModuleValueConstructorFn(
        name: functionName,
        module: moduleName,
        externalErlang: none((string, string)),
        externalJavascript: none((string, string)),
        documentation: none(string),
        location: self.vLocalVariable.location,
        fieldMap: none(FieldMap),
        purity: puImpure,
      ),
    )
  of vcModuleFn:
    let f = self.vModuleFn
    ModuleValueConstructor(
      kind: mvFn,
      vFn: ModuleValueConstructorFn(
        name: f.name,
        module: f.module,
        documentation: f.documentation,
        externalErlang: f.externalErlang,
        externalJavascript: f.externalJavascript,
        location: f.location,
        fieldMap: f.fieldMap,
        purity: f.purity,
      ),
    )

func definitionLocation*(self: ValueConstructorVariant): SrcSpan =
  case self.kind
  of vcLocalVariable: self.vLocalVariable.location
  of vcModuleConstant: self.vModuleConstant.location
  of vcModuleFn: self.vModuleFn.location
  of vcRecord: self.vRecord.location

func isLocalVariable*(self: ValueConstructorVariant): bool =
  ## Returns `true` if the variant is `LocalVariable`.
  self.kind == vcLocalVariable

func isGeneratedVariable*(self: ValueConstructorVariant): bool =
  ## Returns `true` if the variant is a local variable generated by the compiler.
  case self.kind
  of vcLocalVariable: self.vLocalVariable.origin.syntax.kind == vsGenerated
  of vcModuleConstant, vcModuleFn, vcRecord: false

func isModuleFn*(self: ValueConstructorVariant): bool =
  ## Returns `true` if the value constructor variant is `ModuleFn`.
  self.kind == vcModuleFn

func implementations*(self: ValueConstructorVariant): Implementations =
  case self.kind
  of vcRecord, vcLocalVariable:
    Implementations(
      gleam: true,
      canRunOnErlang: true,
      canRunOnJavascript: true,
      usesJavascriptExternals: false,
      usesErlangExternals: false,
    )
  of vcModuleFn: self.vModuleFn.implementations
  of vcModuleConstant: self.vModuleConstant.implementations

func recordFieldMap*(self: ValueConstructorVariant): Option[FieldMap] =
  case self.kind
  of vcLocalVariable, vcModuleConstant, vcModuleFn: none(FieldMap)
  of vcRecord: self.vRecord.fieldMap

func isRecordConstructorFunction*(self: ValueConstructorVariant): bool =
  case self.kind
  of vcLocalVariable, vcModuleFn, vcModuleConstant: false
  # If it has an arity of zero then it can't be used as a function!
  of vcRecord: self.vRecord.arity > 0

func localVariable*(location: SrcSpan, origin: VariableOrigin, typ: Type): ValueConstructor =
  ## Upstream `ValueConstructor::local_variable`.
  ValueConstructor(
    publicity: Publicity(kind: pbPrivate),
    deprecation: Deprecation(kind: dpNotDeprecated),
    variant: ValueConstructorVariant(
      kind: vcLocalVariable,
      vLocalVariable: ValueConstructorVariantLocalVariable(location: location, origin: origin),
    ),
    typ: typ,
  )

func isLocalVariable*(self: ValueConstructor): bool =
  self.variant.isLocalVariable

proc rustDebugHook*(x: TypeVar, indent: string, into: var string) =
  ## `{:#?}` of upstream's `Arc<RefCell<TypeVar>>`: the `Arc` prints nothing,
  ## the `RefCell` prints its value.
  into.add "RefCell {\n" & indent & "    value: "
  debugFmt(x[], indent & "    ", into)
  into.add ",\n" & indent & "}"
