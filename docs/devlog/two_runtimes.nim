## devlog: 8 Dec 2026 A | One typed tree, two runtimes | A side quest: four small Gleam programs through both of the port's code generators, then run on the BEAM and on Node. They agree on what a program does, and disagree, honestly, on what a number is.
## kind: side
import std/[os, strutils, tables]
import nimib
import ../blocks
import ../../tools/[erlgencheck, jsgencheck]
import ../../src/gleam_in_nim/javascript

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "two_runtimes"

# The programs, the typed trees upstream's checker made of them (once for each
# target, as `gleam build` does), and what each printed on each runtime:
# recorded by tools/tworuntimes.sh.
let sources = readSources(data / "cases.txt")
var erlangCases: Table[string, OracleCase]
for c in readOracle(data / "erlang_oracle.txt"): erlangCases[c.name] = c
var jsCases: Table[string, JsCase]
for c in readJsOracle(data / "javascript_oracle.txt"): jsCases[c.name] = c
let writeOut = readFile(data / "write.out.txt").strip

var runs: Table[string, seq[string]]
var current = ""
for line in lines(data / "runs.txt"):
  if line.startsWith("== "): current = line[3 .. ^1]
  else: runs.mgetOrPut(current, @[]).add line

proc printed(name, runtime: string): seq[string] =
  ## What a program printed, without the lines that say where `echo` was.
  for line in runs[name & " " & runtime]:
    if not line.contains(".gleam:"): result.add line

proc erlang(name: string): string = generate(erlangCases[name], sources[name]).erlang
proc js(name: string): string = generateJs(jsCases[name], sources[name], spMissing)

proc definition(code, start: string): string =
  ## The lines of a generated module from the one starting with `start` to the
  ## next empty line.
  var keep = false
  var lines: seq[string]
  for line in code.splitLines:
    if line.startsWith(start): keep = true
    if keep and line.len == 0: break
    if keep: lines.add line
  lines.join("\n")

proc gleamSource(name: string): string = sources[name].strip

let programs = @["fizzbuzz", "shapes", "bits_and_strings", "big_numbers"]

proc agreement(name: string): (int, int) =
  ## Lines printed alike on both runtimes, and lines in all.
  let a = printed(name, "erlang")
  let b = printed(name, "javascript")
  var same = 0
  for i in 0 ..< min(a.len, b.len):
    if a[i] == b[i]: inc same
  (same, max(a.len, b.len))

var table = "| Program | Lines printed alike | Differ |\n|---|---|---|\n"
for name in programs:
  let (same, total) = agreement(name)
  table.add "| `" & name & ".gleam` | " & $same & " of " & $total & " | " & $(total - same) & " |\n"

nbText: """
## The short version

- [Gleam, written in JavaScript](../the-javascript-generator/) ended with both of Gleam's code
  generators in Nim, each checked byte for byte against upstream's. That proves they write what
  upstream writes. It does not show anyone running what they write. So, a side quest: four small
  Gleam programs, typed by upstream's checker (the port's is still being written), turned into
  Erlang and JavaScript by **the port's** generators, and run on the BEAM and on Node.
- Everything ran. Where the programs only count, branch and build values, the two runtimes print
  the same thing. Where they differ, it is never the generators: it is the runtimes, in the places
  where the two are known to differ. Integers past 2⁵³ on JavaScript, a float that
  prints like an integer, a string that *is* a bit array on the BEAM.
- A practical lesson came free: the Erlang that Gleam 1.19.2 writes does not parse on the
  Erlang of this sandbox (OTP 25). The port runs it anyway, from the *abstract format*, the
  bytes `gleam build` hands to the Erlang compiler, which skip the parser altogether.

## Four programs

The programs are in `docs/devlog/data/two_runtimes/programs`, and print with `echo`, which needs
no standard library on either target. A tool, `tools/tworuntimes.sh`, types each one twice with
upstream's checker (once for each target, as `gleam build` does), generates with the port,
checks the port wrote what upstream's generators write, and runs:

```
""" & writeOut & """
```

Here is FizzBuzz's counting loop, as the port writes it for each runtime, on this page:
"""

nbCode:
  let countErlang = definition(erlang("fizzbuzz"), "count(")
  let countJs = definition(js("fizzbuzz"), "function count(")

nbText: """
```gleam
""" & definition(gleamSource("fizzbuzz"), "fn count(") & """

```

```erlang
""" & countErlang & """

```

```js
""" & countJs & """

```

(Shown as text rather than as the output of the block: nimib does not escape a block's output.)

The Erlang is the Gleam, nearly word for word: the BEAM loves a function that calls itself last,
and runs it in constant space. JavaScript does not, so the generator turns the recursion into a
`while (true)` loop, the arguments into `loop$` variables reassigned for the next turn. Two
very different programs, and both print FizzBuzz from 1 to 15.

## Where they agree, and where they don't

Comparing what each program printed, line by line (leaving out the lines where `echo` says
where it was called, which name the source differently in the two oracles):

""" & table & """

FizzBuzz is the same on both. The other three are worth a look.
"""

proc sideBySide(name: string): string =
  let a = printed(name, "erlang")
  let b = printed(name, "javascript")
  result = "```\n"
  for i in 0 ..< max(a.len, b.len):
    let x = if i < a.len: a[i] else: ""
    let y = if i < b.len: b[i] else: ""
    if x != y:
      result.add "BEAM: " & x & "\nNode: " & y & "\n"
  result.add "```"

nbText: """
### Numbers

```gleam
""" & definition(gleamSource("big_numbers"), "pub fn main") & """

```

The lines that differ:

""" & sideBySide("big_numbers") & """

On the BEAM an integer has as many digits as it needs. On JavaScript every number is a 64-bit
float, which holds integers exactly only up to 2⁵³; past it, `2⁵³ + 1` rounds back to `2⁵³`, and
25! keeps sixteen digits of its twenty-six. That is a known property of Gleam on JavaScript (its own
documentation could not be read from here: gleam.run is blocked); here it is, run. Division by zero agrees (zero, on both: Gleam defines it), and so does the sign of
`-7 / 2` and `-7 % 2`, because the generators take care of it: `div` and `rem` on the BEAM,
`Math.trunc` and `%` on Node, both truncating toward zero.

The last difference, `1.0 /. 0.0`, is in printing only: zero on both, but Node's `echo` cannot
tell `0.0` from `0`, because JavaScript cannot: they are the same number. (Past 2⁵³ it adds a `.0`:
`echo.mjs` prints a number as an integer only when `Number.isSafeInteger` says it is one.)

### Records

""" & sideBySide("shapes") & """

The same value, printed two ways: the floats `1.0`, `2.0` and `4.0` print as integers on Node,
for the same reason as above, and Node's `echo` shows the labels of the fields, which on the
BEAM are gone at runtime (a `Circle` is the tuple `{circle, 1.0}`). The areas, the `case` on
the variants and the `Ok` agree.

### Strings and bits

""" & sideBySide("bits_and_strings") & """

A Gleam `String` on the BEAM is a binary, and so is a `BitArray`: at runtime they are the same
thing, so `echo` of `<<word:utf8>>` cannot know it was not a string, and prints one. On Node a
string is a JavaScript string and a bit array an object of its own, and `echo` prints its bytes.
The `\x{1F30D}` is the BEAM's `echo` writing the globe as an escape; I did not dig into whether
that is OTP 25's choice of encoding for a terminal that is not one, or the same everywhere.
"""

nbNote("""
The first try at running the Erlang failed in the parser: `erlc` stopped at `~"FizzBuzz"`. Gleam
1.19.2 writes its strings as Erlang *sigils*, which this sandbox's Erlang (OTP 25) does not know.
The project's smoke test runs on OTP 28 for that reason. But the port also writes each module in
the abstract format, the parsed form of the program as an Erlang term, which is what `gleam
build` gives the Erlang compiler anyway. A twelve-line script, `tools/run_abstr.escript`, reads
it with `binary_to_term`, compiles it with `compile:forms` and runs `main`: no parser, and OTP 25
is happy. ([The BEAM, explained](../the-beam/) took the same detour with the reference compiler's
output, `abstr2beam.escript`.)
""", nkGleam, "Erlang without its parser")

nbText: """
## What this taught the port

- **Nothing to change in the generators.** All four programs, generated by the port, ran on both
  runtimes, and every difference is a difference of the runtimes. The port
  wrote exactly what upstream writes for each (the line above), so that was the expected answer,
  but now it has been seen running.
- **A rule, carried out here.** The Erlang source Gleam 1.19.2 writes needs a newer Erlang than
  OTP 25 (string sigils). AGENTS.md now says so, and points at `tools/run_abstr.escript` for
  running the port's Erlang on an older OTP, from the abstract format.
- **A tool, carried out here.** `tools/tworuntimes.sh` runs any Gleam program in
  `docs/devlog/data/two_runtimes/programs` through both generators and both runtimes. When the
  port's type checker lands it can replace upstream's in the first step, and the same programs
  become a test of the whole pipeline.
- **Something for the build step.** Running the JavaScript needed two things a build does:
  the prelude `gleam.mjs` beside the modules (copied here from upstream's
  `templates/prelude.mjs`), and the choice of whether the standard library is a dependency
  (without it, `echo` must not import `gleam/dict`). Both are the package compiler's job, the
  next port step of this thread; it should treat them as part of its output.

### Next side quests

- **Every `echo`, on both runtimes.** The differences above all came out through `echo`. A table
  of what `echo` prints for each kind of value on each target, from upstream's echo tests,
  would be a fun reference and a test of the two echo implementations at once.
- **How much bigger is JavaScript?** The recorded test cases hold both outputs for the same
  modules: lines of Erlang against lines of JavaScript, construct by construct, and which
  Gleam features cost the most on each.
- **Two runtimes, real projects.** Once the package compiler is ported, run a corpus project's
  own tests through both generators, as Gleam's CI does for the standard library.

## Sources

- The programs and the tools of this post: `docs/devlog/data/two_runtimes/programs`,
  `tools/tworuntimes.sh`, `tools/tworuntimes.nim`, `tools/run_abstr.escript`.
- Gleam's prelude for JavaScript,
  [`templates/prelude.mjs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/templates/prelude.mjs),
  Gleam v1.19.2.
- Erlang's [`compile:forms/2`](https://www.erlang.org/doc/apps/compiler/compile.html#forms/2) and
  [sigils](https://www.erlang.org/doc/system/data_types.html#sigil). (erlang.org cannot be
  reached from where this was written; that sigils need OTP 27 or newer is from memory, and what
  was checked is only that OTP 25 refuses them.)
- On JavaScript integers, MDN's
  [`Number.MAX_SAFE_INTEGER`](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Number/MAX_SAFE_INTEGER).
"""

nbSave
