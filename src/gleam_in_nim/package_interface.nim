## port-of: compiler-core/src/package_interface.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/package_interface.rs.

## The public interface of a package, as the JSON that
## `gleam export package-interface` writes.
##
## Upstream derives the JSON with serde (`#[derive(Serialize)]`, kebab-case
## names, maps through `io::ordered_map`) and prints it with
## `serde_json::to_string_pretty`. Here each interface type has a `toJson`
## that writes the same fields in the same order, and `Json` prints them as
## serde_json's pretty printer does: two spaces, `"key": value`, `[]` and `{}`
## when empty, keys of a map in byte order (a `BTreeMap`).
##
## Upstream's `build::Package` (a config, its compiled modules and the names of
## its cached ones) has no type of its own in the port yet: `fromPackage` takes
## its three fields.

import std/[algorithm, options, strutils, tables]
import ./[analyse, ast, typ]
import ./build/module, ./config
import ./hexpm/version
import ./typ/[constructors, fields, module_interface]

# -- A small JSON tree, printed as serde_json prints it ------------------------

type
  JsonKind = enum
    jNull, jBool, jInt, jString, jArray, jObject

  Json = ref object
    case kind: JsonKind
    of jNull: discard
    of jBool: b: bool
    of jInt: i: uint64
    of jString: s: string
    of jArray: items: seq[Json]
    of jObject: fields: seq[(string, Json)] ## in the order they are printed

func jnull(): Json = Json(kind: jNull)
func jbool(b: bool): Json = Json(kind: jBool, b: b)
func jint(i: uint64): Json = Json(kind: jInt, i: i)
func jint(i: int): Json = Json(kind: jInt, i: uint64(i))
func jstr(s: string): Json = Json(kind: jString, s: s)
func jarr(items: seq[Json]): Json = Json(kind: jArray, items: items)
func jobj(fields: varargs[(string, Json)]): Json = Json(kind: jObject, fields: @fields)

func jopt(s: Option[string]): Json =
  if s.isSome: jstr(s.get) else: jnull()

func escapeJsonString(s: string, output: var string) =
  ## serde_json's `format_escaped_str`: `"` and `\`, the short escapes of
  ## `\b \t \n \f \r`, any other control character below 0x20 as `\u00xx`;
  ## every other byte, UTF-8 included, as it is.
  const hex = "0123456789abcdef"
  output.add '"'
  for c in s:
    case c
    of '"': output.add "\\\""
    of '\\': output.add "\\\\"
    of '\b': output.add "\\b"
    of '\t': output.add "\\t"
    of '\n': output.add "\\n"
    of '\f': output.add "\\f"
    of '\r': output.add "\\r"
    of '\0' .. '\7', '\11', '\14' .. '\31':
      output.add "\\u00"
      output.add hex[ord(c) shr 4]
      output.add hex[ord(c) and 0xf]
    else: output.add c
  output.add '"'

proc writePretty(json: Json, indent: int, output: var string) =
  case json.kind
  of jNull: output.add "null"
  of jBool: output.add(if json.b: "true" else: "false")
  of jInt: output.add $json.i
  of jString: escapeJsonString(json.s, output)
  of jArray:
    if json.items.len == 0:
      output.add "[]"
      return
    output.add "[\n"
    for i, item in json.items:
      if i > 0: output.add ",\n"
      output.add spaces(indent + 2)
      writePretty(item, indent + 2, output)
    output.add "\n" & spaces(indent) & "]"
  of jObject:
    if json.fields.len == 0:
      output.add "{}"
      return
    output.add "{\n"
    for i, (key, value) in json.fields:
      if i > 0: output.add ",\n"
      output.add spaces(indent + 2)
      escapeJsonString(key, output)
      output.add ": "
      writePretty(value, indent + 2, output)
    output.add "\n" & spaces(indent) & "}"

func toPrettyString(json: Json): string =
  ## `serde_json::to_string_pretty`
  writePretty(json, 0, result)

proc orderedMap[V](map: Table[string, V], toJson: proc(v: V): Json): Json =
  ## Upstream's `io::ordered_map`: a `HashMap` serialised through a `BTreeMap`,
  ## so its keys come out in byte order.
  var keys: seq[string]
  for key in map.keys: keys.add key
  keys.sort(system.cmp[string])
  result = Json(kind: jObject)
  for key in keys:
    result.fields.add (key, toJson(map[key]))

# -- The interface -------------------------------------------------------------

type
  TypeInterfaceKind* = enum
    tiTuple ## A tuple type like `#(Int, Float)`.
    tiFn ## A function type like `fn(Int, String) -> String`.
    tiVariable
      ## A type variable.
      ## ```gleam
      ## pub fn wibble(value: a) -> a {}
      ## //                   ^ This is a type variable.
      ## ```
    tiNamed
      ## A custom named type.
      ## ```gleam
      ## let value: Bool = True
      ##            ^^^^ This is a named type.
      ## ```
      ##
      ## All prelude types - like Bool, String, etc. - are named types as well.
      ## In that case their package is an empty string `""` and their module
      ## name is the string `"gleam"`.

  TypeInterfaceTuple* = object of StructVariant
    elements*: seq[TypeInterface] ## The types composing the tuple.

  TypeInterfaceFn* = object of StructVariant
    parameters*: seq[TypeInterface]
    returns*: ref TypeInterface

  TypeInterfaceVariable* = object of StructVariant
    id*: uint64

  TypeInterfaceNamed* = object of StructVariant
    name*: string
    package*: string ## The package the type is defined in.
    module*: string ## The module the type is defined in.
    parameters*: seq[TypeInterface]
      ## The type parameters that might be needed to define a named type.
      ## ```gleam
      ## let result: Result(Int, e) = Ok(1)
      ## //                 ^^^^^^ The `Result` named type has 2 parameters.
      ## //                        In this case it's the Int type and a type
      ## //                        variable.
      ## ```

  TypeInterface* = object
    case kind*: TypeInterfaceKind
    of tiTuple: vTuple*: TypeInterfaceTuple
    of tiFn: vFn*: TypeInterfaceFn
    of tiVariable: vVariable*: TypeInterfaceVariable
    of tiNamed: vNamed*: TypeInterfaceNamed

  ParameterInterface* = object
    label*: Option[string]
      ## If the parameter is labelled this will hold the label's name.
      ## ```gleam
      ## pub fn repeat(times n: Int) -> List(Int)
      ## //            ^^^^^ This is the parameter's label.
      ## ```
    typ*: TypeInterface
      ## The parameter's type.
      ## ```gleam
      ## pub fn repeat(times n: Int) -> List(Int)
      ## //                     ^^^ This is the parameter's type.
      ## ```

  DeprecationInterface* = object
    message*: string ## The reason for the deprecation.

  ImplementationsInterface* = object
    ## Informations about how a value is implemented. (Upstream documents each
    ## field at length, with examples: see `package_interface.rs`.)
    gleam*: bool
      ## Set to `true` if the const/function has a pure Gleam implementation
      ## (that is, it never uses external code).
    usesErlangExternals*: bool
      ## Set to `true` if the const/function is defined using Erlang external
      ## code.
    usesJavascriptExternals*: bool
      ## Set to `true` if the const/function is defined using JavaScript
      ## external code.
    canRunOnErlang*: bool
      ## Whether the function can be called on the Erlang target, either due to a
      ## pure Gleam implementation or an implementation that uses some Erlang
      ## externals.
    canRunOnJavascript*: bool
      ## Whether the function can be called on the JavaScript target, either due
      ## to a pure Gleam implementation or an implementation that uses some
      ## JavaScript externals.

  FunctionInterface* = object
    ## A module's function. This differs from a simple `Fn` type as its arguments
    ## can be labelled.
    documentation*: Option[string]
    deprecation*: Option[DeprecationInterface]
    implementations*: ImplementationsInterface
    parameters*: seq[ParameterInterface]
    returns*: TypeInterface

  ConstantInterface* = object
    documentation*: Option[string]
    deprecation*: Option[DeprecationInterface]
    implementations*: ImplementationsInterface
    typ*: TypeInterface ## The constant's type.

  TypeAliasInterface* = object
    documentation*: Option[string]
    deprecation*: Option[DeprecationInterface]
    parameters*: int ## The number of type variables in the type alias definition.
    alias*: TypeInterface ## The aliased type.

  TypeConstructorInterface* = object
    documentation*: Option[string]
    name*: string ## The name of the type constructor.
    parameters*: seq[ParameterInterface] ## A list of the parameters needed by the constructor.
    deprecation*: Option[DeprecationInterface]

  TypeDefinitionInterface* = object
    documentation*: Option[string]
    deprecation*: Option[DeprecationInterface]
    parameters*: int ## The number of type variables in the type definition.
    constructors*: seq[TypeConstructorInterface]
      ## A list of the type constructors. If the type is marked as opaque it
      ## won't have any visible constructors.

  ModuleInterfaceJson* = object
    ## Upstream's `package_interface::ModuleInterface`; renamed here, as Nim
    ## has one namespace and `ModuleInterface` is the type checker's.
    documentation*: seq[string]
      ## A vector with the lines composing the module's documentation (that is
      ## every line preceded by a `////`).
    typeAliases*: Table[string, TypeAliasInterface]
    types*: Table[string, TypeDefinitionInterface]
    constants*: Table[string, ConstantInterface]
    functions*: Table[string, FunctionInterface]

  PackageInterface* = object
    ## The public interface of a package that gets serialised as a json object.
    name*: string
    version*: string
    gleamVersionConstraint*: Option[string]
      ## The Gleam version constraint that the package specifies in its `gleam.toml`.
    modules*: Table[string, ModuleInterfaceJson] ## A map from module name to its interface.

# -- Serialisation (upstream's `#[derive(Serialize)]`) -------------------------

proc toJson*(self: TypeInterface): Json =
  ## `#[serde(tag = "kind")]`, kebab-case
  case self.kind
  of tiTuple:
    var elements: seq[Json]
    for element in self.vTuple.elements: elements.add element.toJson
    jobj(("kind", jstr("tuple")), ("elements", jarr(elements)))
  of tiFn:
    var parameters: seq[Json]
    for parameter in self.vFn.parameters: parameters.add parameter.toJson
    jobj(("kind", jstr("fn")), ("parameters", jarr(parameters)),
      ("return", self.vFn.returns[].toJson))
  of tiVariable:
    jobj(("kind", jstr("variable")), ("id", jint(self.vVariable.id)))
  of tiNamed:
    var parameters: seq[Json]
    for parameter in self.vNamed.parameters: parameters.add parameter.toJson
    jobj(("kind", jstr("named")), ("name", jstr(self.vNamed.name)),
      ("package", jstr(self.vNamed.package)), ("module", jstr(self.vNamed.module)),
      ("parameters", jarr(parameters)))

proc toJson(self: ParameterInterface): Json =
  jobj(("label", jopt(self.label)), ("type", self.typ.toJson))

proc toJson(self: seq[ParameterInterface]): Json =
  var items: seq[Json]
  for parameter in self: items.add parameter.toJson
  jarr(items)

proc toJson(self: Option[DeprecationInterface]): Json =
  if self.isSome: jobj(("message", jstr(self.get.message))) else: jnull()

proc toJson(self: ImplementationsInterface): Json =
  jobj(
    ("gleam", jbool(self.gleam)),
    ("uses-erlang-externals", jbool(self.usesErlangExternals)),
    ("uses-javascript-externals", jbool(self.usesJavascriptExternals)),
    ("can-run-on-erlang", jbool(self.canRunOnErlang)),
    ("can-run-on-javascript", jbool(self.canRunOnJavascript)))

proc toJson(self: FunctionInterface): Json =
  jobj(
    ("documentation", jopt(self.documentation)),
    ("deprecation", self.deprecation.toJson),
    ("implementations", self.implementations.toJson),
    ("parameters", self.parameters.toJson),
    ("return", self.returns.toJson))

proc toJson(self: ConstantInterface): Json =
  jobj(
    ("documentation", jopt(self.documentation)),
    ("deprecation", self.deprecation.toJson),
    ("implementations", self.implementations.toJson),
    ("type", self.typ.toJson))

proc toJson(self: TypeAliasInterface): Json =
  jobj(
    ("documentation", jopt(self.documentation)),
    ("deprecation", self.deprecation.toJson),
    ("parameters", jint(self.parameters)),
    ("alias", self.alias.toJson))

proc toJson(self: TypeConstructorInterface): Json =
  jobj(
    ("documentation", jopt(self.documentation)),
    ("name", jstr(self.name)),
    ("parameters", self.parameters.toJson),
    ("deprecation", self.deprecation.toJson))

proc toJson(self: TypeDefinitionInterface): Json =
  var constructors: seq[Json]
  for constructor in self.constructors: constructors.add constructor.toJson
  jobj(
    ("documentation", jopt(self.documentation)),
    ("deprecation", self.deprecation.toJson),
    ("parameters", jint(self.parameters)),
    ("constructors", jarr(constructors)))

proc toJson(self: ModuleInterfaceJson): Json =
  var documentation: seq[Json]
  for line in self.documentation: documentation.add jstr(line)
  jobj(
    ("documentation", jarr(documentation)),
    ("type-aliases", orderedMap(self.typeAliases, proc(v: TypeAliasInterface): Json = v.toJson)),
    ("types", orderedMap(self.types, proc(v: TypeDefinitionInterface): Json = v.toJson)),
    ("constants", orderedMap(self.constants, proc(v: ConstantInterface): Json = v.toJson)),
    ("functions", orderedMap(self.functions, proc(v: FunctionInterface): Json = v.toJson)))

proc toJson(self: PackageInterface): Json =
  jobj(
    ("name", jstr(self.name)),
    ("version", jstr(self.version)),
    ("gleam-version-constraint", jopt(self.gleamVersionConstraint)),
    ("modules", orderedMap(self.modules, proc(v: ModuleInterfaceJson): Json = v.toJson)))

proc toPrettyJson*(self: PackageInterface): string =
  ## `serde_json::to_string_pretty(&interface)`, as `docs::package_interface`
  ## writes it.
  self.toJson.toPrettyString

# -- From the type checker's interfaces -----------------------------------------

type IdMap = object
  ## This is a map that is used to map type variable id's to progressive numbers
  ## starting from 0.
  ## After type inference the ids associated with type variables can be quite
  ## high and are not the best to produce a human/machine readable output.
  ##
  ## Imagine a function like this one: `pub fn wibble(item: a, rest: b) -> c`
  ## What we want here is for type variables to have increasing ids starting from
  ## 0: `a` with id `0`, `b` with id `1` and `c` with id `2`.
  ##
  ## This map allows us to keep track of the ids we've run into and map those to
  ## their incremental counterpart starting from 0.
  nextId: uint64
  ids: Table[uint64, uint64]

func newIdMap(): IdMap =
  ## Create a new map that will assign id numbers starting from 0.
  IdMap(nextId: 0, ids: initTable[uint64, uint64]())

proc mapId(self: var IdMap, id: uint64): uint64 =
  ## Map an id to its mapped counterpart starting from 0. If an id has never
  ## been seen before it will be assigned a new incremental number.
  if id in self.ids:
    return self.ids[id]
  let mappedId = self.nextId
  self.ids[id] = mappedId
  self.nextId += 1
  mappedId

proc addTypeVariableId(self: var IdMap, typ: Type) =
  ## If the type is a type variable, and has not been seen before, it will
  ## be assigned to a new incremental number.
  case typ.kind
  # These types have no id to add to the map.
  of tpNamed, tpFn, tpTuple: discard
  # If the type is actually a type variable whose id needs to be mapped.
  of tpVar:
    let variable = typ.vVar.typ
    case variable.kind
    of tvLink: discard
    of tvUnbound: discard self.mapId(variable.vUnbound.id)
    of tvGeneric: discard self.mapId(variable.vGeneric.id)

proc fromTypeWithIds(typ: Type, idMap: var IdMap): TypeInterface =
  ## Turns a type into its interface, an `IdMap` is needed to make sure that all
  ## the type variables' ids that appear in the type are mapped to an incremental
  ## number and consistent with each other (that is, two types variables that
  ## have the same id will also have the same incremental number in the end).
  case typ.kind
  of tpFn:
    var parameters: seq[TypeInterface]
    for argument in typ.vFn.arguments:
      parameters.add fromTypeWithIds(argument, idMap)
    let returns = new TypeInterface
    returns[] = fromTypeWithIds(typ.vFn.returns, idMap)
    TypeInterface(kind: tiFn, vFn: TypeInterfaceFn(parameters: parameters, returns: returns))

  of tpTuple:
    var elements: seq[TypeInterface]
    for element in typ.vTuple.elements:
      elements.add fromTypeWithIds(element, idMap)
    TypeInterface(kind: tiTuple, vTuple: TypeInterfaceTuple(elements: elements))

  of tpVar:
    let variable = typ.vVar.typ
    case variable.kind
    of tvLink: fromTypeWithIds(variable.vLink.typ, idMap)
    # Since package serialisation happens after inference there
    # should be no unbound type variables.
    # TODO: This branch should be `unreachable!()` but because of
    #       https://github.com/gleam-lang/gleam/issues/2533
    #       we sometimes end up with those in top level
    #       definitions.
    #       However, `Unbound` and `Generic` ids are generated
    #       using the same generator so we have no problem treating
    #       unbound variables as generic ones since ids will never
    #       overlap.
    #       Once #2533 is closed this branch can be turned back to
    #       be unreachable!().
    of tvUnbound:
      TypeInterface(kind: tiVariable,
        vVariable: TypeInterfaceVariable(id: idMap.mapId(variable.vUnbound.id)))
    of tvGeneric:
      TypeInterface(kind: tiVariable,
        vVariable: TypeInterfaceVariable(id: idMap.mapId(variable.vGeneric.id)))

  of tpNamed:
    let named = typ.vNamed
    var parameters: seq[TypeInterface]
    for argument in named.arguments:
      parameters.add fromTypeWithIds(argument, idMap)
    TypeInterface(kind: tiNamed, vNamed: TypeInterfaceNamed(
      name: named.name, package: named.package, module: named.module,
      parameters: parameters))

proc fromType(typ: Type): TypeInterface =
  ## `TypeInterface::from_type`
  var idMap = newIdMap()
  fromTypeWithIds(typ, idMap)

func fromImplementations(implementations: Implementations): ImplementationsInterface =
  # It might look a bit silly to just recreate an identical structure with
  # a different name. However, this way we won't inadvertently cause breaking
  # changes if we were to change the names used by the `Implementations` struct
  # that is used by the target tracking algorithm.
  # By doing this we can change the target tracking and package interface
  # separately!
  ImplementationsInterface(
    gleam: implementations.gleam,
    usesErlangExternals: implementations.usesErlangExternals,
    usesJavascriptExternals: implementations.usesJavascriptExternals,
    canRunOnErlang: implementations.canRunOnErlang,
    canRunOnJavascript: implementations.canRunOnJavascript,
  )

func fromDeprecation(deprecation: Deprecation): Option[DeprecationInterface] =
  case deprecation.kind
  of dpNotDeprecated: none(DeprecationInterface)
  of dpDeprecated: some(DeprecationInterface(message: deprecation.vDeprecated.message))

proc fromInterface*(moduleInterface: ModuleInterface): ModuleInterfaceJson =
  ## Upstream `package_interface::ModuleInterface::from_interface`.
  for name, constructor in moduleInterface.types:
    # Aliases are stored separately
    if not (constructor.publicity.isPublic and name notin moduleInterface.typeAliases):
      continue
    var idMap = newIdMap()

    for typedParameter in constructor.parameters:
      idMap.addTypeVariableId(typedParameter)

    var constructors: seq[TypeConstructorInterface]
    if name in moduleInterface.typesValueConstructors and
        moduleInterface.typesValueConstructors[name].opaque == opNotOpaque:
      for variant in moduleInterface.typesValueConstructors[name].variants:
        var parameters: seq[ParameterInterface]
        for argument in variant.parameters:
          # We share the same id_map between each step so that the
          # incremental ids assigned are consisten with each other
          parameters.add ParameterInterface(
            label: argument.label, typ: fromTypeWithIds(argument.typ, idMap))
        constructors.add TypeConstructorInterface(
          documentation: variant.documentation,
          name: variant.name,
          deprecation: fromDeprecation(variant.deprecation),
          parameters: parameters)

    result.types[name] = TypeDefinitionInterface(
      documentation: constructor.documentation,
      deprecation: fromDeprecation(constructor.deprecation),
      parameters: moduleInterface.types[name].parameters.len,
      constructors: constructors)

  for name, alias in moduleInterface.typeAliases:
    if not alias.publicity.isPublic:
      continue
    var idMap = newIdMap()

    for typedParameter in alias.parameters:
      idMap.addTypeVariableId(typedParameter)

    result.typeAliases[name] = TypeAliasInterface(
      documentation: alias.documentation,
      deprecation: fromDeprecation(alias.deprecation),
      parameters: alias.arity,
      alias: fromTypeWithIds(alias.typ, idMap))

  for name, value in moduleInterface.values:
    if not value.publicity.isPublic:
      continue
    let variant = value.variant
    if value.typ.kind == tpFn and variant.kind == vcModuleFn:
      let fn = variant.vModuleFn
      var idMap = newIdMap()

      let reverseFieldMap =
        if fn.fieldMap.isSome: fn.fieldMap.get.indicesToLabels
        else: initTable[int, string]()

      var parameters: seq[ParameterInterface]
      for index, typ in value.typ.vFn.arguments:
        parameters.add ParameterInterface(
          label: (if index in reverseFieldMap: some(reverseFieldMap[index]) else: none(string)),
          typ: fromTypeWithIds(typ, idMap))

      result.functions[name] = FunctionInterface(
        implementations: fromImplementations(fn.implementations),
        deprecation: fromDeprecation(value.deprecation),
        documentation: fn.documentation,
        parameters: parameters,
        returns: fromTypeWithIds(value.typ.vFn.returns, idMap))

    elif variant.kind == vcModuleConstant:
      let constant = variant.vModuleConstant
      result.constants[name] = ConstantInterface(
        implementations: fromImplementations(constant.implementations),
        typ: fromType(value.typ),
        deprecation: fromDeprecation(value.deprecation),
        documentation: constant.documentation)

  result.documentation = moduleInterface.documentation

proc fromPackage*(
    config: PackageConfig, modules: openArray[BuildModule],
    cachedModuleNames: openArray[string],
    cachedModules: Table[string, ModuleInterface],
): PackageInterface =
  ## Upstream `PackageInterface::from_package(package, cached_modules)`, with
  ## `package.config`, `package.modules` and `package.cached_module_names`.
  var globs = none(seq[string])
  if config.internalModules.isSome:
    var written: seq[string]
    for glob in config.internalModules.get: written.add glob.glob
    globs = some(written)
  let analysed = AnalysedPackage(name: config.name, internalModules: globs)
  result = PackageInterface(
    name: config.name,
    version: $config.version,
    # `version.hex().to_string()`: a hex range prints as it was written.
    gleamVersionConstraint:
      if config.gleamVersion.isSome: some($config.gleamVersion.get.range)
      else: none(string))
  var interfaces: seq[ModuleInterface]
  for module in modules:
    interfaces.add module.ast.typeInfo
  for name in cachedModuleNames:
    if name in cachedModules:
      interfaces.add cachedModules[name]
  for module in interfaces:
    if not analysed.isInternalModule(module.name):
      result.modules[module.name] = fromInterface(module)
