## port-part-of: compiler-core/src/error.rs
## port-status: verified
## The variants of `Error` that no command of the reference can be made to return in a test
## (an import nobody can write, a path that is not UTF-8, a zip writer failing...): each is built
## with the values of tests/differential/crate_errors/src/main.rs, a driver over upstream's
## `gleam-core`, and its text must be what the driver printed with `Error::pretty_string`
## (tests/golden/crate_errors/cases.jsonl, recorded by run.sh there).
import std/[json, os, strutils, tables, unittest]
import ../src/gleam_in_nim/[error, dependency, src_span]

const golden = currentSourcePath().parentDir / "golden" / "crate_errors" / "cases.jsonl"

proc unknownImport(modules: seq[string]): Error =
  let details = new UnknownImportDetails
  details[] = UnknownImportDetails(module: "app", location: initSrcSpan(7, 20),
    path: "src/app.gleam", src: "import wibble/wobble\n\npub fn main() { Nil }\n",
    modules: modules)
  Error(kind: ekUnknownImport,
    vUnknownImport: ErrorUnknownImport(`import`: "wibble/wobble", details: details))

proc cases(): Table[string, Error] =
  result["UnknownImport"] = unknownImport(@["wibble/wobbles", "gleam/io"])
  result["UnknownImportNoSuggestion"] = unknownImport(@["gleam/io", "gleam/list"])
  result["NonUtf8Path"] = Error(kind: ekNonUtf8Path, vNonUtf8Path: "/home/user/project")
  result["ZipFinish"] = Error(kind: ekZipFinish, vZipFinish: "invalid archive")
  result["ProjectRootAlreadyExist"] =
    Error(kind: ekProjectRootAlreadyExist, vProjectRootAlreadyExist: "my_project")
  result["VersionDoesNotMatch"] = Error(kind: ekVersionDoesNotMatch,
    vVersionDoesNotMatch: ErrorVersionDoesNotMatch(tomlVer: "1.0.0", appVer: "1.0.1"))
  result["DependencyCanonicalizationFailed"] = Error(kind: ekDependencyCanonicalizationFailed,
    vDependencyCanonicalizationFailed: "wibble")
  result["JavaScriptPreludeRequired"] = Error(kind: ekJavaScriptPreludeRequired)
  result["CannotPublishLeakedInternalType"] = Error(kind: ekCannotPublishLeakedInternalType,
    vCannotPublishLeakedInternalType: @["app/one", "app/two"])
  result["CorruptManifest"] = Error(kind: ekCorruptManifest)
  # Upstream's IncompatibleLockedVersion and DependencyResolutionError are one variant of
  # the port's Error, holding dependency.nim's DependencyError.
  result["IncompatibleLockedVersion"] = Error(kind: ekDependencyResolution,
    vDependencyResolution: DependencyError(kind: deIncompatibleLockedVersion,
      vIncompatibleLockedVersion: ErrorIncompatibleLockedVersion(
        error: "An incompatible version of wibble is locked")))
  result["DependencyResolutionError"] = Error(kind: ekDependencyResolution,
    vDependencyResolution: DependencyError(kind: deDependencyResolutionError,
      vDependencyResolutionError: "An error occurred while choosing the version of wibble: boom"))

suite "crate errors":
  let errors = cases()
  for line in readFile(golden).splitLines:
    if line.len == 0: continue
    let row = parseJson(line)
    let name = row["name"].getStr
    test name:
      check name in errors
      if name in errors:
        check errors[name].prettyString == row["pretty"].getStr
