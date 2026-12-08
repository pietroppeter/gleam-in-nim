## port-part-of: compiler-core/src/build/telemetry.rs
## (the trait `Telemetry` and `NullTelemetry`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/telemetry.rs.

## What the build tells the person running it while it works ("Compiling
## wibble"). A trait upstream; here an object with methods, as `io.nim` does.

import std/[monotimes, times]
import ../manifest

type
  Telemetry* = ref object of RootObj
  NullTelemetry* = ref object of Telemetry

method compilingPackage*(self: Telemetry, name: string) {.base.} = discard
method checkingPackage*(self: Telemetry, name: string) {.base.} = discard
method waitingForBuildDirectoryLock*(self: Telemetry) {.base.} = discard
method running*(self: Telemetry, name: string) {.base.} = discard
method resolvingPackageVersions*(self: Telemetry) {.base.} = discard
method downloadingPackage*(self: Telemetry, name: string) {.base.} = discard
method packagesDownloaded*(self: Telemetry, start: MonoTime, count: int) {.base.} = discard
method resolvedPackageVersions*(self: Telemetry, changes: PackageChanges) {.base.} = discard
method compiledPackage*(self: Telemetry, duration: Duration) {.base.} = discard
method checkedPackage*(self: Telemetry, duration: Duration) {.base.} = discard

proc nullTelemetry*(): Telemetry = NullTelemetry()
