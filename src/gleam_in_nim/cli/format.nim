## port-of: compiler-cli/src/format.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/format.rs.

## `gleam format`: format the files named (a directory stands for its Gleam
## modules), or standard input; with `--check`, change nothing and fail with
## the list of files that are not formatted.

import std/os
import ../error
import ../format as gleamformat
import ./fs

proc pretty(output: var string, src, path: string) =
  ## `gleam_format::pretty`: the formatted source, or the parse error.
  let parsed = gleamformat.pretty(output, src)
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekParse,
      vParse: ErrorParse(path: path, src: src, error: parsed.error)))

proc readStdin*(): string =
  try:
    stdin.readAll()
  except IOError:
    raise compileFailure(Error(kind: ekStandardIo,
      vStandardIo: ErrorStandardIo(action: siaRead)))

proc processStdin(check: bool) =
  let src = readStdin()
  var output = ""
  pretty(output, src, "<stdin>")
  if not check:
    stdout.write output
    return
  if src != output:
    raise compileFailure(Error(kind: ekFormat, vFormat: @[Unformatted(
      source: "<standard input>", destination: "<standard output>",
      input: src, output: output)]))

proc formatFile(problemFiles: var seq[Unformatted], path: string) =
  let src = fs.read(path)
  var output = ""
  pretty(output, src, path)
  if src != output:
    problemFiles.add Unformatted(source: path, destination: path, input: src, output: output)

proc unformattedFiles*(files: seq[string]): seq[Unformatted] =
  for filePath in files:
    if dirExists(filePath):
      for path in gleamFiles(filePath):
        formatFile(result, path)
    else:
      formatFile(result, filePath)

proc checkFiles(files: seq[string]) =
  let problemFiles = unformattedFiles(files)
  if problemFiles.len > 0:
    raise compileFailure(Error(kind: ekFormat, vFormat: problemFiles))

proc formatFiles(files: seq[string]) =
  for file in unformattedFiles(files):
    fs.write(file.destination, file.output)

proc run*(stdin, check: bool, files: seq[string]) =
  if stdin:
    processStdin(check)
  elif check:
    checkFiles(files)
  else:
    formatFiles(files)
