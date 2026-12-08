## port-part-of: compiler-core/src/io.rs
## (the traits `HttpClient` and `TarUnpacker`)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/io.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/io.rs

## The two traits of io.rs that the Hex client uses: sending an HTTP request,
## and reading and unpacking a tar archive. They are in a file of their own,
## apart from io.nim, so that the file system does not import the compiler's
## `Error` (which `TarUnpacker::entries` raises).
##
## How this differs from the Rust: a trait is a `ref object of RootObj` with
## methods (porting guide). `TarUnpacker` takes and gives the archives of
## tar.nim, read from memory, where upstream has the `tar` crate's archives
## over a reader.
import ../[error, hexpm, io, tar]

export tar

type
  HttpClient* = ref object of RootObj
    ## Sends a request: `send` raises `CompileFailure` (upstream's
    ## `Err(Error)`), usually `Error::Http`.

  TarUnpacker* = ref object of RootObj

method send*(self: HttpClient, request: HttpRequest): HttpResponse {.base.} =
  raiseAssert "send is not implemented by this HTTP client"

method ioResultEntries*(self: TarUnpacker, archive: Archive): Archive {.base.} =
  raiseAssert "io_result_entries is not implemented"

method ioResultUnpack*(self: TarUnpacker, path: string, archive: Archive) {.base.} =
  raiseAssert "io_result_unpack is not implemented"

proc entries*(self: TarUnpacker, archive: Archive): Archive =
  ## The entries of the archive; a `TarError` becomes `Error::ExpandTar`.
  try:
    self.ioResultEntries(archive)
  except TarError as error:
    raise compileFailure(Error(kind: ekExpandTar, vExpandTar: error.msg))

proc unpack*(self: TarUnpacker, path: string, archive: Archive) =
  ## Unpacks the archive into `path`; a `TarError` becomes a file error
  ## (writing to the directory).
  try:
    self.ioResultUnpack(path, archive)
  except TarError as error:
    raise fileIoError(fkDirectory, action(fiaWriteTo), path, other(error.msg))
