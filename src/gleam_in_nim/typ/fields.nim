## port-of: compiler-core/src/type_/fields.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/fields.rs.

## Labelled arguments: the map of a function's labels to their positions, and
## the reordering of the arguments of a call by it.
##
## The type `FieldMap` is in `typ/fields_in_tree.nim`, included by `ast.nim`
## because the tree holds it (decision 0013). Upstream's `HashMap` is a
## `Table`: where upstream lists its keys (`UnknownLabels`) the order is
## random there too, and the tests compare it sorted.

import std/[algorithm, options, sets, tables]
import ../[ast, src_span]
import ./error

type
  DuplicateField* = object of CatchableError
    ## Upstream's `Err(DuplicateField)` of `FieldMap::insert`.

  FieldMapBuilder* = object
    index: int
    anyLabels: bool
    fieldMap: FieldMap

func newFieldMap*(arity: int): FieldMap =
  FieldMap(arity: arity, fields: initTable[string, int]())

proc insert*(self: var FieldMap, label: string, index: int) =
  ## Raises `DuplicateField` when the label was there already (the new index
  ## replaces the old one first, as upstream's `HashMap::insert` does).
  let existed = label in self.fields
  self.fields[label] = index
  if existed:
    raise newException(DuplicateField, "duplicate field")

func intoOption*(self: FieldMap): Option[FieldMap] =
  if self.fields.len == 0:
    none(FieldMap)
  else:
    some(self)

func missingLabels*[A](self: FieldMap, arguments: openArray[CallArg[A]]): seq[string] =
  ## This returns an array of the labels that are unused given an argument
  ## list.
  ## The unused labels are in the order they are expected to be passed in
  ## to a call using those.
  ##
  ## ## Examples
  ##
  ## ```gleam
  ## pub fn wibble(label1 a, label2 b, label3 c) { todo }
  ##
  ## wibble(1, label3: 2) // -> unused labels: [label2]
  ## ```
  # We need to know how many positional arguments are in the function
  # arguments. That's given by the position of the first labelled
  # argument; if the first label argument is third, then we know the
  # function also needs two unlabelled arguments first.
  if self.fields.len == 0:
    return @[]
  var positionalArguments = high(int)
  for position in self.fields.values:
    positionalArguments = min(positionalArguments, position)

  # We need to count how many positional arguments were actually supplied
  # in the call, to remove the corresponding labelled arguments that have
  # been taken by any positional argument.
  var givenPositionalArguments = 0
  for argument in arguments:
    if argument.label.isNone and not argument.isUseImplicitCallback:
      inc givenPositionalArguments

  var explicitLabels = initHashSet[string]()
  for argument in arguments:
    if argument.label.isSome:
      explicitLabels.incl argument.label.get

  # As a start we remove all the labels that are already used explicitly,
  # for sure those are not going to be unused!
  var unused: seq[(string, int)]
  for label, position in self.fields:
    if label notin explicitLabels:
      unused.add (label, position)
  # ...then we sort all the labels in order by their original position in
  # the function definition
  unused.sort(proc(a, b: (string, int)): int = cmp(a[1], b[1]))
  # ... finally we remove all the ones that are taken by a positional
  # argument
  let dropping = max(givenPositionalArguments - positionalArguments, 0)
  for i in dropping ..< unused.len:
    result.add unused[i][0]

proc reorder*[A](
    self: FieldMap,
    arguments: var seq[CallArg[A]],
    location: SrcSpan,
    context: IncorrectArityContext,
) =
  ## Reorder an argument list so that labelled fields supplied out-of-order are
  ## in the correct order.
  ##
  ## Raises `TypeFailure`.
  var labelledArgumentsGiven = false
  var seenLabels = initOrderedSet[string]()
  var unknownLabels: seq[(string, SrcSpan)]
  let numberOfArguments = arguments.len

  if self.arity != arguments.len:
    fail variant(Error, er, IncorrectArity,
      labels = self.missingLabels(arguments),
      location = location,
      context = context,
      expected = self.arity,
      given = arguments.len)

  for argument in arguments:
    if argument.label.isSome:
      labelledArgumentsGiven = true
    elif labelledArgumentsGiven and not argument.isImplicit:
      fail variant(Error, er, PositionalArgumentAfterLabelled, location = argument.location)

  # Keeps track of which labelled arguments need to be inserted into which indices
  var labelledArguments = initTable[int, CallArg[A]]()

  # We iterate the argument in reverse order, because we have to remove elements
  # from the `args` list quite a lot, and removing from the end of a list is more
  # efficient than removing from the beginning or the middle.
  var i = arguments.len
  while i > 0:
    i -= 1
    # Not a labelled argument
    if arguments[i].label.isNone:
      continue
    # A labelled argument, we may need to reposition it
    let label = arguments[i].label.get
    let location = arguments[i].location

    if label notin self.fields:
      unknownLabels.add (label, location)
      continue
    let position = self.fields[label]

    if label in seenLabels:
      fail variant(Error, er, DuplicateArgument, location = location, label = label)
    seenLabels.incl label

    # Add this argument to the `labelled_arguments` map, and remove if from the
    # existing arguments list. It will be reinserted later in the correct index
    labelledArguments[position] = arguments[i]
    arguments.delete(i)

  # The labelled arguments must be reinserted in order
  for i in 0 ..< numberOfArguments:
    var argument: CallArg[A]
    if labelledArguments.pop(i, argument):
      arguments.insert(argument, i)

  if unknownLabels.len > 0:
    var valid: seq[string]
    for label in self.fields.keys:
      valid.add label
    var supplied: seq[string]
    for label in seenLabels:
      supplied.add label
    fail variant(Error, er, UnknownLabels,
      valid = valid, unknown = unknownLabels, supplied = supplied)

func indicesToLabels*(self: FieldMap): Table[int, string] =
  for name, index in self.fields:
    result[index] = name

func newFieldMapBuilder*(size: int): FieldMapBuilder =
  FieldMapBuilder(index: 0, anyLabels: false, fieldMap: newFieldMap(size))

proc labelled(self: var FieldMapBuilder, label: string, location: SrcSpan) =
  try:
    self.fieldMap.insert(label, self.index)
  except DuplicateField:
    fail variant(Error, er, DuplicateField, label = label, location = location)
  self.anyLabels = true

proc unlabelled(self: var FieldMapBuilder, location: SrcSpan) =
  if self.anyLabels:
    fail variant(Error, er, UnlabelledAfterlabelled, location = location)

proc add*(self: var FieldMapBuilder, label: Option[string], location: SrcSpan) =
  ## Raises `TypeFailure`.
  if label.isSome:
    self.labelled(label.get, location)
  else:
    self.unlabelled(location)
  self.index += 1

func finish*(self: FieldMapBuilder): Option[FieldMap] =
  self.fieldMap.intoOption
