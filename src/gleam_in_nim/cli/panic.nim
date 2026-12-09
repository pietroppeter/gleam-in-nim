## port-of: compiler-cli/src/panic.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-cli/src/panic.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/panic.rs
#
# When the Rust compiler panics, its panic hook prints "Fatal compiler bug!"
# with the panic's message and where in the source it happened. Nim has no
# panic hook: a bug in the port is a `Defect` (an index out of bounds, a
# field of the wrong variant...) or an exception nothing catches, and
# `cli/lib.nim`'s `main` catches it and calls `printCompilerBugMessage`.
#
# Where it happened is the last frame of the exception's stack trace, when
# the build keeps stack traces; a release build does not, and the location is
# then left out, as upstream does when a panic has none. `Operating system`
# is Rust's `std::env::consts::OS`, which names macOS `macos`.

import std/[options, os, strutils]
import ../[config, termcolor]
import ./cli

func rustOs*(): string =
  ## `std::env::consts::OS`.
  when hostOS == "macosx": "macos" else: hostOS

proc location*(e: ref Exception): string =
  ## `file:line` of the frame the exception was raised in, then a newline and
  ## a tab; empty when there is no stack trace.
  ## The frames of Nim's own library (where a check raises its `Defect`) are
  ## skipped, as Rust's `#[track_caller]` points past the standard library.
  let entries = e.getStackTraceEntries()
  for i in countdown(entries.high, 0):
    let file = $entries[i].filename
    if file.len == 0 or file.contains("/lib/system") or file.contains("/lib/std/") or
       file.contains("/lib/pure/") or
       file.extractFilename in ["fatal.nim", "chcks.nim", "excpt.nim", "system.nim",
                                "assertions.nim", "indexerrors.nim"]:
      continue
    return file & ":" & $entries[i].line & "\n\t"
  ""

proc compilerBugMessage*(buffer: Buffer, location, message: string) =
  buffer.setColor(newColorSpec().setBold(true).setFg(some(Color.Red)))
  buffer.write "error"
  buffer.setColor(newColorSpec().setBold(true))
  buffer.write ": Fatal compiler bug!\n\n"
  buffer.setColor(newColorSpec())
  buffer.write "This is a bug in the Gleam compiler, sorry!\n\n" &
    "Please report this crash to https://github.com/gleam-lang/gleam/issues/new\n" &
    "and include this error message with your report.\n\n" &
    "Panic: " & location & message & "\n" &
    "Gleam version: " & CompilerVersion & "\n" &
    "Operating system: " & rustOs() & "\n\n" &
    "If you can also share your code and say what file you were editing or any\n" &
    "steps to reproduce the crash that would be a great help.\n\n" &
    "You may also want to try again with the `GLEAM_LOG=trace` environment\n" &
    "variable set.\n\n"

proc printCompilerBugMessage*(e: ref Exception) =
  ## `print_compiler_bug_message`: the message to stderr. A message that is
  ## empty is Rust's payload that is not a string, `unknown error`.
  let buffer = stderrBuffer()
  let message = if e.msg.len == 0: "unknown error" else: e.msg
  compilerBugMessage(buffer, location(e), message)
  stderr.write buffer.asString
  stderr.flushFile()
