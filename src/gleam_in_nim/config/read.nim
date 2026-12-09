## port-part-of: compiler-core/src/config.rs
## (`PackageConfig::read` and `deserialise_config`: they make the crate's `Error`,
## which config.nim cannot import, as error.nim reaches config.nim through the manifest)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/config.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/config.rs

## Reading a `gleam.toml` file, with the error the build reports.
import ../[config, error, io]
import ../error/file_io

proc deserialiseConfig*(path, toml: string): PackageConfig =
  ## `deserialise_config`: a TOML error becomes `Error::FileIo`, action
  ## parse, its cause the error as toml renders it. Raises `CompileFailure`.
  let parsed = parsePackageConfig(toml)
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: path, cause: other($parsed.error))))
  parsed.value

proc read*(T: typedesc[PackageConfig], path: string, fs: FileSystem): PackageConfig =
  ## `PackageConfig::read`
  deserialiseConfig(path, fs.read(path))
