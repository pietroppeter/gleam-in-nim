## devlog: 8 Dec 2026 ZH | One table, shared | The port stops copying what every module knows about the others before typing it: whole projects build about twice as fast, and still identical to the reference. The project compiler step is done.
## kind: port
import std/[os, strutils]
import nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "sharing_interfaces"

proc numbers(line: string): seq[float] =
  for word in line.replace(",", " ").replace("/", " ").replace(";", " ").splitWhitespace:
    try: result.add parseFloat(word.strip(chars = {'s', ':'}))
    except ValueError: discard

proc summary(file: string): seq[float] =
  numbers(readFile(data / file).strip.splitLines[^1])

# The last line of tools/projectcheck.nim, before and after this change, and
# tools/speed.nim on gleam_stdlib (see regenerate.sh).
let before = summary("projectcheck.before.txt")
let after = summary("projectcheck.after.txt")
let (total, identical) = (int(after[1]), int(after[0]))
let ratioBefore = before[4] / before[3]
let ratioAfter = after[4] / after[3]
var stdlib: seq[float]
for line in readFile(data / "stdlib.txt").strip.splitLines:
  stdlib.add numbers(line.split(':')[1])[1]
let (refStdlib, copyStdlib, shareStdlib) = (stdlib[0], stdlib[1], stdlib[2])

func f(x: float, digits = 1): string = formatFloat(x, ffDecimal, digits)

nbText: """
## The short version

- Before typing a module, the port copied the interfaces of every module typed so far:
  every type, every function signature of the project. Now there is one table, shared by
  all the analyses, as upstream shares one persistent map.
- On every project of the corpus the port took **""" & f(ratioBefore) & """ times** the
  reference's time before, and **""" & f(ratioAfter) & """ times** after. On gleam_stdlib
  alone, """ & f(copyStdlib, 2) & """ s became """ & f(shareStdlib, 2) & """ s (the
  reference: """ & f(refStdlib, 2) & """ s).
- Nothing else changed: **""" & $identical & " of " & $total & """ builds** are still
  identical to the reference's.
- With this, the roadmap step *Project compiler* is done.
"""

nbText: """
## What was copied

A module is typed with the *interfaces* of the modules it may import: for each module, its
public types, its constructors, the types of its functions and constants. The package
compiler keeps them in a table, by module name, and adds a module's interface as soon as
that module is typed, so the next module can import it.

Upstream passes that table to each analysis as an `imbl::HashMap`, a persistent map: a
"copy" of it is a pointer and a reference count, and the two copies share everything until
one of them changes. The analysis takes it, and the type checker's environment takes it
again, for the cost of two pointers.

The port wrote it as a Nim `Table[string, ModuleInterface]`, a table of values. Nim's
assignment of such a table is a real copy, of every entry and everything inside it. So each
module copied the whole table twice before typing a line. In one package the table is
small; in a project it holds the interfaces of every dependency, and the copies were most
of the work.
"""

nbNote("""
`imbl` gives each analysis its own snapshot: if one changed the map, the others would not see
it. The port's analyses all see the same table. That is the same result only because no
analysis writes to it; the package compiler adds an interface between two analyses. Decision
[0019](../../decisions/#0019-the-interfaces-of-importable-modules-are-shared-by-reference) records the choice and
that condition.
""", nkNim, "Shared, not persistent")

nbText: """
## The change

One type, `ImportableModules`, a `TableRef[string, ModuleInterface]`: a reference to one
table. The analyser and the environment hold that instead of a table of values, and the
package compiler passes its own. A converter turns a table of values into one, so the tests
and tools that build a small table by hand did not change.

## How it was checked

The same check as [gleam build, by the port](../building-a-project/): `tools/projectcheck.nim`
builds every project of the corpus with the reference and with the port, for both targets,
and compares the build directories and what was printed.
"""

nbText: """
| | builds identical | reference | port | port / reference |
|---|---|---|---|---|
| copying the table | """ & $int(before[0]) & " of " & $int(before[1]) & " | " & f(before[3]) & " s | " &
  f(before[4]) & " s | " & f(ratioBefore) & """ |
| sharing the table | """ & $identical & " of " & $total & " | " & f(after[3]) & " s | " &
  f(after[4]) & " s | " & f(ratioAfter) & """ |

The times are the sums over the builds that succeeded and matched. The two builds of the
first run that did not match were the reference's warning that comes and goes (see the last
post); this time it did not come.
"""

nbText: """
The slowest builds now:
"""

nbCode:
  for line in readFile(data / "projectcheck.after.txt").strip.splitLines:
    if line.startsWith("slowest: "): echo line["slowest: ".len .. ^1]

nbText: """
The packages of `arc` are still about seven times slower than the reference; the profile of
the side quest [Where the time goes](../where-the-time-goes/) is the place to start from when
speed comes back on the roadmap, in the final audit.

## What this changes for the port

- The roadmap step *Project compiler* is done: upstream's tests reproduce, every corpus
  project builds identically, and the interfaces are shared.
- Decision 0019: the interfaces of importable modules are shared by reference. Code that
  writes to that table during an analysis must copy it first.

## Sources

- Upstream, at the pin: `compiler-core/src/build/package_compiler.rs` (the clone of
  `importable_modules`), `compiler-core/src/analyse.rs` and `compiler-core/src/type_/environment.rs`
  (the fields that hold it); the crate `imbl`.
- In this repository: `src/gleam_in_nim/typ/module_interface.nim` (`ImportableModules`),
  `src/gleam_in_nim/analyse.nim`, `src/gleam_in_nim/typ/environment.nim`,
  `src/gleam_in_nim/build/package_compiler.nim`, `tools/projectcheck.nim`,
  `tools/speed.nim`; the numbers in `docs/devlog/data/sharing_interfaces/`.
"""

nbSave
