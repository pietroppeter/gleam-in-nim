## gleamc: the port's `gleam`, as far as it goes, for tools/difftest.nim and
## by hand. It takes the command line of the reference binary:
##
##   gleamc compile-package --target erlang|javascript --package DIR --out DIR --lib DIR
##          [--no-beam] [--no-dev] [--javascript-prelude PATH] [--otp-app-names a=b,c=d]
##
## Build it with `nim c -d:release -o:build/gleamc tools/gleamc.nim`. An error
## is printed to stderr as the reference prints it, and the exit code is 1.
## Only `compile-package` is here; the rest of the command line is the step
## everyday-commands.
import std/[options, os, strutils, tables]
import gleam_in_nim/[build, error]
import gleam_in_nim/cli/compile_package

proc usage() {.noreturn.} =
  stderr.writeLine "usage: gleamc compile-package --target T --package P --out O --lib L [--no-beam] [--no-dev] [--javascript-prelude J] [--otp-app-names a=b,...]"
  quit 2

proc main() =
  let args = commandLineParams()
  if args.len == 0 or args[0] != "compile-package": usage()
  var options = CompilePackage(target: tgErlang)
  var i = 1
  proc value(): string =
    inc i
    if i >= args.len: usage()
    args[i]
  while i < args.len:
    var arg = args[i]
    var inline = ""
    if arg.startsWith("--") and '=' in arg:
      inline = arg.split('=', 1)[1]
      arg = arg.split('=', 1)[0]
    template v(): string = (if inline.len > 0: inline else: value())
    case arg
    of "--target":
      case v().toLowerAscii
      of "erlang", "erl": options.target = tgErlang
      of "javascript", "js": options.target = tgJavaScript
      else: usage()
    of "--package": options.packageDirectory = v()
    of "--out": options.outputDirectory = v()
    of "--lib": options.librariesDirectory = v()
    of "--javascript-prelude": options.javascriptPrelude = some(v())
    of "--no-beam": options.skipBeamCompilation = true
    of "--no-dev": options.noDev = true
    of "--otp-app-names":
      for pair in v().split(','):
        if pair.len == 0: continue
        let parts = pair.split('=', 1)
        if parts.len != 2: usage()
        options.otpAppNames[parts[0]] = parts[1]
    else: usage()
    inc i
  try:
    command(options)
  except CompileFailure as failure:
    stderr.write failure.error.prettyString
    quit 1

main()
