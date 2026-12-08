## port-part-of: compiler-core/src/error.rs
## (`FileIoAction`, `FileKind`, `FileIoCause`, and the text of `Error::FileIo`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/error.rs.

## What went wrong when the compiler touched a file: the data of upstream's
## `Error::FileIo`, and its message. Its own module so that `io.nim` can
## raise it without importing the whole error module.
import std/options
import ../rust_enum

type
  FileIoActionKind* = enum
    fiaLink
    fiaOpen
    fiaCopy
      ## Path is `Option` here since there are some cases where we do not
      ## have a destination, like when writing ZIP archives.
    fiaRead
    fiaParse
    fiaDelete
    fiaCreate
    fiaWriteTo
    fiaCanonicalise
    fiaUpdatePermissions
    fiaFindParent
    fiaReadMetadata
    fiaLock

  FileIoAction* = object
    case kind*: FileIoActionKind
    of fiaLink: vLink*: string
    of fiaCopy: vCopy*: Option[string]
    else: discard

  FileIoCauseKind* = enum
    ficOther
    ficCacheMetadataFormatIncorrect

  FileIoCause* = object
    case kind*: FileIoCauseKind
    of ficOther: vOther*: string
    of ficCacheMetadataFormatIncorrect: discard

  FileKind* = enum
    fkFile
    fkDirectory

  FileIoError* = object of StructVariant
    ## The fields of `Error::FileIo`.
    kind*: FileKind
    action*: FileIoAction
    path*: string
    cause*: FileIoCause

func action*(kind: FileIoActionKind): FileIoAction =
  ## An action without data.
  case kind
  of fiaLink: FileIoAction(kind: fiaLink)
  of fiaCopy: FileIoAction(kind: fiaCopy)
  of fiaOpen: FileIoAction(kind: fiaOpen)
  of fiaRead: FileIoAction(kind: fiaRead)
  of fiaParse: FileIoAction(kind: fiaParse)
  of fiaDelete: FileIoAction(kind: fiaDelete)
  of fiaCreate: FileIoAction(kind: fiaCreate)
  of fiaWriteTo: FileIoAction(kind: fiaWriteTo)
  of fiaCanonicalise: FileIoAction(kind: fiaCanonicalise)
  of fiaUpdatePermissions: FileIoAction(kind: fiaUpdatePermissions)
  of fiaFindParent: FileIoAction(kind: fiaFindParent)
  of fiaReadMetadata: FileIoAction(kind: fiaReadMetadata)
  of fiaLock: FileIoAction(kind: fiaLock)

func other*(message: string): FileIoCause =
  ## Upstream `FileIoCause::Other`.
  FileIoCause(kind: ficOther, vOther: message)

func text*(self: FileIoAction): string =
  case self.kind
  of fiaLink: "link"
  of fiaOpen: "open"
  of fiaLock: "lock"
  of fiaCopy: "copy"
  of fiaRead: "read"
  of fiaParse: "parse"
  of fiaDelete: "delete"
  of fiaCreate: "create"
  of fiaWriteTo: "write to"
  of fiaFindParent: "find the parent of"
  of fiaCanonicalise: "canonicalise"
  of fiaUpdatePermissions: "update permissions of"
  of fiaReadMetadata: "read metadata of"

func isLink*(self: FileIoAction): bool = self.kind == fiaLink

func destination*(self: FileIoAction): Option[string] =
  ## Returns a destination path of action, if any.
  case self.kind
  of fiaLink: some(self.vLink)
  of fiaCopy: self.vCopy
  else: none(string)

func text*(self: FileKind): string =
  case self
  of fkFile: "file"
  of fkDirectory: "directory"

func fileIoText*(error: FileIoError): string =
  ## The text of the diagnostic of `Error::FileIo` (its title is
  ## "File IO failure"), as upstream writes it on a system that is not Windows.
  result = "An error occurred while trying to " & error.action.text & " this " &
    error.kind.text & ":\n\n    " & error.path
  let destination = error.action.destination
  if destination.isSome:
    result.add "\n\nTo:\n\n    "
    result.add destination.get
  case error.cause.kind
  of ficOther:
    result.add "\n\nThe error message from the file IO library was:\n\n    "
    result.add error.cause.vOther
  of ficCacheMetadataFormatIncorrect:
    result.add """


The data in this file was not in the expected format, so it could
not be understood by the compiler.

This can happen if the data file was created with a different
version of Gleam, or if the files have been corrupted in some way."""
