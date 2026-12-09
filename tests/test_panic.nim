## port-part-of: compiler-cli/src/panic.rs
## port-status: verified
## The message of a compiler bug, against what the reference `gleam` 1.19.2
## printed when pulldown-cmark panicked in `gleam docs build` (the post *Odds
## and ends: a shell, a browser and a crash*), stderr not a terminal.
import std/[strutils, unittest]
import ../src/gleam_in_nim/termcolor
import ../src/gleam_in_nim/cli/panic

const fromTheReference = """error: Fatal compiler bug!

This is a bug in the Gleam compiler, sorry!

Please report this crash to https://github.com/gleam-lang/gleam/issues/new
and include this error message with your report.

Panic: /cargo/registry/src/index.crates.io-1949cf8c6b5b557f/pulldown-cmark-0.13.4/src/parse.rs:2256
	byte range starts at 7 but ends at 6
Gleam version: 1.19.2
Operating system: linux

If you can also share your code and say what file you were editing or any
steps to reproduce the crash that would be a great help.

You may also want to try again with the `GLEAM_LOG=trace` environment
variable set.

"""

suite "a compiler bug":
  test "the message is the reference's":
    let buffer = Buffer.noColor
    compilerBugMessage(buffer, "/cargo/registry/src/index.crates.io-1949cf8c6b5b557f/" &
      "pulldown-cmark-0.13.4/src/parse.rs:2256\n\t", "byte range starts at 7 but ends at 6")
    when hostOS == "linux":
      check buffer.asString == fromTheReference

  test "in colour, error is bold red and the title bold":
    let buffer = Buffer.ansi
    compilerBugMessage(buffer, "", "boom")
    check buffer.asString.startsWith("\e[0m\e[1m\e[31merror\e[0m\e[1m: Fatal compiler bug!")
    check "Panic: boom\n" in buffer.asString
