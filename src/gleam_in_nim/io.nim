## port-part-of: compiler-core/src/io.rs
## (only `validate_safe_relative_path` so far, for reading config files)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/io.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/io.rs
#
# A `Utf8Path` is a string. Its `components()` on Unix are the parts between
# `/`, and `..` is the only part that is `ParentDir`.

## Input and output: what the reading of config files needs so far.
import std/[options, strutils]

func validateSafeRelativePath*(path: string): Option[string] =
  ## The error, if `path` is not a relative path that stays inside the
  ## package. Upstream `Result<(), &'static str>`.
  # Absolute paths are not permitted.
  # On Windows paths starting with \\ are drive-relative, so absolute as
  # far as we are concerned.
  if path.startsWith('/'):
    return some("paths must be relative")
  for component in path.split('/'):
    if component == "..":
      return some("paths must not contain .. segments")
  none(string)
