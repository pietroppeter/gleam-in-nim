## port-part-of: compiler-cli/src/build_lock.rs
## port-part-of-note: the tests at the end of that file
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-cli/src/build_lock.rs.

## Upstream's tests of the build lock: each lock can be made and taken. Upstream
## locks the current directory's `build/`; these lock a fresh folder's.

import std/os
import gleam_in_nim/[build, paths]
import gleam_in_nim/build/telemetry
import gleam_in_nim/cli/build_lock

let root = getTempDir() / "gleam-in-nim-build-lock"
removeDir(root)
createDir(root)
let projectPaths = newProjectPaths(root)

block lockingGlobal:
  let lock = BuildLock.newPackages(projectPaths)
  let guard = lock.lock(nullTelemetry())
  guard.release()

proc lockTarget(mode: Mode, target: Target) =
  let lock = BuildLock.newTarget(projectPaths, mode, target)
  let guard = lock.lock(nullTelemetry())
  doAssert fileExists(lock.lockPath)
  guard.release()

block lockingDevErlang: lockTarget(mdDev, tgErlang)
block lockingProdErlang: lockTarget(mdProd, tgErlang)
block lockingLspErlang: lockTarget(mdLsp, tgErlang)
block lockingDevJavascript: lockTarget(mdDev, tgJavaScript)
block lockingProdJavascript: lockTarget(mdProd, tgJavaScript)
block lockingLspJavascript: lockTarget(mdLsp, tgJavaScript)

removeDir(root)
echo "build_lock: 7 tests passed"
