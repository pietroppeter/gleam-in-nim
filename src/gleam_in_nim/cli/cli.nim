## port-part-of: compiler-cli/src/cli.rs
## (`Reporter`, the telemetry of the command line; `seconds`, `print_colourful_prefix`, `stderr_buffer_writer`, and the lines of resolution and downloads)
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
## publishing.

import std/[algorithm, monotimes, options, os, strformat, strutils, terminal, times]
import ../[error, manifest, termcolor]
import ../hexpm/version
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

proc printDownloading(text: string) = printColourfulPrefix("Downloading", text)

proc printPackagesDownloaded(start: MonoTime, count: int) =
  let elapsed = seconds(getMonoTime() - start)
  printColourfulPrefix("Downloaded",
    if count == 1: "1 package in " & elapsed else: $count & " packages in " & elapsed)

proc printPackageChanges*(changes: PackageChanges) =
  var added = changes.added
  added.sort(proc (a, b: (string, Version)): int =
    result = cmp(a[0], b[0])
    if result == 0: result = cmp(a[1], b[1]))
  for (name, version) in added:
    printColourfulPrefix("Added", name & " v" & $version)
  var changed = changes.changed
  changed.sort(proc (a, b: Changed): int = cmp(a.name, b.name))
  for c in changed:
    printColourfulPrefix("Changed", c.name & " v" & $c.old & " -> v" & $c.new)
  var changedGit = changes.changedGit
  changedGit.sort(proc (a, b: ChangedGit): int = cmp(a.name, b.name))
  for c in changedGit:
    printColourfulPrefix("Changed", c.name & " " & c.oldHash & " -> " & c.newHash)
  for name in changes.removed.sorted():
    printColourfulPrefix("Removed", name)

method downloadingPackage*(self: Reporter, name: string) = printDownloading(name)
method packagesDownloaded*(self: Reporter, start: MonoTime, count: int) =
  printPackagesDownloaded(start, count)
method resolvedPackageVersions*(self: Reporter, changes: PackageChanges) =
  printPackageChanges(changes)
method compiledPackage*(self: Reporter, duration: Duration) = printCompiled(duration)
method compilingPackage*(self: Reporter, name: string) = printCompiling(name)
method checkedPackage*(self: Reporter, duration: Duration) = printChecked(duration)
method checkingPackage*(self: Reporter, name: string) = printChecking(name)
method running*(self: Reporter, name: string) = printRunning(name)
method resolvingPackageVersions*(self: Reporter) = printResolvingVersions()
method waitingForBuildDirectoryLock*(self: Reporter) = printWaitingForBuildDirectoryLock()

proc ask*(question: string): string =
  ## Prints the question and reads a line of answer, trimmed.
  stdout.write question & ": "
  stdout.flushFile()
  var answer = ""
  try:
    discard stdin.readLine(answer)
  except IOError:
    raise compileFailure(Error(kind: ekStandardIo,
      vStandardIo: ErrorStandardIo(action: siaRead, err: some("other error"))))
  answer.strip

proc confirm*(question: string): bool =
  ## `y`, `yes`, `Y` or `YES` to the question.
  ask(question & " [y/n]") in ["y", "yes", "Y", "YES"]

proc confirmWithText*(response: string): bool =
  ## The answer must be `response`, typed.
  ask("Type '" & response & "' to continue") == response
