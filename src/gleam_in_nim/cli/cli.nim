## port-part-of: compiler-cli/src/cli.rs
## (`Reporter`, the telemetry of the command line; `seconds`, `print_colourful_prefix`, `stderr_buffer_writer`, the questions, and the lines of resolution, downloads, publishing and owners)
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
## `ask_password` is the crate rpassword 7's `prompt_password`: the prompt
## goes to `/dev/tty` and the password is read from it with echo off.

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

proc stderrBuffer*(): Buffer =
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

proc standardIoRead(text: string): ref CompileFailure =
  compileFailure(Error(kind: ekStandardIo,
    vStandardIo: ErrorStandardIo(action: siaRead, err: some(text))))

proc standardIoRead(errno: int32): ref CompileFailure = standardIoRead(stdIoErrorKindText(errno))

when defined(posix):
  import std/[posix, termios]

  proc readPassword(prompt: string): string =
    ## rpassword's `prompt_password` on Unix: write the prompt to the
    ## terminal, read a line from it in raw mode without echo; backspace,
    ## Ctrl-U and Ctrl-W edit, Ctrl-C interrupts, Ctrl-D on an empty line is
    ## the end of the input, escape sequences are skipped.
    let output = posix.open("/dev/tty", O_WRONLY)
    if output < 0: raise standardIoRead(errno)
    defer: discard posix.close(output)
    if posix.write(output, prompt.cstring, prompt.len) < 0: raise standardIoRead(errno)
    let input = posix.open("/dev/tty", O_RDONLY)
    if input < 0: raise standardIoRead(errno)
    defer: discard posix.close(input)
    let inputIsTty = isatty(input) != 0
    let outputIsTty = isatty(output) != 0
    # Both settings are kept before either is changed (both descriptors are
    # the same terminal), and put back in the same order, as rpassword does.
    var inputOrig, outputOrig: Termios
    if inputIsTty and tcGetAttr(input, addr inputOrig) != 0: raise standardIoRead(errno)
    if outputIsTty and tcGetAttr(output, addr outputOrig) != 0: raise standardIoRead(errno)
    proc raw(fd: cint) =
      var term: Termios
      if tcGetAttr(fd, addr term) != 0: raise standardIoRead(errno)
      term.c_lflag = term.c_lflag and not Cflag(ECHO or ICANON or ECHONL or ISIG)
      term.c_cc[VMIN] = char(1)
      term.c_cc[VTIME] = char(0)
      if tcSetAttr(fd, TCSANOW, addr term) != 0: raise standardIoRead(errno)
    if inputIsTty: raw(input)
    if outputIsTty: raw(output)
    defer:
      if inputIsTty: discard tcSetAttr(input, TCSANOW, addr inputOrig)
      if outputIsTty: discard tcSetAttr(output, TCSANOW, addr outputOrig)
    let terminal = inputIsTty  # `needs_terminal_configuration`
    proc readByte(): int =
      var b: char
      let n = posix.read(input, addr b, 1)
      if n < 0: raise standardIoRead(errno)
      if n == 0: -1 else: ord(b)
    var password: seq[string]  # by character, as rpassword keeps them
    while true:
      let b = readByte()
      if b < 0: break
      case b
      of ord('\n'), ord('\r'):
        if terminal: discard posix.write(output, "\n".cstring, 1)
        break
      of 0x7f, 0x08:
        if password.len > 0: password.setLen(password.len - 1)
      of 0x15: password.setLen(0)
      of 0x17:
        while password.len > 0 and password[^1] != " ": password.setLen(password.len - 1)
      of 0x03:
        if terminal: discard posix.write(output, "\n".cstring, 1)
        discard kill(getpid(), SIGINT)
        raise standardIoRead(EINTR)
      of 0x04:
        if password.len == 0: raise standardIoRead("The end of file was reached before it was expected")
      of 0x1b:
        let next = readByte()
        if next == ord('[') or next == ord('O'):
          while true:
            let c = readByte()
            if c < 0 or c in 0x40 .. 0x7e: break
      else:
        var ch = $char(b)
        let width = if b in 0xc2 .. 0xdf: 2 elif b in 0xe0 .. 0xef: 3 elif b in 0xf0 .. 0xf4: 4 else: 1
        for _ in 1 ..< width:
          let c = readByte()
          if c < 0: break
          ch.add char(c)
        password.add ch
    password.join("")

proc askPassword*(question: string): string =
  ## Asks for a password on the terminal, without showing it; trimmed.
  let prompt = question & " (will not be printed as you type): "
  when defined(posix):
    readPassword(prompt).strip
  else:
    stdout.write prompt
    readPasswordFromStdin("").strip

proc printPublishing*(name: string, version: Version) =
  printColourfulPrefix("Publishing", name & " v" & $version)

proc printPublished*(detail: string) = printColourfulPrefix("Published", detail)

proc printRetired*(package, version: string) =
  printColourfulPrefix("Retired", package & " " & version)

proc printUnretired*(package, version: string) =
  printColourfulPrefix("Unretired", package & " " & version)

proc printPublishingDocumentation*() = printColourfulPrefix("Publishing", "documentation")

proc printTransferringOwnership*() = printColourfulPrefix("Transferring", "ownership")

proc printTransferredOwnership*() = printColourfulPrefix("Transferred", "ownership")

proc printAddingOwner*() = printColourfulPrefix("Adding", "owner")

proc printAddedOwner*() = printColourfulPrefix("Added", "owner")
