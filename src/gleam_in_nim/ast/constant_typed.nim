## port-part-of: compiler-core/src/ast/constant.rs
## (`impl TypedConstant`, without `find_node`, which waits for the language server)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/ast/constant.rs.

## What upstream implements for a typed constant. The type and what holds for
## every `Constant[T]` are in `ast/constant.nim`; this file is included by
## `ast.nim` later, after the functions of the typed tree that it calls.

func typ*(self: TypedConstant): Type =
  case self.kind
  of coInt: intType()
  of coFloat: floatType()
  of coString: stringType()
  of coBitArray: bitArrayType()
  of coList: self.vList.typ
  of coBinaryOperator: self.vBinaryOperator.typ
  of coTuple: self.vTuple.typ
  of coRecord: self.vRecord.typ
  of coRecordUpdate: self.vRecordUpdate.typ
  of coVar: self.vVar.typ
  of coTodo: self.vTodo.typ
  of coInvalid: self.vInvalid.typ

func definitionLocation*(self: TypedConstant): Option[DefinitionLocation] =
  case self.kind
  of coInt, coFloat, coString, coTuple, coList, coBitArray, coTodo, coBinaryOperator,
      coInvalid:
    none(DefinitionLocation)
  of coRecord:
    if self.vRecord.recordConstructor.isSome:
      some(self.vRecord.recordConstructor.get[].definitionLocation)
    else:
      none(DefinitionLocation)
  of coVar:
    if self.vVar.constructor.isSome:
      some(self.vVar.constructor.get[].definitionLocation)
    else:
      none(DefinitionLocation)
  of coRecordUpdate:
    none(DefinitionLocation)

func referencedVariables*(self: TypedConstant): HashSet[string] =
  case self.kind
  of coVar:
    result.incl self.vVar.name
  of coInvalid, coInt, coFloat, coString:
    discard
  of coTodo:
    if self.vTodo.message.isSome:
      result = self.vTodo.message.get[].referencedVariables
  of coTuple:
    for element in self.vTuple.elements:
      result.incl element.referencedVariables
  of coList:
    for element in self.vList.elements:
      result.incl element.referencedVariables
    if self.vList.tail.isSome:
      result.incl self.vList.tail.get[].referencedVariables
  of coRecord:
    if self.vRecord.arguments.isSome:
      for argument in self.vRecord.arguments.get:
        result.incl argument.value.referencedVariables
  of coRecordUpdate:
    result = self.vRecordUpdate.record.base[].referencedVariables
    for argument in self.vRecordUpdate.arguments:
      result.incl argument.value.referencedVariables
  of coBitArray:
    for segment in self.vBitArray.segments:
      result.incl segment.value[].referencedVariables
      for option in segment.options:
        result.incl option.referencedVariables
  of coBinaryOperator:
    result =
      self.vBinaryOperator.left[].referencedVariables +
      self.vBinaryOperator.right[].referencedVariables

func syntacticallyEq*(self, other: TypedConstant): bool =
  case self.kind
  of coTodo:
    other.kind == coTodo and
      optionsAre(self.vTodo.message, other.vTodo.message, one[].syntacticallyEq(other[]))
  of coInt:
    other.kind == coInt and self.vInt.intValue == other.vInt.intValue
  of coFloat:
    other.kind == coFloat and self.vFloat.floatValue == other.vFloat.floatValue
  of coString:
    other.kind == coString and self.vString.value == other.vString.value
  of coTuple:
    other.kind == coTuple and
      pairwiseAll(self.vTuple.elements, other.vTuple.elements, one.syntacticallyEq(other))
  of coList:
    if other.kind != coList:
      return false
    let tailsAreEqual =
      optionsAre(self.vList.tail, other.vList.tail, one[].syntacticallyEq(other[]))
    tailsAreEqual and
      pairwiseAll(self.vList.elements, other.vList.elements, one.syntacticallyEq(other))
  of coRecord:
    if other.kind != coRecord:
      return false
    let modulesAreEqual =
      optionsAre(self.vRecord.module, other.vRecord.module, one[0] == other[0])

    let namesAreEqual = self.vRecord.name == other.vRecord.name

    let argumentsAreEqual = optionsAre(
      self.vRecord.arguments,
      other.vRecord.arguments,
      modulesAreEqual and namesAreEqual and
        pairwiseAll(
          one, other, one.label == other.label and one.value.syntacticallyEq(other.value)
        ),
    )

    modulesAreEqual and argumentsAreEqual
  of coRecordUpdate:
    if other.kind != coRecordUpdate:
      return false
    let modulesAreEqual = optionsAre(
      self.vRecordUpdate.module, other.vRecordUpdate.module, one[0] == other[0]
    )

    modulesAreEqual and self.vRecordUpdate.name == other.vRecordUpdate.name and
      self.vRecordUpdate.record.base[].syntacticallyEq(other.vRecordUpdate.record.base[]) and
      pairwiseAll(
        self.vRecordUpdate.arguments,
        other.vRecordUpdate.arguments,
        one.label == other.label and one.value.syntacticallyEq(other.value),
      )
  of coBitArray:
    other.kind == coBitArray and
      pairwiseAll(
        self.vBitArray.segments, other.vBitArray.segments, one.syntacticallyEq(other)
      )
  of coVar:
    if other.kind != coVar:
      return false
    let modulesAreEqual =
      optionsAre(self.vVar.module, other.vVar.module, one[0] == other[0])
    modulesAreEqual and self.vVar.name == other.vVar.name
  of coBinaryOperator:
    other.kind == coBinaryOperator and
      self.vBinaryOperator.operator == other.vBinaryOperator.operator and
      self.vBinaryOperator.left[].syntacticallyEq(other.vBinaryOperator.left[]) and
      self.vBinaryOperator.right[].syntacticallyEq(other.vBinaryOperator.right[])
  of coInvalid:
    false

func listElements*(self: TypedConstant): Option[seq[TypedConstant]] =
  ## If the constant is a list whose elements are known at compile time, this
  ## returns a vec of all its elements.
  ## This can happen with:
  ## - literal lists: `[1, 2]`
  ## - literal lists whose tail is also known at compile time:
  ##     - `[1, 2, ..[3, 4]]`
  ##     - `[1, 2, ..a_known_module_constant]`
  case self.kind
  of coList:
    if self.vList.tail.isSome:
      # There's a tail, if it cannot be known at compile time,
      # then this entire list cannot be known at compile time!
      let tailElements = self.vList.tail.get[].listElements
      if tailElements.isNone:
        return none(seq[TypedConstant])
      some(self.vList.elements & tailElements.get)
    else:
      # There's no tail, we just return the elements
      some(self.vList.elements)
  of coVar:
    if self.vVar.constructor.isNone:
      return none(seq[TypedConstant])
    let variant = self.vVar.constructor.get.variant
    case variant.kind
    of vcModuleConstant:
      variant.vModuleConstant.literal.listElements
    of vcLocalVariable, vcModuleFn, vcRecord:
      none(seq[TypedConstant])
  of coInt, coFloat, coString, coTuple, coRecord, coRecordUpdate, coBitArray,
      coBinaryOperator, coTodo, coInvalid:
    none(seq[TypedConstant])

func constantRecordTag*(self: TypedConstant): Option[string] =
  ## If the constant is a record or record update this returns its tag.
  ## It might return `None` if the record constructor couldn't be inferred.
  ## For example, if someone wrote a variant that doesn't exist:
  ##
  ## ```gleam
  ## pub const wibble = ThisIsNotDefinedAnywhere(1, 2)
  ## ```
  ##
  ## In this case the record wouldn't have a constructor, as there's no
  ## custom type defining it anywhere!
  if self.kind == coRecord and self.vRecord.recordConstructor.isSome and
      self.vRecord.recordConstructor.get.variant.kind == vcRecord:
    some(self.vRecord.recordConstructor.get.variant.vRecord.name)
  elif self.kind == coRecordUpdate:
    some(self.vRecordUpdate.name)
  else:
    none(string)
