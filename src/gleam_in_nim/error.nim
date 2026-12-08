## port-part-of: compiler-core/src/error.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/error.rs.

## The compiler's error module. Ported so far: the text wrapping helpers (in
## error/wrap.nim, see there why), syntax errors (the `Error::Parse` arm of
## `Error::to_diagnostics`, with `Error::pretty`) and type errors (the
## `Error::Type` arm, whose messages are in error/type_errors.nim), the
## errors of dependency resolution (`IncompatibleLockedVersion`,
## `DependencyResolutionError`, `DependencyResolutionNoSolution`), and the
## `Error` enum with the variants the package compiler raises (file IO is in
## error/file_io.nim), `Gzip`, `LspMessageSendFailed`,
## `LspMessageReceiveFailed` and `skipped_files_diagnostics` (for the
## language server). Its other variants come with the stages that raise
## them.

import std/[options, strformat, strutils, tables]
import ./[diagnostic, rust_enum, src_span, termcolor]
import std/algorithm
import ./error/[file_io, type_errors, wrap]
import ./parse/error as parse_error
import ./[dependency, derivation_tree]

export file_io, type_errors, wrap

func parseErrorToDiagnostic*(path: string, src: string, error: ParseError): Diagnostic =
  ## Upstream: the arm `Error::Parse { path, src, error }` of `Error::to_diagnostics`.
  let location =
    if error.error.kind == peUnexpectedEof: SrcSpan(start: src.len - 1, stop: src.len - 1)
    else: error.location

  let title = "Syntax error"
  let details = error.error.details()
  Diagnostic(
    title: title,
    text: details.text,
    level: Level.Error,
    location: some(Location(
      src: src,
      path: path,
      label: Label(text: some(details.labelText), span: location),
      extraLabels: details.extraLabels,
    )),
    hint: details.hint,
  )

proc prettyParseError*(path: string, src: string, error: ParseError, buffer: Buffer) =
  ## Upstream: `Error::pretty`, for an `Error::Parse`. One diagnostic, then an
  ## empty line.
  parseErrorToDiagnostic(path, src, error).write(buffer)
  buffer.write "\n"

proc prettyParseErrorString*(path: string, src: string, error: ParseError): string =
  ## Upstream: `Error::pretty_string`, for an `Error::Parse`.
  let buffer = Buffer.noColor
  prettyParseError(path, src, error, buffer)
  buffer.asString

func cmpUtf8Path*(a, b: string): int =
  ## The order of Rust's `Utf8PathBuf`: component by component, so
  ## `src/a/b.gleam` comes before `src/a.gleam` ("a" is a prefix of "a.gleam"),
  ## where comparing the strings would put it after ('/' sorts after '.').
  proc components(path: string): seq[string] =
    let parts = path.split('/')
    for i, part in parts:
      if part.len == 0 and i > 0: continue
      if part == "." and i > 0: continue
      result.add part
  let x = components(a)
  let y = components(b)
  for i in 0 ..< min(x.len, y.len):
    let c = cmp(x[i], y[i])
    if c != 0: return c
  cmp(x.len, y.len)

proc typeErrorDiagnostics*(failedModules: seq[FailedModule]): seq[Diagnostic] =
  ## Upstream: the arm `Error::Type { failed_modules, .. }` of
  ## `Error::to_diagnostics`, the modules sorted by path (`sorted_by_key`,
  ## a stable sort).
  for failedModule in failedModules.sorted(proc (a, b: FailedModule): int =
      cmpUtf8Path(a.path, b.path)):
    result.add failedModuleDiagnostics(failedModule)

proc prettyTypeErrorString*(failedModules: seq[FailedModule]): string =
  ## Upstream: `Error::pretty_string`, for an `Error::Type`. Each diagnostic,
  ## then an empty line.
  let buffer = Buffer.noColor
  for diagnostic in typeErrorDiagnostics(failedModules):
    diagnostic.write(buffer)
    buffer.write "\n"
  buffer.asString

# -- The `Error` enum -------------------------------------------------------------

type
  ImportCycleLocationDetails* = object
    location*: SrcSpan
    path*: string
    src*: string

  DefinedModuleOrigin* = object
    ## Where a module is defined: the package and the path of its file.
    packageName*: string
    path*: string

  SkipReasonKind* = enum
    srDependencyHasError
      ## The imported module has an error.
    srDependencyWasSkipped
      ## The imported module was skipped too, because it ultimately depends on
      ## some module with an error.

  SkipReasonDependencyWasSkipped* = object of StructVariant
    name*: string
    erroringModule*: string
      ## The name of the module that does have an error, making it so this
      ## one cannot be compiled.

  SkipReason* = object
    case kind*: SkipReasonKind
    of srDependencyHasError: vDependencyHasError*: string ## its `name`
    of srDependencyWasSkipped: vDependencyWasSkipped*: SkipReasonDependencyWasSkipped

  SkippedModule* = object
    ## A module that could not be analysed because a module it imports has
    ## errors.
    path*: string
    code*: string
    name*: string
    location*: SrcSpan
      ## The location of the import of the module with errors.
    reason*: SkipReason

  ErrorKind* = enum
    ekParse
    ekType
    ekDuplicateModule
    ekDuplicateSourceFile
    ekDuplicateNativeErlangModule
    ekClashingGleamModuleAndNativeFileName
    ekImportCycle
    ekFileIo
    ekGleamModuleWouldOverwriteStandardErlangModule
    ekIncompatibleCompilerVersion
    ekGzip
    ekLspMessageSendFailed
    ekLspMessageReceiveFailed

  ErrorParse* = object of StructVariant
    path*: string
    src*: string
    error*: ParseError

  ErrorType* = object of StructVariant
    skippedModules*: seq[SkippedModule]
      ## All the modules that were skipped because they depend (directly or
      ## indirectly) on some other module that has an error.
    failedModules*: Table[string, FailedModule]
      ## All the modules that were analysed and had an error.
      ## This maps from module name to information about the module.

  ErrorDuplicateModule* = object of StructVariant
    module*: string
    first*: DefinedModuleOrigin
    second*: DefinedModuleOrigin

  ErrorDuplicateNativeErlangModule* = object of StructVariant
    module*: string
    first*: string
    second*: string

  ErrorClashingGleamModuleAndNativeFileName* = object of StructVariant
    module*: string
    gleamFile*: string
    nativeFile*: string

  ErrorGleamModuleWouldOverwriteStandardErlangModule* = object of StructVariant
    name*: string
    path*: string

  ErrorIncompatibleCompilerVersion* = object of StructVariant
    package*: string
    requiredVersion*: string
    gleamVersion*: string

  Error* = object
    ## The compiler's errors. Only the variants of the build are here so far.
    case kind*: ErrorKind
    of ekParse: vParse*: ErrorParse
    of ekType: vType*: ErrorType
    of ekDuplicateModule: vDuplicateModule*: ErrorDuplicateModule
    of ekDuplicateSourceFile: vDuplicateSourceFile*: string ## its `file`
    of ekDuplicateNativeErlangModule: vDuplicateNativeErlangModule*: ErrorDuplicateNativeErlangModule
    of ekClashingGleamModuleAndNativeFileName:
      vClashingGleamModuleAndNativeFileName*: ErrorClashingGleamModuleAndNativeFileName
    of ekImportCycle: vImportCycle*: seq[(string, ImportCycleLocationDetails)]
      ## its `modules`, never empty
    of ekFileIo: vFileIo*: FileIoError
    of ekGleamModuleWouldOverwriteStandardErlangModule:
      vGleamModuleWouldOverwriteStandardErlangModule*:
        ErrorGleamModuleWouldOverwriteStandardErlangModule
    of ekIncompatibleCompilerVersion:
      vIncompatibleCompilerVersion*: ErrorIncompatibleCompilerVersion
    of ekGzip: vGzip*: string ## The gzip library's error.
    of ekLspMessageSendFailed: vLspMessageSendFailed*: string ## `error`
    of ekLspMessageReceiveFailed: vLspMessageReceiveFailed*: string ## `error`

  CompileFailure* = object of CatchableError
    ## Raised inside the build for upstream's `Err(error)` (porting guide:
    ## exceptions inside a module, values outside).
    error*: Error

proc writeCycle(buffer: var string, cycle: openArray[string]) =
  buffer.add "\n    ┌─────┐\n"
  for index, name in cycle:
    if index != 0:
      buffer.add "    │     ↓\n"
    buffer.add "    │     "
    buffer.add name
    buffer.add '\n'
  buffer.add "    └─────┘\n"

func erroringModule*(self: SkipReason): string =
  case self.kind
  of srDependencyHasError: self.vDependencyHasError
  of srDependencyWasSkipped: self.vDependencyWasSkipped.erroringModule

proc toDiagnostics*(self: Error): seq[Diagnostic] =
  ## `Error::to_diagnostics`, for the variants ported so far.
  case self.kind
  of ekParse:
    @[parseErrorToDiagnostic(self.vParse.path, self.vParse.src, self.vParse.error)]
  of ekType:
    var failed: seq[FailedModule]
    for m in self.vType.failedModules.values: failed.add m
    typeErrorDiagnostics(failed)
  of ekDuplicateModule:
    let e = self.vDuplicateModule
    # If the conflicting modules come from the same package just
    # showing the same package name twice is not all that useful.
    # So we will show the path to each one!
    let shouldShowPath = e.first.packageName == e.second.packageName
    func formatOrigin(origin: DefinedModuleOrigin): string =
      if shouldShowPath: "at " & origin.path
      else: "by the package " & origin.packageName
    let text = "The module `" & e.module & "` is defined multiple times.\n\n" &
      "It is first defined " & formatOrigin(e.first) & "\n" &
      "It is defined a second time " & formatOrigin(e.second)
    @[Diagnostic(title: "Duplicate module", text: text, level: Level.Error)]
  of ekDuplicateSourceFile:
    @[Diagnostic(title: "Duplicate Source file",
      text: "The file `" & self.vDuplicateSourceFile & "` is defined multiple times.",
      level: Level.Error)]
  of ekDuplicateNativeErlangModule:
    let e = self.vDuplicateNativeErlangModule
    let text = &"""The native Erlang module `{e.module}` is defined multiple times.

First:  {e.first}
Second: {e.second}

Erlang modules must have unique names regardless of the subfolders where their
`.erl` files are located."""
    @[Diagnostic(title: "Duplicate native Erlang module", text: text,
      hint: some("Rename one of the native Erlang modules and try again."),
      level: Level.Error)]
  of ekClashingGleamModuleAndNativeFileName:
    let e = self.vClashingGleamModuleAndNativeFileName
    let text = &"""The Gleam module `{e.module}` is clashing with a native file
with the same name:

    Gleam module: {e.gleamFile}
    Native file:  {e.nativeFile}

This is a problem because the Gleam module would be compiled to a file with the
same name and extension, unintentionally overwriting the native file."""
    @[Diagnostic(title: "Gleam module clashes with native file", text: text,
      hint: some("Consider renaming one of the files, such as by " &
        "adding an `_ffi` suffix to the native file's name, and trying again."),
      level: Level.Error)]
  of ekImportCycle:
    let modules = self.vImportCycle
    let firstLocation = modules[0][1]
    var restLocations: seq[ExtraLabel]
    for (_, l) in modules[1 .. ^1]:
      restLocations.add ExtraLabel(
        label: Label(text: some("Imported here"), span: l.location),
        srcInfo: some((src: l.src, path: l.path)))
    var text = "The import statements for these modules form a cycle:\n"
    var modNames: seq[string]
    for m in modules: modNames.add m[0]
    writeCycle(text, modNames)
    text.add wrap("Gleam doesn't support dependency cycles like these, " &
      "please break the cycle to continue.")
    @[Diagnostic(title: "Import cycle", text: text, level: Level.Error,
      location: some(Location(
        label: Label(text: some("Imported here"), span: firstLocation.location),
        path: firstLocation.path, src: firstLocation.src, extraLabels: restLocations)))]
  of ekFileIo:
    @[Diagnostic(title: "File IO failure", text: fileIoText(self.vFileIo), level: Level.Error)]
  of ekGleamModuleWouldOverwriteStandardErlangModule:
    let e = self.vGleamModuleWouldOverwriteStandardErlangModule
    @[Diagnostic(title: "Erlang module name collision",
      text: wrap(&"""The module `{e.path}` compiles to an Erlang module named `{e.name}`.

By default Erlang includes a module with the same name so if we were to compile and load your module it would overwrite the Erlang one, potentially causing confusing errors and crashes."""),
      level: Level.Error, hint: some("Rename this module and try again."))]

  of ekIncompatibleCompilerVersion:
    let e = self.vIncompatibleCompilerVersion
    @[Diagnostic(title: "Incompatible Gleam version",
      text: "The package `" & e.package & "` requires a Gleam version satisfying " &
        e.requiredVersion & " but you are using v" & e.gleamVersion & ".",
      level: Level.Error)]

  of ekGzip:
    @[Diagnostic(title: "Gzip compression failure",
      text: "There was a problem when applying gzip compression.\n\n" &
        "This was error from the gzip library:\n\n    " & self.vGzip,
      level: Level.Error)]

  of ekLspMessageSendFailed:
    @[Diagnostic(title: "Failed to send LSP message",
      text: wrap("An error occurred when the Gleam language server " &
        "attempted to send a message to the client:\n\n    " & self.vLspMessageSendFailed &
        "\n\nIs your editor still running and connected to the language server?"),
      level: Level.Error)]

  of ekLspMessageReceiveFailed:
    @[Diagnostic(title: "Failed to send LSP message",
      text: wrap("An error occurred when the Gleam language server " &
        "attempted to receive a message from the client:\n\n    " &
        self.vLspMessageReceiveFailed &
        "\n\nIs your editor still running and connected to the language server?"),
      level: Level.Error)]

proc skippedFilesDiagnostics*(self: Error): Table[string, Diagnostic] =
  ## `Error::skipped_files_diagnostics`: for each module skipped because an
  ## import has errors, a diagnostic on that import.
  if self.kind != ekType: return
  for skipped in self.vType.skippedModules:
    let text = case skipped.reason.kind
      of srDependencyHasError:
        "The current module cannot be analysed because this imported module has errors."
      of srDependencyWasSkipped:
        "The current module cannot be analysed because this imported module depends on the `" &
          skipped.reason.vDependencyWasSkipped.erroringModule & "` module, which has errors."
    result[skipped.path] = Diagnostic(title: "Imported module with errors", text: wrap(text),
      level: Level.Error,
      location: some(Location(src: skipped.code, path: skipped.path,
                              label: Label(text: none(string), span: skipped.location))),
      hint: some("fix the errors in the `" & skipped.reason.erroringModule & "` module first."))

proc pretty*(self: Error, buffer: Buffer) =
  ## `Error::pretty`: each diagnostic, then an empty line.
  for diagnostic in self.toDiagnostics:
    diagnostic.write(buffer)
    buffer.write "\n"

proc prettyString*(self: Error): string =
  let buffer = Buffer.noColor
  self.pretty(buffer)
  buffer.asString

proc compileFailure*(error: Error): ref CompileFailure =
  (ref CompileFailure)(msg: $error.kind, error: error)
proc dependencyErrorDiagnostics*(error: DependencyError): seq[Diagnostic] =
  ## Upstream: the arms `Error::IncompatibleLockedVersion`,
  ## `Error::DependencyResolutionError` and
  ## `Error::DependencyResolutionNoSolution` of `Error::to_diagnostics`.
  case error.kind
  of deIncompatibleLockedVersion:
    let text = "There is an incompatiblity between a version specified in\n" &
      "manifest.toml and a version range specified in gleam.toml:\n\n    " &
      error.vIncompatibleLockedVersion.error
    @[Diagnostic(title: "Incompatible locked version", text: text, level: Level.Error)]
  of deDependencyResolutionError:
    @[Diagnostic(title: "Dependency resolution failed",
      text: wrap(error.vDependencyResolutionError), level: Level.Error)]
  of deDependencyResolutionNoSolution:
    let failure = error.vDependencyResolutionNoSolution
    let text = wrap(newDerivationTreePrinter(failure.rootPackageName, failure.derivationTree).print())
    @[Diagnostic(title: "Dependency resolution failed", text: text, level: Level.Error)]

proc prettyDependencyErrorString*(error: DependencyError): string =
  ## Upstream: `Error::pretty_string`, for the errors of dependency
  ## resolution. Each diagnostic, then an empty line.
  let buffer = Buffer.noColor
  for diagnostic in dependencyErrorDiagnostics(error):
    diagnostic.write(buffer)
    buffer.write "\n"
  buffer.asString
