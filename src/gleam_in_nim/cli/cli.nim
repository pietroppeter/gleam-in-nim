## port-part-of: compiler-cli/src/cli.rs
## (`Reporter`, the telemetry of the command line, as far as the build calls it; `seconds`, `print_colourful_prefix`, `stderr_buffer_writer`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/cli.rs.

## The lines the build prints to stderr while it works: a word right-aligned
## in eleven columns, in bright magenta when stderr is a terminal, then what
## it is about.
##
##     Compiling gleam_stdlib
##      Compiled in 0.42s
##
## Not ported yet: the questions (`ask`, `confirm`), and the lines of
## dependency resolution, downloads and publishing.

import std/[options, os, strformat, strutils, terminal, times]
import ../termcolor
import ../build/telemetry

type Reporter* = ref object of Telemetry

proc newReporter*(): Reporter = Reporter()

func seconds*(duration: Duration): string =
  # `{:.2}` of an `f32`.
  let value = float32(duration.inMilliseconds) / 1000'f32
  formatFloat(float(value), ffDecimal, 2) & "s"

proc colourForced(): bool =
  existsEnv("FORCE_COLOR") and getEnv("FORCE_COLOR").len > 0

proc useColour(): bool =
  ## `color_choice`, then what termcolor's `ColorChoice::Auto` decides: no
  ## colour when `TERM` is unset or `dumb`, or `NO_COLOR` is set.
  if colourForced():
    true
  elif stderr.isatty:
    let term = getEnv("TERM")
    term.len > 0 and term != "dumb" and not existsEnv("NO_COLOR")
  else:
    false

proc stderrBuffer(): Buffer =
  ## The buffer of `stderr_buffer_writer`.
  if useColour(): Buffer.ansi else: Buffer.noColor

proc printColourfulPrefix*(prefix, text: string) =
  let buffer = stderrBuffer()
  buffer.setColor(ColorSpec().setIntense(true).setFg(some(Color.Magenta)))
  buffer.write align(prefix, 11)
  buffer.setColor(ColorSpec())
  buffer.write " " & text & "\n"
  stderr.write buffer.asString
  stderr.flushFile()

proc printWaitingForBuildDirectoryLock() =
  printColourfulPrefix("Waiting", "for build directory lock")

proc printCompiling(text: string) = printColourfulPrefix("Compiling", text)

proc printChecking*(text: string) = printColourfulPrefix("Checking", text)

proc printCompiled*(duration: Duration) =
  printColourfulPrefix("Compiled", &"in {seconds(duration)}")

proc printChecked*(duration: Duration) =
  printColourfulPrefix("Checked", &"in {seconds(duration)}")

proc printRunning*(text: string) = printColourfulPrefix("Running", text)

proc printExported*(text: string) = printColourfulPrefix("Exported", text)

proc printResolvingVersions() = printColourfulPrefix("Resolving", "versions")

method compiledPackage*(self: Reporter, duration: Duration) = printCompiled(duration)
method compilingPackage*(self: Reporter, name: string) = printCompiling(name)
method checkedPackage*(self: Reporter, duration: Duration) = printChecked(duration)
method checkingPackage*(self: Reporter, name: string) = printChecking(name)
method running*(self: Reporter, name: string) = printRunning(name)
method resolvingPackageVersions*(self: Reporter) = printResolvingVersions()
method waitingForBuildDirectoryLock*(self: Reporter) = printWaitingForBuildDirectoryLock()
