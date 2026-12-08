## port-of: language-server/src/signature_help.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/signature_help.rs.

## Signature help: while a call is being written, the signature of the called
## function, with the argument being written underlined.
##
## How this differs from the Rust: upstream takes the `build::Module` and reads
## only its `ast.names`; here the function takes the typed module itself.
## `SignatureHelp` keeps only what upstream fills in.

import std/[options, sets, tables]
import ../[ast, rust_enum, typ]
import ../typ/[module_interface, type_printer]

type
  ParameterInformation* = object
    ## `lsp_types::ParameterInformation`, with a `Tuple` label: the byte
    ## offsets of the parameter in the signature's label.
    start*, stop*: int

  SignatureInformation* = object
    label*: string
    documentation*: Option[string] ## Markdown, when there is any.
    parameters*: seq[ParameterInformation]

  SignatureHelp* = object
    signatures*: seq[SignatureInformation]
    activeSignature*: Option[int]
    activeParameter*: Option[int]

proc printSignatureHelp(printer: var Printer, functionName: string, arguments: seq[Type],
                        returns: Type, indexToLabel: Table[int, string]):
    (string, seq[ParameterInformation]) =
  var signature = functionName & "("
  var parameterInformations: seq[ParameterInformation]
  for i, argument in arguments:
    let argStart = signature.len
    if i in indexToLabel:
      signature.add indexToLabel[i]
      signature.add ": "
    signature.add printer.printType(argument)
    let argEnd = signature.len
    parameterInformations.add ParameterInformation(start: argStart, stop: argEnd)
    let isLast = i == arguments.len - 1
    if not isLast:
      signature.add ", "
  signature.add ") -> "
  signature.add printer.printType(returns)
  (signature, parameterInformations)

func activeParameterIndex(arity: int, suppliedArguments: seq[CallArg[TypedExpr]],
                          indexToLabel: Table[int, string]): Option[int] =
  var indexToLabel = indexToLabel
  var isUseCall = false
  var foundLabelledArgument = false
  var usedLabels = initHashSet[string]()

  var suppliedUnlabelledArguments = 0
  let unlabelledArguments = arity - indexToLabel.len

  for i, arg in suppliedArguments:
    if foundLabelledArgument and arg.label.isNone and not arg.isImplicit:
      return none(int)

    if arg.implicit.isSome and arg.implicit.get in {icUse, icIncorrectArityUse}:
      isUseCall = true
      break

    if arg.label.isSome:
      foundLabelledArgument = true
      usedLabels.incl arg.label.get
    else:
      inc suppliedUnlabelledArguments
      indexToLabel.del(i)

  var activeIndex: Option[int]
  if suppliedUnlabelledArguments < unlabelledArguments:
    activeIndex = if foundLabelledArgument: none(int) else: some(suppliedUnlabelledArguments)
  else:
    var least = none(int)
    for index, label in indexToLabel:
      if label notin usedLabels and (least.isNone or index < least.get):
        least = some(index)
    activeIndex = if least.isSome: least else: some(suppliedArguments.len)

  if isUseCall and activeIndex == some(arity - 1): none(int)
  else: activeIndex

proc signatureHelp(funName: string, fun: TypedExpr, suppliedArguments: seq[CallArg[TypedExpr]],
                   fieldMap: Option[FieldMap], module: TypedModule): Option[SignatureHelp] =
  let types = fun.typ.fnTypes
  if types.isNone: return
  let (arguments, returns) = types.get

  let arity = arguments.len
  if arity == 0: return

  var indexToLabel = initTable[int, string]()
  if fieldMap.isSome:
    for name, index in fieldMap.get.fields:
      indexToLabel[index] = name

  var printer = newPrinter(module.names)
  let (label, parameters) = printSignatureHelp(printer, funName, arguments, returns, indexToLabel)

  var activeParameter = activeParameterIndex(arity, suppliedArguments, indexToLabel)
  if activeParameter.isNone: activeParameter = some(arity)

  some(SignatureHelp(
    signatures: @[SignatureInformation(label: label, documentation: fun.getDocumentation,
                                       parameters: parameters)],
    activeSignature: some(0),
    activeParameter: activeParameter))

proc forExpression*(expr: TypedExpr, module: TypedModule): Option[SignatureHelp] =
  if expr.kind != teCall: return
  let call = expr.vCall
  let fun = call.fun[]
  case fun.kind
  of teVar:
    signatureHelp(fun.vVar.name, fun, call.arguments, fun.vVar.constructor.fieldMap, module)
  of teModuleSelect:
    let s = fun.vModuleSelect
    let fieldMap =
      case s.constructor.kind
      of mvConstant: none(FieldMap)
      of mvRecord: s.constructor.vRecord.fieldMap
      of mvFn: s.constructor.vFn.fieldMap
    signatureHelp(s.moduleAlias & "." & s.label, fun, call.arguments, fieldMap, module)
  of teInvalid: none(SignatureHelp)
  else: signatureHelp("fn", fun, call.arguments, none(FieldMap), module)
