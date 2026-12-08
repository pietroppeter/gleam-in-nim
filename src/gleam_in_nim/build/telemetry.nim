## port-part-of: compiler-core/src/build/telemetry.rs
## (the trait `Telemetry` as far as the package compiler calls it, and `NullTelemetry`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/telemetry.rs.

## What the build tells the person running it while it works ("Compiling
## wibble"). A trait upstream; here an object with methods, as `io.nim` does.

type
  Telemetry* = ref object of RootObj
  NullTelemetry* = ref object of Telemetry

method compilingPackage*(self: Telemetry, name: string) {.base.} = discard
method checkingPackage*(self: Telemetry, name: string) {.base.} = discard

proc nullTelemetry*(): Telemetry = NullTelemetry()
