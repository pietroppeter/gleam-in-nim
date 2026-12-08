## port-part-of: language-server/src/lib.rs
## (the LSP types the port uses, `src_span_to_lsp_range`, `lsp_range_to_src_span`, `TextEdits`,
## and the traits `Locker`, `MakeLocker` and `DownloadDependencies`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/lib.rs.

## The few `lsp_types` the engine answers with, and the conversions between
## the compiler's byte spans and the protocol's lines and UTF-16 columns.

import ../[ast, build, io, manifest, paths, src_span]
import ../typ/module_interface
import ../build/module as build_module
import ../parse/extra

export extra, src_span

type
  LockGuard* = ref object of RootObj
    ## `LockGuard`: holds a lock until `release` (upstream: until dropped).
  Locker* = ref object of RootObj
    ## `Locker`: locks the build directory.
  LanguageServerIO* = ref object of FileSystem
    ## A file system that can also `MakeLocker` and `DownloadDependencies`:
    ## the IO upstream's engine is generic over.

method release*(self: LockGuard) {.base.} = discard

method lockForBuild*(self: Locker): LockGuard {.base.} =
  ## Raises `CompileFailure` when the lock cannot be taken.
  raiseAssert "abstract"

method makeLocker*(self: LanguageServerIO, paths: ProjectPaths, target: Target): Locker {.base.} =
  raiseAssert "abstract"

method downloadDependencies*(self: LanguageServerIO, paths: ProjectPaths): Manifest {.base.} =
  ## Raises `CompileFailure`.
  raiseAssert "abstract"

type
  Range* = object
    ## `lsp_types::Range`.
    start*: Position
    stop*: Position

  TextEdit* = object
    ## `lsp_types::TextEdit`.
    range*: Range
    newText*: string

  LspModule* = ref object
    ## The parts of upstream `build::Module` the engine reads. The module
    ## itself is shared with the compiler (`ast`, `code` and `extra` below
    ## read it), not copied each time the engine's view is built.
    name*: string
    path*: string ## Relative to the root of the project, as in a URI.
    package*: string ## The package the module belongs to.
    origin*: Origin
    lineNumbers*: LineNumbers
    build*: ref BuildModule

  TextEdits* = object
    ## A little wrapper around LineNumbers to make it easier to build text edits.
    lineNumbers*: LineNumbers
    edits*: seq[TextEdit]

template ast*(self: LspModule): TypedModule = self.build.ast
template code*(self: LspModule): string = self.build.code
template extra*(self: LspModule): ModuleExtra =
  ## The comments and empty lines of the module.
  self.build.extra

func srcSpanToLspRange*(location: SrcSpan, lineNumbers: LineNumbers): Range =
  let start = lineNumbers.lineAndUtf16ColumnNumber(location.start)
  let stop = lineNumbers.lineAndUtf16ColumnNumber(location.stop)
  Range(start: Position(line: start.line - 1, character: start.column - 1),
        stop: Position(line: stop.line - 1, character: stop.column - 1))

func lspRangeToSrcSpan*(range: Range, lineNumbers: LineNumbers): SrcSpan =
  initSrcSpan(lineNumbers.byteIndex(range.start), lineNumbers.byteIndex(range.stop))

func initTextEdits*(lineNumbers: LineNumbers): TextEdits =
  TextEdits(lineNumbers: lineNumbers)

func srcSpanToLspRange*(self: TextEdits, location: SrcSpan): Range =
  srcSpanToLspRange(location, self.lineNumbers)

func lspRangeToSrcSpan*(self: TextEdits, range: Range): SrcSpan =
  lspRangeToSrcSpan(range, self.lineNumbers)

proc replace*(self: var TextEdits, location: SrcSpan, newText: string) =
  self.edits.add TextEdit(range: srcSpanToLspRange(location, self.lineNumbers), newText: newText)

proc insert*(self: var TextEdits, at: int, newText: string) =
  self.replace(initSrcSpan(at, at), newText)

proc delete*(self: var TextEdits, location: SrcSpan) =
  self.replace(location, "")

proc deleteRange*(self: var TextEdits, range: Range) =
  self.edits.add TextEdit(range: range, newText: "")

# -- Comparing positions and ranges (upstream in engine.rs) ---------------------------

func `<`*(a, b: Position): bool = (a.line, a.character) < (b.line, b.character)
func `<=`*(a, b: Position): bool = (a.line, a.character) <= (b.line, b.character)

func positionWithin*(position: Position, range: Range): bool =
  ## Whether a position is within a range, its ends included.
  position >= range.start and position <= range.stop

func within*(a, b: Range): bool =
  ## Whether the first range is within the second; they may touch at the ends.
  positionWithin(a.start, b) and positionWithin(a.stop, b)

func overlaps*(a, b: Range): bool =
  positionWithin(a.start, b) or positionWithin(a.stop, b) or
    positionWithin(b.start, a) or positionWithin(b.stop, a)

func completelyWithin*(a, b: Range): bool =
  ## Whether the first range is within the second with no end in common.
  a.start > b.start and a.start < b.stop and a.stop > b.start and a.stop < b.stop
