## port-part-of: compiler-cli/src/dependencies.rs
## (`Untar`, the tar unpacker of the Hex client; the rest of the file, with
## `download` and the dependency manager, comes next)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-cli/src/dependencies.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/dependencies.rs

## Downloading a project's dependencies. So far: `Untar`, which reads the
## entries of a package tarball and unpacks its sources onto the disk with
## the tar reader of tar.nim.
import ../io/tar_http

type Untar* = ref object of TarUnpacker

proc newUntar*(): Untar = Untar()

method ioResultEntries*(self: Untar, archive: Archive): Archive = archive.entries

method ioResultUnpack*(self: Untar, path: string, archive: Archive) = archive.unpack(path)
