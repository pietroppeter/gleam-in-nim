## port-part-of: compiler-core/src/error/tests.rs
## port-part-of-note: every test but the Windows one
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/error/tests.rs.

## Upstream's tests of error messages, against upstream's snapshots. The file IO
## errors take their path and cause from the Rust source of each test.

import std/[options, os, strutils]
import gleam_in_nim/[error, hex, hexpm, rust_debug]
import gleam_in_nim/error/[file_io, wrap]
import ../tools/[harvest, snapshots]

const refDir = currentSourcePath().parentDir / "golden" / "units"  # copies of the reference files
let rust = readFile(refDir / "compiler-core/src/error/tests.rs")

proc snapshot(name: string): string =
  loadSnap(refDir, "compiler-core/src/error/snapshots/gleam_core__error__tests__" & name &
           ".snap").section("").strip

proc same(name, got: string) =
  doAssert got.strip == snapshot(name), name & ":\n" & got

block testShellProgramNotFoundError:
  for cmd in ["erlc", "rebar3", "deno", "elixir", "node", "bun", "git"]:
    for os in ["macos", "linux"]:
      let distros = if os != "linux": @["other"] else: @["ubuntu", "other"]
      for distro in distros:
        let err = Error(kind: ekShellProgramNotFound, vShellProgramNotFound:
          ErrorShellProgramNotFound(program: cmd, os: parseOs(os, distro))).toDiagnostics
        same("shell_program_not_found_" & cmd & "_" & os & "_" & distro, err[0].text)

block testOutputFilesAlreadyExist:
  for (group, names) in [("singular", @["wibble"]), ("multiple", @["wibble", "wobble"])]:
    let err = Error(kind: ekOutputFilesAlreadyExist, vOutputFilesAlreadyExist: names)
    same("output_files_already_exist_" & group, err.prettyString)

proc fileIoError(test: string, kind: FileKind, action: FileIoAction,
                 cause = none(FileIoCause)): string =
  ## The test's `path` and `cause` are its last two string literals (one when
  ## the cause has no text).
  let literals = stringLiterals(rustFunctionBody(rust, test))
  let (path, c) =
    if cause.isSome: (literals[^1], cause.get)
    else: (literals[^2], FileIoCause(kind: ficOther, vOther: literals[^1]))
  Error(kind: ekFileIo, vFileIo: FileIoError(kind: kind, action: action, path: path,
                                             cause: c)).prettyString

block ioLinkFileErrorNotWindows:
  same("io_link_file_error_not_windows", fileIoError("io_link_file_error_not_windows", fkFile,
    FileIoAction(kind: fiaLink, vLink: "/dest")))

block ioCopyDirectoryError:
  same("io_copy_directory_error", fileIoError("io_copy_directory_error", fkDirectory,
    FileIoAction(kind: fiaCopy, vCopy: some("/dest"))))

proc checkIo(test: string, kind: FileKind, act: FileIoActionKind) =
  same(test, fileIoError(test, kind, action(act)))

block ioDeleteFileError: checkIo("io_delete_file_error", fkFile, fiaDelete)
block ioOpenFileError: checkIo("io_open_file_error", fkFile, fiaOpen)
block ioParseFileError: checkIo("io_parse_file_error", fkFile, fiaParse)
block ioReadFileError: checkIo("io_read_file_error", fkFile, fiaRead)
block ioCreateDirectoryError: checkIo("io_create_directory_error", fkDirectory, fiaCreate)
block ioWriteToFileError: checkIo("io_write_to_file_error", fkFile, fiaWriteTo)
block ioFindParentOfDirectoryError: checkIo("io_find_parent_of_directory_error", fkDirectory, fiaFindParent)
block ioCanonicaliseFileError: checkIo("io_canonicalise_file_error", fkFile, fiaCanonicalise)
block ioUpdateFilePermissionsError: checkIo("io_update_file_permissions_error", fkFile, fiaUpdatePermissions)
block ioReadMetadataOfFileError: checkIo("io_read_metadata_of_file_error", fkFile, fiaReadMetadata)

block ioMetadataCacheError:
  same("io_metadata_cache_error", fileIoError("io_metadata_cache_error", fkFile, action(fiaParse),
    some(FileIoCause(kind: ficCacheMetadataFormatIncorrect))))

block wrapWithMultibyteCharAtWidthBoundary:
  let input = "a".repeat(74) & "é"
  doAssert wrap(input).replace("\n", "") == input

block lspMessageSendFailed:
  same("lsp_message_send_failed", Error(kind: ekLspMessageSendFailed,
    vLspMessageSendFailed: "sending on a disconnected channel").prettyString)

block lspMessageReceiveFailed:
  same("lsp_message_receive_failed", Error(kind: ekLspMessageReceiveFailed,
    vLspMessageReceiveFailed: "disconnected channel").prettyString)

block addedDependenciesAreAlreadyDevDependencies:
  same("added_dependencies_are_already_dev_dependencies",
    Error(kind: ekAddedDependenciesAreAlreadyDevDependencies,
          vAddedDependenciesAreAlreadyDevDependencies: @["wibble", "wobble", "woo"]).prettyString)

block addedDevDependenciesAreAlreadyDependencies:
  same("added_dev_dependencies_are_already_dependencies",
    Error(kind: ekAddedDevDependenciesAreAlreadyDependencies,
          vAddedDevDependenciesAreAlreadyDependencies: @["wibble", "wobble", "woo"]).prettyString)

block hexSessionRevoked:
  # `assert_debug_snapshot!` of a diagnostic without a location.
  let d = Error(kind: ekHexSessionRevoked).toDiagnostics[0]
  let debug = "Diagnostic {\n    title: " & rustString(d.title) & ",\n    text: " &
    rustString(d.text) & ",\n    level: Error,\n    location: None,\n    hint: Some(\n        " &
    rustString(d.hint.get) & ",\n    ),\n}"
  doAssert d.location.isNone
  same("hex_session_revoked", debug)

block hexErrorConversion:
  doAssert hexError(apiError(aeOAuthRefreshTokenRejected)).error.kind == ekHexSessionRevoked

echo "error messages: 22 tests passed"
