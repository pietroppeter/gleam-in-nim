## port-of: compiler-cli/src/text_layout.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-cli/src/text_layout.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/text_layout.rs

## Tables of text for the terminal.
import std/strutils

proc spaceTable*(headers: openArray[string], data: openArray[seq[string]]): string =
  ## Columns two spaces apart, padded to align (all but the last), with
  ## hyphens under the headers:
  ##
  ##     Package  Current  Latest
  ##     -------  -------  ------
  ##     wibble   1.4.0    1.4.1
  ##     wobble   1.0.1    2.3.0
  ##
  ## Widths are counted in bytes, as upstream counts them.
  var widths: seq[int]
  for header in headers: widths.add header.len
  for row in data:
    for index, cell in row:
      if index < widths.len: widths[index] = max(widths[index], cell.len)

  proc line(output: var string, cells: openArray[string], widths: seq[int]) =
    for index in 0 ..< min(cells.len, widths.len):
      if index > 0: output.add "  "
      output.add cells[index]
      if index < widths.len - 1:
        output.add spaces(widths[index] - cells[index].len)
    output.add '\n'

  result.line(headers, widths)
  var hyphens: seq[string]
  for header in headers: hyphens.add repeat('-', header.len)
  result.line(hyphens, widths)
  for row in data: result.line(row, widths)
