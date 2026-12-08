## port-of: compiler-core/src/analyse/name.rs
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/analyse/name.rs.

## Whether a name is written in the case Gleam asks for. Upstream matches
## three regular expressions; they are short enough to be written as loops
## here, so the compiler keeps to Nim's standard library.

import ../[ast, src_span, strings]
import ../typ/error

func isLowerOrDigitOrUnderscore(c: char): bool =
  c in {'a' .. 'z', '0' .. '9', '_'}

func validName(name: string): bool =
  ## `^_?[a-z][a-z0-9_]*$`
  ##
  ## Some of the internally generated variables (such as `_capture` and `_use0`)
  ## start with underscores, so we allow underscores here.
  var i = 0
  if i < name.len and name[i] == '_':
    inc i
  if i >= name.len or name[i] notin {'a' .. 'z'}:
    return false
  for j in i + 1 ..< name.len:
    if not name[j].isLowerOrDigitOrUnderscore:
      return false
  true

func validDiscardName(name: string): bool =
  ## `^_[a-z0-9_]*$`
  if name.len == 0 or name[0] != '_':
    return false
  for j in 1 ..< name.len:
    if not name[j].isLowerOrDigitOrUnderscore:
      return false
  true

func validUpname(name: string): bool =
  ## `^[A-Z][A-Za-z0-9]*$`
  if name.len == 0 or name[0] notin {'A' .. 'Z'}:
    return false
  for j in 1 ..< name.len:
    if name[j] notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9'}:
      return false
  true

proc checkNameCase*(location: SrcSpan, name: string, kind: Named) =
  ## Raises `TypeFailure`.
  let valid =
    case kind
    of nmType, nmTypeAlias, nmCustomTypeVariant: validUpname(name)
    of nmVariable, nmTypeVariable, nmArgument, nmLabel, nmConstant, nmFunction:
      validName(name)
    of nmDiscard: validDiscardName(name)

  if valid:
    return

  fail variant(Error, er, BadName, location = location, kind = kind, name = name)

func correctNameCase*(name: string, kind: Named): string =
  ## The name written in the case Gleam asks for.
  case kind
  of nmType, nmTypeAlias, nmCustomTypeVariant: toUpperCamelCase(name)
  of nmVariable, nmTypeVariable, nmArgument, nmLabel, nmConstant, nmFunction:
    toSnakeCase(name)
  of nmDiscard: "_" & toSnakeCase(name)

proc checkAndReport(problems: var Problems, location: SrcSpan, name: string, kind: Named) =
  ## `if let Err(error) = check_name_case(..) { problems.error(error) }`
  try:
    checkNameCase(location, name, kind)
  except TypeFailure as failure:
    problems.error(failure.error)

proc checkArgumentNames*(names: ArgNames, problems: var Problems) =
  case names.kind
  of agDiscard:
    problems.checkAndReport(names.vDiscard.location, names.vDiscard.name, nmDiscard)
  of agLabelledDiscard:
    let v = names.vLabelledDiscard
    problems.checkAndReport(v.labelLocation, v.label, nmLabel)
    problems.checkAndReport(v.nameLocation, v.name, nmDiscard)
  of agNamed:
    problems.checkAndReport(names.vNamed.location, names.vNamed.name, nmArgument)
  of agNamedLabelled:
    let v = names.vNamedLabelled
    problems.checkAndReport(v.labelLocation, v.label, nmLabel)
    problems.checkAndReport(v.nameLocation, v.name, nmArgument)
