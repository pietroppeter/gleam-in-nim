## The Nim half of the differential test of the Markdown renderer: the same
## protocol as src/main.rs (documents in on stdin, HTML out on stdout, both
## separated by NUL bytes), through the port in src/gleam_in_nim/pulldown_cmark.
import std/strutils
import gleam_in_nim/pulldown_cmark/[html, types]

let input = stdin.readAll()
var first = true
for doc in input.split('\0'):
  if not first:
    stdout.write '\0'
  first = false
  try:
    stdout.write renderHtml(doc, allOptions)
  except Defect, CatchableError:
    # The crate panics on some inputs; so does the port, on the same ones.
    stdout.write "\x01PANIC"
