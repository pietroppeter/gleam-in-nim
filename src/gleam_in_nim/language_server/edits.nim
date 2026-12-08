## port-of: language-server/src/edits.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/edits.rs.

## Edits that add or extend an import.
##
## How this differs from the Rust: upstream takes the `build::Module`; here
## the functions take the parts of it they read (the definitions, the code).

import std/[options, strutils, unicode]
import ../[ast, src_span]
import ./lib

func positionOfFirstDefinitionIfImport*(definitions: TypedDefinitions,
                                        lineNumbers: LineNumbers): Option[Position] =
  ## Gets the position of the import statement if it's the first definition in the module.
  if definitions.imports.len == 0: return
  # We first find the firts import by position
  var first = definitions.imports[0].location
  for i in definitions.imports:
    if (i.location.start, i.location.stop) < (first.start, first.stop): first = i.location

  # Then we need to make sure it actually comes before any other definition.
  template before(location: SrcSpan): bool =
    (location.start, location.stop) >= (first.start, first.stop)
  for c in definitions.constants:
    if not before(c.location): return
  for t in definitions.customTypes:
    if not before(t.location): return
  for t in definitions.typeAliases:
    if not before(t.location): return
  for f in definitions.functions:
    if not before(f.location): return
  some(srcSpanToLspRange(first, lineNumbers).start)

type Newlines* = enum
  nlSingle
  nlDouble

func addNewlinesAfterImport*(importLocation: Position, hasImports: bool,
                             lineNumbers: LineNumbers, src: string): Newlines =
  ## Returns how many newlines should be added after an import statement. By
  ## default `nlSingle`, but if there's not any import statement, it returns
  ## `nlDouble`.
  ##
  ## * `importLocation` - The position of the first import statement in the source code.
  let importStartCursor = lineNumbers.byteIndex(importLocation)
  # Upstream takes the `byte index`-th character, not the character at that byte.
  var isNewLine = false
  var i = 0
  for rune in src.runes:
    if i == importStartCursor:
      isNewLine = rune == Rune('\n')
      break
    inc i
  if not hasImports and not isNewLine: nlDouble else: nlSingle

func getImportEdit*(importLocation: Position, moduleFullName: string,
                    insertNewlines: Newlines): TextEdit =
  let newLines = if insertNewlines == nlSingle: "\n" else: "\n\n"
  TextEdit(range: Range(start: importLocation, stop: importLocation),
           newText: "import " & moduleFullName & newLines)

func findLastCharBeforeClosingBrace(location: SrcSpan, importCode: string): Option[(int, char)] =
  let closingBracePos = importCode.rfind('}')
  if closingBracePos < 0: return
  var pos = closingBracePos
  while pos > 0:
    dec pos
    let c = importCode[pos]
    if c in Whitespace: continue
    if c == '{': break
    return some((location.start + pos, c))

func insertIntoBracedImport(name: string, location: SrcSpan, importCode: string): (int, string) =
  ## Handle inserting into a braced import
  let found = findLastCharBeforeClosingBrace(location, importCode)
  if found.isSome:
    let (pos, c) = found.get
    # Case: import module.{Existing, } (as alias)
    if c == ',': (pos + 1, " " & name)
    # Case: import module.{Existing} (as alias)
    else: (pos + 1, ", " & name)
  else:
    # Case: import module.{} (as alias)
    let leftBracePos = location.start + importCode.find('{')
    (leftBracePos + 1, name)

func insertIntoUnbracedImport(name: string, `import`: TypedImport,
                              importCode: string): (int, string) =
  ## Handle inserting into an unbraced import
  let location = `import`.location
  if `import`.asName.isNone:
    # Case: import module
    (location.stop, ".{" & name & "}")
  else:
    # Case: import module as alias
    let asPos = importCode.find(" as ")
    var pos = asPos - 1
    while pos >= 0 and importCode[pos] in Whitespace: dec pos
    (location.start + pos + 1, ".{" & name & "}")

func insertUnqualifiedImport*(`import`: TypedImport, code, name: string): (int, string) =
  let importCode = code[`import`.location.start ..< `import`.location.stop]
  if '}' in importCode: insertIntoBracedImport(name, `import`.location, importCode)
  else: insertIntoUnbracedImport(name, `import`, importCode)
