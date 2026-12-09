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
## `DependencyResolutionError`, `DependencyResolutionNoSolution`, together
## the variant `DependencyResolution`), and the
## `Error` enum with the variants the package compiler raises (file IO is in
## error/file_io.nim), `Gzip`, `LspMessageSendFailed`,
## `LspMessageReceiveFailed`, `ExpandTar`, `DownloadPackageError`, `Http` (for
## the Hex client) and `skipped_files_diagnostics` (for the
## language server). Its other variants come with the stages that raise
## them.

import std/[options, strformat, strutils, tables]
import ./[build, diagnostic, rust_debug, rust_enum, src_span, termcolor]
import std/[algorithm, sequtils]
when defined(posix):
  import std/posix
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
    ekPackageCycle
    ekShellCommand
    ekForbiddenWarnings
    ekUnsupportedBuildTool
    ekShellProgramNotFound
    ekCouldNotCreateTempFile
    ekGzip
    ekLspMessageSendFailed
    ekLspMessageReceiveFailed
    ekExpandTar
    ekDownloadPackageError
    ekHttp
    ekHex
    ekHexSessionRevoked
    ekIncorrectHexOneTimePassword
    ekDependencyResolution
    ekGitDependencyPathNotFound
    ekDuplicateDependency
    ekPackagesToUpdateNotExist
    ekRemovedPackagesNotExist
    ekCannotAddSelfAsDependency
    ekAddTar
    ekTarFinish
    ekZipAdd
    ekMissingHexPublishFields
    ekPublishNonHexDependencies
    ekCannotPublishTodo
    ekCannotPublishEcho
    ekCannotPublishEmptyModules
    ekCannotPublishWithInvalidReadme
    ekHexPackageSquatting
    ekCannotPublishWithDefaultMain
    ekCannotPublishWrongVersion
    ekHexPublishReplaceRequired
    ekHexPublishAccessDenied
    ekFailedToEncryptLocalHexApiKey
    ekFailedToDecryptLocalHexApiKey
    ekFailedToOpenDocs
    ekTarPathOutsideOfProjectRoot
    ekAddedDependenciesAreAlreadyDevDependencies
    ekAddedDevDependenciesAreAlreadyDependencies
    ekProvidedDependencyConflict
    ekWrongDependencyProvided
    ekInvalidVersionFormat
    ekInvalidModuleName
    ekModuleDoesNotExist
    ekModuleDoesNotHaveMainFunction
    ekMainFunctionIsPrivate
    ekMainFunctionHasWrongArity
    ekMainFunctionDoesNotSupportTarget
    ekUnableToFindProjectRoot
    ekInvalidRuntime
    ekFormat
    ekStandardIo
    ekDocumentationPageOutsidePackage
    ekInvalidProjectName
    ekOutputFilesAlreadyExist
    ekGitInitialization
    ekUnknownImport
    ekNonUtf8Path
    ekZipFinish
    ekProjectRootAlreadyExist
    ekVersionDoesNotMatch
    ekDependencyCanonicalizationFailed
    ekJavaScriptPreludeRequired
    ekCannotPublishLeakedInternalType
    ekCorruptManifest

  InvalidProjectNameReason* = enum
    ipnFormat
    ipnFormatNotLowercase
    ipnGleamPrefix
    ipnErlangReservedWord
    ipnErlangStandardLibraryModule
    ipnGleamReservedWord
    ipnGleamReservedModule

  ErrorInvalidProjectName* = object of StructVariant
    name*: string
    reason*: InvalidProjectNameReason

  ErrorDownloadPackageError* = object of StructVariant
    packageName*: string
    packageVersion*: string
    error*: string

  ErrorModuleDoesNotExist* = object of StructVariant
    module*: string
    suggestion*: Option[string]

  ErrorModuleDoesNotHaveMainFunction* = object of StructVariant
    module*: string
    origin*: Origin

  ErrorAddTar* = object of StructVariant
    path*, err*: string

  ErrorZipAdd* = object of StructVariant
    path*, error*: string

  ErrorMissingHexPublishFields* = object of StructVariant
    descriptionMissing*, licenceMissing*: bool

  InvalidReadmeReason* = enum
    irrMissing, irrEmpty, irrDefault

  SmallVersion* = object
    ## A version cut to bytes, as upstream keeps it in errors.
    major*, minor*, patch*: uint8

  ErrorCannotPublishWrongVersion* = object of StructVariant
    minimumRequiredVersion*, wrongfullyAllowedVersion*: SmallVersion

  ErrorMainFunctionHasWrongArity* = object of StructVariant
    module*: string
    arity*: int

  ErrorMainFunctionDoesNotSupportTarget* = object of StructVariant
    module*: string
    target*: Target

  ErrorInvalidRuntime* = object of StructVariant
    target*: Target
    invalidRuntime*: Runtime

  Unformatted* = object
    ## `Unformatted`: a file `gleam format` would change.
    source*: string
    destination*: string
    input*: string
    output*: string

  StandardIoAction* = enum
    siaRead
    siaWrite

  ErrorHexPublishAccessDenied* = object of StructVariant
    name*: string
    version*: string

  ErrorFailedToOpenDocs* = object of StructVariant
    path*: string
    error*: string

  UnknownImportDetails* = object
    module*: string
    location*: SrcSpan
    path*: string
    src*: string
    modules*: seq[string]

  ErrorUnknownImport* = object of StructVariant
    `import`*: string
    details*: ref UnknownImportDetails ## boxed upstream too

  ErrorVersionDoesNotMatch* = object of StructVariant
    tomlVer*: string
    appVer*: string

  ErrorStandardIo* = object of StructVariant
    action*: StandardIoAction
    err*: Option[string] ## `std_io_error_kind_text` of the error kind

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

  ShellCommandFailureReasonKind* = enum
    scfrUnknown ## When we don't have any context about the failure
    scfrIoError ## When the actual running of the command failed for some reason.
    scfrShellCommandError ## When the shell command returned an error status

  ShellCommandFailureReason* = object
    case kind*: ShellCommandFailureReasonKind
    of scfrUnknown: discard
    of scfrIoError: vIoError*: string
      ## upstream holds a `std::io::ErrorKind`; here, the text
      ## `std_io_error_kind_text` gives for it
    of scfrShellCommandError: vShellCommandError*: string

  ErrorShellCommand* = object of StructVariant
    program*: string
    reason*: ShellCommandFailureReason

  Distro* = enum
    dsUbuntu
    dsDebian
    dsOther

  OSKind* = enum
    osLinux
    osMacOS
    osWindows
    osOther

  OS* = object
    case kind*: OSKind
    of osLinux: vLinux*: Distro
    else: discard

  ErrorProvidedDependencyConflict* = object of StructVariant
    package*: string
    source1*: string
    source2*: string

  ErrorGitDependencyPathNotFound* = object of StructVariant
    package*, path*, repo*: string
  ErrorWrongDependencyProvided* = object of StructVariant
    path*: string
    expected*: string
    found*: string

  ErrorInvalidVersionFormat* = object of StructVariant
    input*: string
    error*: string

  ErrorShellProgramNotFound* = object of StructVariant
    program*: string
    os*: OS

  ErrorUnsupportedBuildTool* = object of StructVariant
    package*: string
    buildTools*: seq[string]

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
    of ekPackageCycle: vPackageCycle*: seq[string] ## its `packages`
    of ekShellCommand: vShellCommand*: ErrorShellCommand
    of ekForbiddenWarnings: vForbiddenWarnings*: int ## its `count`
    of ekUnsupportedBuildTool: vUnsupportedBuildTool*: ErrorUnsupportedBuildTool
    of ekShellProgramNotFound: vShellProgramNotFound*: ErrorShellProgramNotFound
    of ekCouldNotCreateTempFile: vCouldNotCreateTempFile*: string ## its `error`
    of ekGzip: vGzip*: string ## The gzip library's error.
    of ekLspMessageSendFailed: vLspMessageSendFailed*: string ## `error`
    of ekLspMessageReceiveFailed: vLspMessageReceiveFailed*: string ## `error`
    of ekExpandTar: vExpandTar*: string ## its `error`: the tar library's
    of ekDownloadPackageError: vDownloadPackageError*: ErrorDownloadPackageError
    of ekHttp: vHttp*: string ## The HTTP client's error.
    of ekHex: vHex*: string ## The Hex client library's error.
    of ekHexSessionRevoked, ekIncorrectHexOneTimePassword: discard
    of ekDependencyResolution: vDependencyResolution*: DependencyError
      ## upstream's `IncompatibleLockedVersion`, `DependencyResolutionError`
      ## and `DependencyResolutionNoSolution`, as `dependency.nim` returns them
    of ekGitDependencyPathNotFound: vGitDependencyPathNotFound*: ErrorGitDependencyPathNotFound
    of ekDuplicateDependency: vDuplicateDependency*: string ## the package's name
    of ekPackagesToUpdateNotExist: vPackagesToUpdateNotExist*: seq[string]
    of ekRemovedPackagesNotExist: vRemovedPackagesNotExist*: seq[string]
    of ekCannotAddSelfAsDependency: vCannotAddSelfAsDependency*: string ## the name
    of ekAddTar: vAddTar*: ErrorAddTar
    of ekTarFinish: vTarFinish*: string
    of ekZipAdd: vZipAdd*: ErrorZipAdd
    of ekMissingHexPublishFields: vMissingHexPublishFields*: ErrorMissingHexPublishFields
    of ekPublishNonHexDependencies: vPublishNonHexDependencies*: string ## the package
    of ekCannotPublishTodo: vCannotPublishTodo*: seq[string] ## the unfinished modules
    of ekCannotPublishEcho: vCannotPublishEcho*: seq[string]
    of ekCannotPublishEmptyModules: vCannotPublishEmptyModules*: seq[string]
    of ekCannotPublishWithInvalidReadme: vCannotPublishWithInvalidReadme*: InvalidReadmeReason
    of ekHexPackageSquatting: discard
    of ekCannotPublishWithDefaultMain: vCannotPublishWithDefaultMain*: string ## package_name
    of ekCannotPublishWrongVersion: vCannotPublishWrongVersion*: ErrorCannotPublishWrongVersion
    of ekHexPublishReplaceRequired: vHexPublishReplaceRequired*: string ## the version
    of ekHexPublishAccessDenied: vHexPublishAccessDenied*: ErrorHexPublishAccessDenied
    of ekFailedToEncryptLocalHexApiKey: vFailedToEncryptLocalHexApiKey*: string ## `detail`
    of ekFailedToDecryptLocalHexApiKey: discard
    of ekFailedToOpenDocs: vFailedToOpenDocs*: ErrorFailedToOpenDocs
    of ekTarPathOutsideOfProjectRoot: vTarPathOutsideOfProjectRoot*: string ## the path
    of ekAddedDependenciesAreAlreadyDevDependencies:
      vAddedDependenciesAreAlreadyDevDependencies*: seq[string]
    of ekAddedDevDependenciesAreAlreadyDependencies:
      vAddedDevDependenciesAreAlreadyDependencies*: seq[string]
    of ekProvidedDependencyConflict: vProvidedDependencyConflict*: ErrorProvidedDependencyConflict
    of ekWrongDependencyProvided: vWrongDependencyProvided*: ErrorWrongDependencyProvided
    of ekInvalidVersionFormat: vInvalidVersionFormat*: ErrorInvalidVersionFormat
    of ekInvalidModuleName: vInvalidModuleName*: string ## its `module`
    of ekModuleDoesNotExist: vModuleDoesNotExist*: ErrorModuleDoesNotExist
    of ekModuleDoesNotHaveMainFunction:
      vModuleDoesNotHaveMainFunction*: ErrorModuleDoesNotHaveMainFunction
    of ekMainFunctionIsPrivate: vMainFunctionIsPrivate*: string ## its `module`
    of ekMainFunctionHasWrongArity: vMainFunctionHasWrongArity*: ErrorMainFunctionHasWrongArity
    of ekMainFunctionDoesNotSupportTarget:
      vMainFunctionDoesNotSupportTarget*: ErrorMainFunctionDoesNotSupportTarget
    of ekUnableToFindProjectRoot: vUnableToFindProjectRoot*: string ## its `path`
    of ekInvalidRuntime: vInvalidRuntime*: ErrorInvalidRuntime
    of ekFormat: vFormat*: seq[Unformatted] ## its `problem_files`
    of ekStandardIo: vStandardIo*: ErrorStandardIo
    of ekDocumentationPageOutsidePackage:
      vDocumentationPageOutsidePackage*: string ## its `path`
    of ekInvalidProjectName: vInvalidProjectName*: ErrorInvalidProjectName
    of ekOutputFilesAlreadyExist: vOutputFilesAlreadyExist*: seq[string] ## its `file_names`
    of ekGitInitialization: vGitInitialization*: string ## its `error`
    of ekUnknownImport: vUnknownImport*: ErrorUnknownImport
    of ekNonUtf8Path: vNonUtf8Path*: string ## its `path`, as `to_string_lossy` shows it
    of ekZipFinish: vZipFinish*: string ## the zip writer's error
    of ekProjectRootAlreadyExist: vProjectRootAlreadyExist*: string ## its `path`
    of ekVersionDoesNotMatch: vVersionDoesNotMatch*: ErrorVersionDoesNotMatch
    of ekDependencyCanonicalizationFailed: vDependencyCanonicalizationFailed*: string ## package
    of ekJavaScriptPreludeRequired, ekCorruptManifest: discard
    of ekCannotPublishLeakedInternalType: vCannotPublishLeakedInternalType*: seq[string]
      ## its `unfinished` modules

  CompileFailure* = object of CatchableError
    ## Raised inside the build for upstream's `Err(error)` (porting guide:
    ## exceptions inside a module, values outside).
    error*: Error

func fromHexpm*(_: typedesc[SmallVersion], version: Version): SmallVersion =
  ## `SmallVersion::from_hexpm`: each part cut to a byte (`as u8`).
  SmallVersion(major: uint8(version.major and 0xff), minor: uint8(version.minor and 0xff),
               patch: uint8(version.patch and 0xff))

func `$`*(self: SmallVersion): string =
  ## `to_semver_string`.
  $self.major & "." & $self.minor & "." & $self.patch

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

func commaSeparatedList(items: openArray[string]): string =
  case items.len
  of 0: ""
  of 2: items[0] & " and " & items[1]
  else:
    if items.len == 1: items[0]
    else: items[0 ..< ^1].join(", ") & ", and " & items[^1]

proc dependencyErrorDiagnostics*(error: DependencyError): seq[Diagnostic]

func formatInvalidProjectNameError*(name: string, reason: InvalidProjectNameReason,
                                   withSuggestion: Option[string]): string =
  let reasonMessage = case reason
    of ipnErlangReservedWord: "is a reserved word in Erlang."
    of ipnErlangStandardLibraryModule: "is a standard library module in Erlang."
    of ipnGleamReservedWord: "is a reserved word in Gleam."
    of ipnGleamReservedModule: "is a reserved module name in Gleam."
    of ipnFormatNotLowercase:
      "does not have the correct format. Project names may only contain lowercase letters."
    of ipnFormat:
      "does not have the correct format. Project names must start with a lowercase letter " &
        "and may only contain lowercase letters, numbers and underscores."
    of ipnGleamPrefix:
      "has the reserved prefix `gleam_`. This prefix is intended for official Gleam " &
        "packages only."
  if withSuggestion.isSome:
    wrap("We were not able to create your project as `" & name & "` " & reasonMessage &
      "\n\nWould you like to name your project '" & withSuggestion.get & "' instead?")
  else:
    wrap("We were not able to create your project as `" & name & "` " & reasonMessage &
      "\n\nPlease try again with a different project name.")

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
  of ekPackageCycle:
    var text = "The dependencies for these packages form a cycle:\n"
    writeCycle(text, self.vPackageCycle)
    text.add wrap("Gleam doesn't support dependency cycles like these, " &
      "please break the cycle to continue.")
    @[Diagnostic(title: "Dependency cycle", text: text, level: Level.Error)]
  of ekShellCommand:
    let e = self.vShellCommand
    let text =
      case e.reason.kind
      of scfrUnknown:
        &"There was a problem when running the shell command `{e.program}`."
      of scfrIoError:
        &"""There was a problem when running the shell command `{e.program}`.

The error from the shell command library was:

    {e.reason.vIoError}"""
      of scfrShellCommandError:
        &"""There was a problem when running the shell command `{e.program}`.

The error from the shell command was:

    {e.reason.vShellCommandError}"""
    @[Diagnostic(title: "Shell command failure", text: text, level: Level.Error)]
  of ekForbiddenWarnings:
    let count = self.vForbiddenWarnings
    let wordWarning = if count == 1: "warning" else: "warnings"
    @[Diagnostic(title: &"{count} {wordWarning} generated.",
      text: "Your project was compiled with the `--warnings-as-errors` flag.\n" &
        "Fix the warnings and try again.",
      level: Level.Error)]
  of ekUnsupportedBuildTool:
    let e = self.vUnsupportedBuildTool
    var tools = "["
    for i, tool in e.buildTools:
      if i > 0: tools.add ", "
      tools.add rustString(tool)
    tools.add "]"
    @[Diagnostic(title: "Unsupported build tool",
      text: wrap(&"""The package `{e.package}` cannot be built as it does not use a build tool supported by Gleam. It uses {tools}.

If you would like us to support this package please let us know by opening an issue in our tracker: https://github.com/gleam-lang/gleam/issues"""),
      level: Level.Error)]

  of ekShellProgramNotFound:
    let program = self.vShellProgramNotFound.program
    let os = self.vShellProgramNotFound.os
    var text = &"The program `{program}` was not found. Is it installed?"

    case os.kind
    of osMacOS:
      func brewInstall(name, pkg: string): string =
        &"\n\nYou can install {name} via homebrew: brew install {pkg}"
      case program
      of "erl", "erlc", "escript": text.add brewInstall("Erlang", "erlang")
      of "rebar3": text.add brewInstall("Rebar3", "rebar3")
      of "deno": text.add brewInstall("Deno", "deno")
      of "elixir": text.add brewInstall("Elixir", "elixir")
      of "node": text.add brewInstall("Node.js", "node")
      of "bun": text.add brewInstall("Bun", "oven-sh/bun/bun")
      of "git": text.add brewInstall("Git", "git")
      else: discard
    of osLinux:
      func aptInstall(name, pkg: string): string =
        &"\n\nYou can install {name} via apt: sudo apt install {pkg}"
      case os.vLinux
      of dsUbuntu, dsDebian:
        case program
        of "elixir": text.add aptInstall("Elixir", "elixir")
        of "git": text.add aptInstall("Git", "git")
        else: discard
      of dsOther: discard
    of osWindows, osOther: discard

    text.add '\n'

    case program
    of "erl", "erlc", "escript": text.add "\n" & """
Documentation for installing Erlang can be viewed here:
https://gleam.run/getting-started/installing/"""
    of "rebar3": text.add "\n" & """
Documentation for installing Rebar3 can be viewed here:
https://rebar3.org/docs/getting-started/"""
    of "deno": text.add "\n" & """
Documentation for installing Deno can be viewed here:
https://docs.deno.com/runtime/getting_started/installation/"""
    of "elixir": text.add "\n" & """
Documentation for installing Elixir can be viewed here:
https://elixir-lang.org/install.html"""
    of "node": text.add "\n" & """
Documentation for installing Node.js via package manager can be viewed here:
https://nodejs.org/en/download/package-manager/all/"""
    of "bun": text.add "\n" & """
Documentation for installing Bun can be viewed here:
https://bun.sh/docs/installation/"""
    of "git": text.add "\n" & """
Documentation for installing Git can be viewed here:
https://git-scm.com/book/en/v2/Getting-Started-Installing-Git"""
    else: discard

    @[Diagnostic(title: "Program not found", text: text, level: Level.Error)]
  of ekCouldNotCreateTempFile:
    @[Diagnostic(title: "File IO failure",
      text: wrap("Could not create temporary file:\n\n\t" & self.vCouldNotCreateTempFile),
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

  of ekExpandTar:
    @[Diagnostic(title: "Failure opening tar archive",
      text: "There was a problem when attempting to expand a to a tar archive.\n\n" &
        "This was error from the tar library:\n\n    " & self.vExpandTar,
      level: Level.Error)]

  of ekDownloadPackageError:
    let e = self.vDownloadPackageError
    @[Diagnostic(title: "Failed to download package",
      text: "A problem was encountered when downloading `" & e.packageName & "` " &
        e.packageVersion & ".\nThe error from the package manager client was:\n\n    " & e.error,
      level: Level.Error)]

  of ekHttp:
    @[Diagnostic(title: "HTTP error",
      text: "A HTTP request failed.\nThe error from the HTTP client was:\n\n    " & self.vHttp,
      level: Level.Error)]

  of ekHex:
    @[Diagnostic(title: "Hex API failure",
      text: "There was a problem when using the Hex API.\n\n" &
        "This was error from the Hex client library:\n\n    " & self.vHex,
      level: Level.Error)]

  of ekHexSessionRevoked:
    @[Diagnostic(title: "Hex session revoked",
      text: "Your Hex session has been revoked or has expired.\n\n" &
        "You'll need to re-authenticate to continue using Hex.",
      hint: some("Run 'gleam hex authenticate' to log in again."),
      level: Level.Error)]

  of ekIncorrectHexOneTimePassword:
    @[Diagnostic(title: "Incorrect two-factor authentication code",
      text: """That two-factor authentication code was rejected by Hex, please try again.

If you need to reconfigure your Hex two-factor security it can be done
via the Hex website: https://hex.pm/dashboard/security
""",
      level: Level.Error)]

  of ekDependencyResolution:
    dependencyErrorDiagnostics(self.vDependencyResolution)

  of ekGitDependencyPathNotFound:
    let e = self.vGitDependencyPathNotFound
    @[Diagnostic(title: "Git dependency path not found",
      text: "The path `" & e.path & "` does not exist in the git repository `" & e.repo &
        "` for package `" & e.package & "`.",
      level: Level.Error)]

  of ekDuplicateDependency:
    @[Diagnostic(title: "Dependency duplicated",
      text: "The package `" & self.vDuplicateDependency & "` is specified in both the " &
        "dependencies and\ndev_dependencies sections of the gleam.toml file.",
      level: Level.Error)]

  of ekRemovedPackagesNotExist:
    var listed: seq[string]
    for p in self.vRemovedPackagesNotExist: listed.add "  - " & p
    @[Diagnostic(title: "Package not found",
      text: "These packages are not dependencies of your package so they could not\n" &
        "be removed.\n\n" & listed.join("\n") & "\n",
      level: Level.Error)]

  of ekCannotAddSelfAsDependency:
    @[Diagnostic(title: "Dependency cycle",
      text: wrap("A package cannot depend on itself, so you cannot add `gleam add " &
        self.vCannotAddSelfAsDependency & "` in this project."),
      level: Level.Error)]

  of ekAddTar:
    @[Diagnostic(title: "Failure creating tar archive",
      text: wrap("There was a problem when attempting to add the file " & self.vAddTar.path &
        " to a tar archive.\n\nThis was error from the tar library:\n\n    " & self.vAddTar.err),
      level: Level.Error)]

  of ekZipAdd:
    @[Diagnostic(title: "Failure creating zip archive",
      text: wrap("There was a problem when attempting to add the file " & self.vZipAdd.path &
        " to a zip archive.\n\nThis was error from the zip library:\n\n    " & self.vZipAdd.error),
      level: Level.Error)]

  of ekTarFinish:
    @[Diagnostic(title: "Failure creating tar archive",
      text: "There was a problem when creating a tar archive.\n\n" &
        "This was error from the tar library:\n\n    " & self.vTarFinish,
      level: Level.Error)]

  of ekMissingHexPublishFields:
    let v = self.vMissingHexPublishFields
    var text = "Licence information and package description are required to publish a\n" &
      "package to Hex.\n"
    text.add(
      if v.descriptionMissing and v.licenceMissing:
        "Add the licences and description fields to your gleam.toml file.\n\n" &
          "description = \"\"\nlicences = [\"Apache-2.0\"]"
      elif v.descriptionMissing:
        "Add the description field to your gleam.toml file.\n\ndescription = \"\""
      else:
        "Add the licences field to your gleam.toml file.\n\nlicences = [\"Apache-2.0\"]")
    @[Diagnostic(title: "Missing required package fields", text: text, level: Level.Error)]

  of ekPublishNonHexDependencies:
    @[Diagnostic(title: "Unpublished dependencies",
      text: wrap("The package cannot be published to Hex because dependency `" &
        self.vPublishNonHexDependencies & "` is not a Hex dependency."),
      level: Level.Error)]

  of ekCannotPublishTodo, ekCannotPublishEcho:
    let modules = if self.kind == ekCannotPublishTodo: self.vCannotPublishTodo
                  else: self.vCannotPublishEcho
    var listed: seq[string]
    for name in modules: listed.add "  - " & name
    @[Diagnostic(title: "Cannot publish unfinished code",
      text:
        if self.kind == ekCannotPublishTodo:
          "These modules contain todo expressions and cannot be published:\n\n" &
            listed.join("\n") & "\n\nPlease remove them and try again.\n"
        else:
          "These modules contain echo expressions and cannot be published:\n\n" &
            listed.join("\n") &
            "\n\n`echo` is only meant for debug printing, please remove them and try again.\n",
      level: Level.Error)]

  of ekCannotPublishEmptyModules:
    var listed: seq[string]
    for name in self.vCannotPublishEmptyModules: listed.add "  - " & name
    @[Diagnostic(title: "Cannot publish empty modules",
      text: wrap("These modules contain no public definitions and cannot be published:\n\n" &
        listed.join("\n") & "\n\nPlease add public functions, types, or constants to " &
        "these modules, or remove them and try again."),
      level: Level.Error)]

  of ekCannotPublishWithInvalidReadme:
    case self.vCannotPublishWithInvalidReadme
    of irrDefault:
      @[Diagnostic(title: "Cannot publish with default README",
        text: "You appear to be attempting to publish a package with the default README\n" &
          "generated by the `gleam new` command. That is meant as a placeholder and a\n" &
          "published package should have its own carefully written README.\n",
        hint: some("Update your project's README to describe it before publishing"),
        level: Level.Error)]
    of irrMissing:
      @[Diagnostic(title: "Cannot publish with no README",
        text: "You appear to be attempting to publish a package with no README.\n" &
          "All published packages should have one.\n",
        hint: some("Add a README to your project before publishing."),
        level: Level.Error)]
    of irrEmpty:
      @[Diagnostic(title: "Cannot publish with empty README",
        text: "You appear to be attempting to publish a package with an empty README.\n" &
          "All published packages should have a non empty README.\n",
        hint: some("Update your project's README to describe it before publishing"),
        level: Level.Error)]

  of ekHexPackageSquatting:
    @[Diagnostic(title: "Invalid Hex package",
      text: "You appear to be attempting to reserve a name on Hex rather than publishing a\n" &
        "working package. This is against the Hex terms of service and can result in\n" &
        "package deletion or account suspension.\n",
      level: Level.Error)]

  of ekCannotPublishWithDefaultMain:
    @[Diagnostic(title: "Cannot publish with default main function",
      text: wrap("Packages with the default main function cannot be published\n\n" &
        "Remove or modify the main function that contains only:\n" &
        "    `io.println(\"Hello from " & self.vCannotPublishWithDefaultMain & "!\")`"),
      level: Level.Error)]

  of ekHexPublishReplaceRequired:
    @[Diagnostic(title: "Version already published",
      text: wrap("Version v" & self.vHexPublishReplaceRequired & " has already been published.\n" &
        "This release has been recently published so you can replace it " &
        "or you can publish it using a different version number"),
      hint: some("Please add the --replace flag if you want to replace the release."),
      level: Level.Error)]

  of ekHexPublishAccessDenied:
    let e = self.vHexPublishAccessDenied
    @[Diagnostic(title: "Access denied",
      text: wrap("You are not one of the maintainers of the " & e.name & " package, so " &
        "you cannot publish a new " & e.version & " version. Are you logged into the " &
        "correct account?\n\nIf you are trying to publish a new package then you will " &
        "need to pick another, as this one is already in use.\n"),
      level: Level.Error)]

  of ekFailedToEncryptLocalHexApiKey:
    @[Diagnostic(title: "Failed to encrypt data",
      text: wrap("A problem was encountered encrypting the local Hex API key with the " &
        "given password.\nThe error from the encryption library was:\n\n    " &
        self.vFailedToEncryptLocalHexApiKey),
      level: Level.Error)]

  of ekFailedToOpenDocs:
    let e = self.vFailedToOpenDocs
    @[Diagnostic(title: "Failed to open docs",
      text: "An error occurred while trying to open the docs:\n\n    " & e.path & "\n" &
        "\nThe error message from the library was:\n\n    " & e.error & "\n",
      level: Level.Error)]

  of ekFailedToDecryptLocalHexApiKey:
    @[Diagnostic(title: "Failed to decrypt local Hex API key",
      text: wrap("Unable to decrypt the local Hex API key with the given password.\n" &
        "Did you make a typo? Please try again."),
      hint: some("If you have forgotten your local password you can create a new one\n" &
        "with `gleam hex authenticate`."),
      level: Level.Error)]

  of ekCannotPublishWrongVersion:
    let v = self.vCannotPublishWrongVersion
    let minimum = $v.minimumRequiredVersion
    let allowed = $v.wrongfullyAllowedVersion
    @[Diagnostic(title: "Cannot publish package with wrong Gleam version range",
      text: wrap("Your package uses features that require at least v" & minimum & ".\n" &
        "But the Gleam version range specified in your `gleam.toml` would allow this " &
        "code to run on an earlier version like v" & allowed &
        ", resulting in compilation errors!"),
      hint: some("Remove the version constraint from your `gleam.toml` or update it to be:" &
        "\n\n    gleam = \">= " & minimum & "\""),
      level: Level.Error)]

  of ekTarPathOutsideOfProjectRoot:
    @[Diagnostic(title: "Cannot add path to tar archive",
      text: wrap("The path " & self.vTarPathOutsideOfProjectRoot & " is outside this Gleam " &
        "project, so we cannot safely add it to the archive for publishing. If we permitted " &
        "this then malicious actors could abuse this functionality to trick you into sharing " &
        "your private information.\n\nMove the file into your Gleam project and try again."),
      level: Level.Error)]

  of ekPackagesToUpdateNotExist:
    var listed: seq[string]
    for p in self.vPackagesToUpdateNotExist: listed.add "  - " & p
    @[Diagnostic(title: "Packages to update not found",
      text: "These packages are not dependencies of your package so they could not\n" &
        "be updated.\n\n" & listed.join("\n") & "\n",
      level: Level.Error)]

  of ekAddedDependenciesAreAlreadyDevDependencies:
    let packages = self.vAddedDependenciesAreAlreadyDevDependencies
    if packages.len == 1:
      @[Diagnostic(title: "Package is already a dev dependency",
        text: wrap(packages[0] & " is already a development dependency of this project."),
        hint: some("If you want to use this package as a regular dependency, you can move " &
          "it to the `dependencies` section of this project's `gleam.toml`."),
        level: Level.Error)]
    else:
      @[Diagnostic(title: "Packages are already dev dependencies",
        text: wrap(commaSeparatedList(packages) &
          " are already development dependencies of this project."),
        hint: some("If you want to use these packages as regular dependencies, you can " &
          "move them to the `dependencies` section of this project's `gleam.toml`."),
        level: Level.Error)]

  of ekAddedDevDependenciesAreAlreadyDependencies:
    let packages = self.vAddedDevDependenciesAreAlreadyDependencies
    if packages.len == 1:
      @[Diagnostic(title: "Package is already a dependency",
        text: wrap(packages[0] & " is already a dependency of this project."),
        hint: some("If you want to use this package as a development dependency only, you " &
          "can move it to the `dev_dependencies` section of this project's `gleam.toml`."),
        level: Level.Error)]
    else:
      @[Diagnostic(title: "Packages are already dependencies",
        text: wrap(commaSeparatedList(packages) & " are already dependencies of this project."),
        hint: some("If you want to use these packages as development dependencies only, " &
          "you can move them to the `dev_dependencies` section of this project's " &
          "`gleam.toml`."),
        level: Level.Error)]

  of ekProvidedDependencyConflict:
    let e = self.vProvidedDependencyConflict
    @[Diagnostic(title: "Conflicting provided dependencies",
      text: "The package `" & e.package & "` is provided as both `" & e.source1 & "` and `" &
        e.source2 & "`.",
      level: Level.Error)]

  of ekWrongDependencyProvided:
    let e = self.vWrongDependencyProvided
    @[Diagnostic(title: "Wrong dependency provided",
      text: "Expected package `" & e.expected & "` at path `" & e.path & "` but found `" &
        e.found & "` instead.",
      level: Level.Error)]

  of ekInvalidVersionFormat:
    let e = self.vInvalidVersionFormat
    @[Diagnostic(title: "Invalid version format",
      text: "I was unable to parse the version \"" & e.input &
        "\".\nThe error from the parser was:\n\n    " & e.error,
      level: Level.Error)]

  of ekInvalidModuleName:
    @[Diagnostic(title: "Invalid module name",
      text: "`" & self.vInvalidModuleName & """` is not a valid module name.
Module names can only contain lowercase letters, underscore, and
forward slash and must not end with a slash.""",
      level: Level.Error)]

  of ekModuleDoesNotExist:
    let e = self.vModuleDoesNotExist
    let hint =
      if e.suggestion.isSome: &"Did you mean `{e.suggestion.get}`?"
      else:
        # If the module ends with "_dev", it should be created in the "dev"
        # directory, if it ends with "_test", it should be created in the "test"
        # directory, and otherwise it should be created in "src" directory
        let directory =
          if e.module.endsWith("_dev"): "dev"
          elif e.module.endsWith("_test"): "test"
          else: "src"
        &"Try creating the file `{directory}/{e.module}.gleam`."
    @[Diagnostic(title: "Module does not exist",
      text: &"Module `{e.module}` was not found.",
      level: Level.Error, hint: some(hint))]

  of ekModuleDoesNotHaveMainFunction:
    let e = self.vModuleDoesNotHaveMainFunction
    @[Diagnostic(title: "Module does not have a main function",
      text: wrap(&"`{e.module}` does not have a main function so the module can not be run."),
      level: Level.Error,
      hint: some(&"Add a public `main` function to `{e.origin.folderName}/{e.module}.gleam`."))]

  of ekMainFunctionIsPrivate:
    let module = self.vMainFunctionIsPrivate
    @[Diagnostic(title: "Module does not have a public main function",
      text: wrap(&"`{module}` has a main function, but it is private, so it cannot be run."),
      level: Level.Error,
      hint: some(wrap(&"Make the `main` function in the `{module}` module public.")))]

  of ekMainFunctionDoesNotSupportTarget:
    let e = self.vMainFunctionDoesNotSupportTarget
    @[Diagnostic(title: "Target not supported",
      text: wrap(&"`{e.module}` has a main function, but it does not support the " &
        &"{e.target.asPresentableStr} target, so it cannot be run."),
      level: Level.Error)]

  of ekMainFunctionHasWrongArity:
    let e = self.vMainFunctionHasWrongArity
    @[Diagnostic(title: "Main function has wrong arity",
      text: wrap(&"`{e.module}.main` should take no arguments, but it takes {e.arity}."),
      level: Level.Error,
      hint: some("Change the function signature of main to `pub fn main() -> Nil`."))]

  of ekUnableToFindProjectRoot:
    @[Diagnostic(title: "Project not found",
      text: wrap("We were unable to find gleam.toml.\n\nWe searched in " &
        self.vUnableToFindProjectRoot & " and all parent directories."),
      level: Level.Error)]

  of ekInvalidRuntime:
    let e = self.vInvalidRuntime
    let hint = case e.target
      of tgJavaScript: "available runtimes for JavaScript are: node, deno."
      of tgErlang: "You can not set a runtime for Erlang. Did you mean to target JavaScript?"
    @[Diagnostic(title: "Invalid runtime for " & e.target.asPresentableStr,
      text: "Invalid runtime for " & e.target.asPresentableStr & " target: " &
        e.invalidRuntime.asPresentableStr,
      level: Level.Error, hint: some(hint))]

  of ekInvalidProjectName:
    let e = self.vInvalidProjectName
    @[Diagnostic(title: "Invalid project name",
      text: formatInvalidProjectNameError(e.name, e.reason, none(string)), level: Level.Error)]

  of ekOutputFilesAlreadyExist:
    let names = self.vOutputFilesAlreadyExist
    let (plural, conjugation, textFiles, textPronoun) =
      if names.len == 1: ("", "s", "this file", "it")
      else: ("s", "", "these files", "them")
    let fileList = names.mapIt("  - " & it).join("\n")
    @[Diagnostic(title: "File" & plural & " already exist" & conjugation & " in target directory",
      text: fileList & "\n\nIf you want to overwrite " & textFiles & ", delete " & textPronoun &
        " and run the command again.\n",
      level: Level.Error)]

  of ekGitInitialization:
    @[Diagnostic(title: "Failed to initialize git repository",
      text: "An error occurred while trying make a git repository for this project:\n\n    " &
        self.vGitInitialization,
      level: Level.Error)]

  of ekUnknownImport:
    let e = self.vUnknownImport
    let d = e.details
    @[Diagnostic(title: "Unknown import",
      text: wrap("The module `" & d.module & "` is trying to import the module `" & e.`import` &
        "`, but it cannot be found."),
      level: Level.Error,
      location: some(Location(
        label: Label(text: didYouMean(e.`import`, d.modules), span: d.location),
        path: d.path, src: d.src)))]

  of ekNonUtf8Path:
    @[Diagnostic(title: "Non UTF-8 Path Encountered",
      text: "Encountered a non UTF-8 path '" & self.vNonUtf8Path &
        "', but only UTF-8 paths are supported.",
      level: Level.Error)]

  of ekZipFinish:
    @[Diagnostic(title: "Failure creating zip archive",
      text: "There was a problem when creating a zip archive.\n\nThis was error from the " &
        "zip library:\n\n    " & self.vZipFinish,
      level: Level.Error)]

  of ekProjectRootAlreadyExist:
    @[Diagnostic(title: "Project folder already exists",
      text: "Project folder root:\n\n  " & self.vProjectRootAlreadyExist,
      level: Level.Error)]

  of ekVersionDoesNotMatch:
    let e = self.vVersionDoesNotMatch
    @[Diagnostic(title: "Version does not match",
      text: "The version in gleam.toml \"" & e.tomlVer & "\" does not match the version in\n" &
        "your app.src file \"" & e.appVer & "\".",
      level: Level.Error)]

  of ekDependencyCanonicalizationFailed:
    @[Diagnostic(title: "Failed to create canonical path",
      text: "Local package `" & self.vDependencyCanonicalizationFailed &
        "` has no canonical path",
      level: Level.Error)]

  of ekJavaScriptPreludeRequired:
    @[Diagnostic(title: "JavaScript prelude required",
      text: "The --javascript-prelude flag must be given when compiling to JavaScript.",
      level: Level.Error)]

  of ekCannotPublishLeakedInternalType:
    @[Diagnostic(title: "Cannot publish unfinished code",
      text: "These modules leak internal types in their public API and cannot be published:\n\n" &
        self.vCannotPublishLeakedInternalType.mapIt("  - " & it).join("\n") &
        "\n\nPlease make sure internal types do not appear in public functions and try again.\n",
      level: Level.Error)]

  of ekCorruptManifest:
    @[Diagnostic(title: "Corrupt manifest.toml",
      text: "The `manifest.toml` file is corrupt.",
      level: Level.Error,
      hint: some("Please run `gleam update` to fix it."))]

  of ekFormat:
    var files: seq[string]
    for formatted in self.vFormat: files.add "  - " & formatted.source
    files.sort()
    @[Diagnostic(title: "These files have not been formatted", text: files.join("\n") & "\n",
      level: Level.Error)]

  of ekStandardIo:
    let e = self.vStandardIo
    let err = if e.err.isSome:
        "\nThe error message from the stdio library was:\n\n    " & e.err.get & "\n"
      else: ""
    let action = case e.action
      of siaRead: "read from"
      of siaWrite: "write to"
    @[Diagnostic(title: "Standard IO failure",
      text: "An error occurred while trying to " & action & ":\n\n" & err,
      level: Level.Error)]

  of ekDocumentationPageOutsidePackage:
    @[Diagnostic(title: "Documentation page outside package directory",
      text: wrap("This documentation page source path falls outside " &
        "the package directory, so it could not be read.\n\n    " &
        self.vDocumentationPageOutsidePackage &
        "\n\nAll documentation pages files must be inside the package itself."),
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

func parseLinuxDistribution*(distro: string): Distro =
  case distro
  of "ubuntu": dsUbuntu
  of "debian": dsDebian
  else: dsOther

func parseOs*(os, distro: string): OS =
  case os
  of "macos": OS(kind: osMacOS)
  of "windows": OS(kind: osWindows)
  of "linux": OS(kind: osLinux, vLinux: parseLinuxDistribution(distro))
  else: OS(kind: osOther)

func stdIoErrorKindText*(errno: int32): string =
  ## `std_io_error_kind_text`, from the `errno` that Rust's `std::io::ErrorKind`
  ## is decoded from on Unix.
  when defined(posix):
    case errno
    of ENOENT: "Could not find the stdio stream"
    of EPERM, EACCES: "Permission was denied"
    of ECONNREFUSED: "Connection was refused"
    of ECONNRESET: "Connection was reset"
    of ECONNABORTED: "Connection was aborted"
    of ENOTCONN: "Was not connected"
    of EADDRINUSE: "The stream was already in use"
    of EADDRNOTAVAIL: "The stream was not available"
    of EPIPE: "The pipe was broken"
    of EEXIST: "A handle to the stream already exists"
    of EAGAIN: "This operation would block when it was requested not to"
    of EINVAL: "Some parameter was invalid"
    of ETIMEDOUT: "The operation timed out"
    of EINTR: "The operation was interrupted"
    else: "An unknown error occurred"
  else:
    "An unknown error occurred"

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
