## port-part-of: compiler-core/src/build/telemetry.rs
## (the trait `Telemetry` as far as the build calls it, and `NullTelemetry`; of dependency resolution and downloads only `resolving_package_versions`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/telemetry.rs.

## What the build tells the person running it while it works ("Compiling
## wibble"). A trait upstream; here an object with methods, as `io.nim` does.

import std/times

type
  Telemetry* = ref object of RootObj
  NullTelemetry* = ref object of Telemetry

method compilingPackage*(self: Telemetry, name: string) {.base.} = discard
method checkingPackage*(self: Telemetry, name: string) {.base.} = discard
method waitingForBuildDirectoryLock*(self: Telemetry) {.base.} = discard
method running*(self: Telemetry, name: string) {.base.} = discard
method resolvingPackageVersions*(self: Telemetry) {.base.} = discard
method compiledPackage*(self: Telemetry, duration: Duration) {.base.} = discard
method checkedPackage*(self: Telemetry, duration: Duration) {.base.} = discard

proc nullTelemetry*(): Telemetry = NullTelemetry()
