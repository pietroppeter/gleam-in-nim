## port-part-of: compiler-core/src/javascript.rs
## (the parts of `javascript.rs` that make the source map of a module)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/javascript.rs.

## How the JavaScript generator makes a source map.
##
## The generator does not compute where its output goes: the pretty printer
## decides that when it lays the document out. So the generator plants, in the
## document, observers that print nothing. Each remembers one place of the
## Gleam source. When the pretty printer reaches an observer it tells it the
## line and column it is at, and the observer writes a token in the builder:
## this place of the output is that place of the source.
##
## Upstream this is spread over `Generator` (the field `source_map_builder`,
## the functions `new`, `sourcemap_reference`, `source_map_tracker`) and a
## few free items. Here they are free procs that take what they need, for the
## generator to call when it is ported.
##
## How this differs from the Rust:
##
## - `Rc<RefCell<DebugIgnore<SourceMapBuilder>>>` is `SourceMapBuilder`, a `ref`.
## - `NullCursorPositionObserver` is a plain `CursorPositionObserver`, whose
##   method does nothing.
import std/[options, strutils]
import ../[pretty, sourcemap, src_span]

type SourceMapCursorPositionObserver* = ref object of CursorPositionObserver
  ## A cursor position observer that observes the cursor position and adds it
  ## to the source map builder. When notified it will take the destination
  ## location and map it to the initial source location given when
  ## creating the observer.
  sourceStartLocation: LineColumn
  sourceMapBuilder: SourceMapBuilder

proc newSourceMapCursorPositionObserver*(
    sourceStartLocation: LineColumn, sourceMapBuilder: SourceMapBuilder
): SourceMapCursorPositionObserver =
  SourceMapCursorPositionObserver(
    sourceStartLocation: sourceStartLocation, sourceMapBuilder: sourceMapBuilder)

method observeCursorPosition*(self: SourceMapCursorPositionObserver, line, column: int) =
  self.sourceMapBuilder.addRaw(
    line,
    column,
    # SourceMapBuilder expects 0-based line and column numbers and we use 1-based ones
    self.sourceStartLocation.line - 1,
    self.sourceStartLocation.column - 1,
    # Since we have a 1-1 mapping between source and destination locations
    # We always use 0 for the source index.
    some(0),
    none(int),
  )

proc moduleSourceMapBuilder*(moduleName: string): SourceMapBuilder =
  ## The builder of a module, as `Generator::new` makes it when source maps
  ## are wanted: the file is the module with `.mjs`, the one source is the
  ## last part of the module's name with `.gleam`.
  let outputPath = moduleName & ".mjs"
  let moduleAlias = moduleName.rsplit('/', maxsplit = 1)[^1]
  let inputPath = moduleAlias & ".gleam"
  result = newSourceMapBuilder(some(outputPath))
  discard result.addSource(inputPath)

proc sourcemapReference*(builder: Option[SourceMapBuilder], moduleName: string): Document =
  ## The first line of a module that has a source map: the comment that says
  ## where the map is. Nothing when there is no builder.
  if builder.isNone:
    return "".toDoc
  # Get the name of the module relative the directory (similar to basename)
  let module = moduleName.rsplit('/', maxsplit = 1)[^1]
  docvec(sourceMappingUrlEqualDocument, module, dotMjsDotMapDocument, lineDocument)

proc createCursorPositionObserver*(
    builder: Option[SourceMapBuilder], lineNumbers: LineNumbers, startIndex: int
): Document =
  ## A document that prints nothing and maps the place where it ends up to
  ## the place `startIndex` (a byte index) of the source. `Generator`'s
  ## `source_map_tracker` is this, called with the generator's own builder
  ## and line numbers.
  let startLocation = lineNumbers.lineAndUtf16ColumnNumber(startIndex)
  positionObserver(
    if builder.isNone: CursorPositionObserver()
    else: newSourceMapCursorPositionObserver(startLocation, builder.get))
