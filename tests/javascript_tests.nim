## port-part-of: compiler-core/src/javascript/tests.rs
## (the helpers of `assert_source_map!`: `append_line_numbers` and `source_map_to_string`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/javascript/tests.rs.

## How upstream's source map tests print a map so that a person can read it:
## the source and the output cut at every token, each piece of source over
## the piece of JavaScript it became.
import std/[algorithm, options, strutils]
import ../src/gleam_in_nim/[sourcemap, src_span]

proc rustLines(s: string): seq[string] =
  ## Rust's `str::lines`: split at `\n`, drop a `\r` before it, and no empty
  ## last line when the text ends with a newline.
  if s.len == 0: return
  result = s.split('\n')
  if s.endsWith('\n'): result.setLen(result.len - 1)
  for line in result.mitems:
    if line.endsWith('\r'): line.setLen(line.len - 1)

proc appendLineNumbers*(src: string): string =
  ## Append zero indexed line numbers to the code for easier reading of source maps.
  var lines: seq[string]
  for line, content in rustLines(src):
    lines.add $line & " |" & content
  lines.join("\n")

proc sourceMapToString*(src, compiled: string, sourceMap: SourceMap): string =
  ## Pretty-print a sourcemap to a string that might be readable by humans.
  var output = ""
  output.add "File: "
  output.add sourceMap.getFile.get # "source map file"
  output.add "\nSources:"
  for source in sourceMap.sources:
    output.add ' '
    output.add source
  output.add "\nMappings:\n"
  output.add "----- \n"
  let srcLineNumbers = initLineNumbers(src)
  let compiledLineNumbers = initLineNumbers(compiled)

  # Since source maps can have multiple tokens for the same source index, we skip over the
  # intermediate tokens and only keep tokens with a new source index.
  #
  # Construct a vector of tuples of (src_line, src_col, dst_line, dst_col)
  #
  var mergedTokens: seq[((int, int), (int, int))]
  # Push a sentinel token at 0, 0
  mergedTokens.add ((0, 0), (0, 0))
  var prevTokenSrc = (0, 0)
  for token in sourceMap.tokens:
    if prevTokenSrc == token.getSrc:
      # Same source index, so extend the current token
      # This is for making the source map more readable
      continue
    else:
      # Different source index, so add the current token to the merged tokens
      mergedTokens.add (token.getSrc, token.getDst)
      prevTokenSrc = token.getSrc
  # `sorted_by_key` of itertools is a stable sort, and so is Nim's `sorted`.
  var sortedSrcTokens: seq[(int, int)]
  for (src, _) in mergedTokens.sorted(proc(a, b: auto): int = cmp(a[0], b[0])):
    sortedSrcTokens.add src
  let byDst = mergedTokens.sorted(proc(a, b: auto): int = cmp(a[1], b[1]))

  proc nextSrcToken(after: (int, int)): Option[(int, int)] =
    for src in sortedSrcTokens:
      if src > after: return some(src)

  var prevCompiledIndex = 0
  # iterate over all but the last mapping
  for i in 0 ..< byDst.len - 1:
    let ((srcLine, srcCol), (dstLine, dstCol)) = byDst[i]
    let (_, (nextDstLine, nextDstCol)) = byDst[i + 1]
    let (nextSrcLine, nextSrcCol) = nextSrcToken((srcLine, srcCol)).get # "next src token must exist"

    let srcIndex = srcLineNumbers.byteIndex(Position(line: srcLine, character: srcCol))
    let compiledIndex = compiledLineNumbers.byteIndex(Position(line: dstLine, character: dstCol))
    let nextSrcIndex = srcLineNumbers.byteIndex(Position(line: nextSrcLine, character: nextSrcCol))
    let nextCompiledIndex =
      compiledLineNumbers.byteIndex(Position(line: nextDstLine, character: nextDstCol))

    output.add src[srcIndex ..< nextSrcIndex]
    output.add "\n⏷\n"
    output.add compiled[compiledIndex ..< nextCompiledIndex]
    output.add "\n----- \n"
    prevCompiledIndex = nextCompiledIndex
  # Print the last mapping. this needs to be done separately because the last mapping
  # will likely extend to the rest of the source code.
  let (srcToken, _) = byDst[^1] # "last mapping must exist"
  let srcIndex = srcLineNumbers.byteIndex(Position(line: srcToken[0], character: srcToken[1]))
  # find the next src token after the last mapping if one exists
  let next = nextSrcToken(srcToken)
  if next.isSome:
    let nextSrcIndex =
      srcLineNumbers.byteIndex(Position(line: next.get[0], character: next.get[1]))
    output.add src[srcIndex ..< nextSrcIndex]
    output.add '\n'
  else:
    # If there is no next src token, print the rest of the source and compiled code
    output.add src[srcIndex .. ^1]
    output.add '\n'
  output.add "⏷\n"
  output.add compiled[prevCompiledIndex .. ^1]
  output.add "\n----- \n"
  output

proc assertSourceMapOutput*(src, compiled: string, sourceMap: SourceMap): string =
  ## The text `assert_source_map!` snapshots.
  "----- SOURCE CODE\n" & appendLineNumbers(src) & "\n\n----- COMPILED JAVASCRIPT\n" &
    appendLineNumbers(compiled) & "\n\n----- SOURCE MAP\n" &
    sourceMapToString(src, compiled, sourceMap)
