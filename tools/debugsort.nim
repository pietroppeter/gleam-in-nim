## Makes Rust's `{:#?}` output of the type checker comparable: the parts whose order or value
## depends on the run, not on the program.
##
##   debugsort < oracle-output > normalised-output
##
## The analysis oracle (tests/differential/analyse) prints values that hold hash maps. Rust's
## `HashMap` iterates in a random order, different at every run, and a few error variants
## collect their suggestions from a hash map into a `Vec`. Upstream's tests do not see this:
## they sort those lists first (`sort_options` in type_/tests.rs) and do not print the maps. So
## both the Rust output and the Nim output go through this filter before they are compared:
##
## - the entries of every map or set (a block opened by a line `{` or `name: {`) are sorted;
## - in the `-- errors` section, the entries of the lists that upstream fills from a hash map
##   (`variables`, `valid`, `fields`, `value_constructors`, and the list inside
##   `AlternativeTypes(`) are sorted;
## - a pointer (`addr: 0x...`, from the Debug of a `BitVec`) becomes `addr: _`.
##
## Entries are compared as text, so the order is stable and the same on both sides. Nothing
## else changes, and a value that is wrong is still wrong after sorting.
import std/[algorithm, strutils]

const unorderedLists = ["variables: [", "valid: [", "fields: [", "value_constructors: ["]

func indentOf(line: string): int =
  while result < line.len and line[result] == ' ': inc result

func opensMap(stripped: string): bool =
  stripped == "{" or (stripped.endsWith(": {") and ' ' notin stripped[0 ..< ^3])

proc normalise*(lines: seq[string], inErrors = false): seq[string]

proc sortBlock(lines: seq[string], first, last: int, inErrors: bool): seq[string] =
  ## The children of the block between lines[first] (opening) and lines[last] (closing),
  ## split into entries, each normalised, sorted as text.
  let inner = lines[first].indentOf + 4
  var entries: seq[seq[string]]
  var i = first + 1
  while i < last:
    var j = i
    # An entry ends at the first line at its own indent that ends with a comma.
    while j < last and not (lines[j].indentOf == inner and lines[j].endsWith(",")):
      inc j
    entries.add normalise(lines[i .. min(j, last - 1)], inErrors)
    i = j + 1
  entries.sort(proc(a, b: seq[string]): int = cmp(a.join("\n"), b.join("\n")))
  for entry in entries: result.add entry

proc closing(lines: seq[string], first: int): int =
  ## The line that closes the block opened at lines[first].
  let indent = lines[first].indentOf
  result = first + 1
  while result < lines.len and not (lines[result].indentOf == indent and
      lines[result].strip.len > 0 and lines[result].strip[0] in {'}', ']', ')'}):
    inc result

proc normalise*(lines: seq[string], inErrors = false): seq[string] =
  var i = 0
  var errors = inErrors
  while i < lines.len:
    let line = lines[i]
    let stripped = line.strip
    if line.startsWith("-- "):
      errors = line == "-- errors"
    if stripped.startsWith("addr: 0x"):
      result.add line[0 ..< line.indentOf] & "addr: _,"
      inc i
      continue
    let unordered = errors and (stripped in unorderedLists or
      (stripped == "[" and i > 0 and lines[i - 1].strip.endsWith("AlternativeTypes(")))
    if opensMap(stripped) or unordered:
      let last = closing(lines, i)
      if last < lines.len:
        result.add line
        result.add sortBlock(lines, i, last, errors)
        result.add lines[last]
        i = last + 1
        continue
    result.add line
    inc i

when isMainModule:
  var lines: seq[string]
  for line in stdin.lines: lines.add line
  for line in normalise(lines): stdout.writeLine line
