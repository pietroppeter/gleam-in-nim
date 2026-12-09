## devlog: 9 Dec 2026 D | A faster lexer and parser | The first step of the performance phase: the port's lexer and parser do a fifth less work on the corpus and in the language server, and every token and tree they make is the same as before.
## kind: port
import std/[json, options, strutils]
import nimib
import tabelline, tabelline/nimib
import pkg/bigints
import gleam_in_nim/parse/literals
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "a_faster_lexer_and_parser"

# steps.json: callgrind's instructions of tools/frontbench.nim on a 20% sample, one row per
# change. session.json: callgrind on the language server session of the earlier posts.
# wall.json: tools/frontbench.nim on the whole corpus, before and after, in seconds.
let steps = parseJson(readFile(data / "steps.json"))["steps"]
let session = parseJson(readFile(data / "session.json"))
let wall = parseJson(readFile(data / "wall.json"))

proc millions(x: float): string = $int(x / 1e6 + 0.5)
proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 2)
proc percent(x: float): string = $int(x * 100 + 0.5) & "%"
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)

let first = steps[0]
let last = steps[steps.len - 1]
let parserCut = 1 - last["parser"].getFloat / first["parser"].getFloat
let lexerCut = 1 - last["lexer"].getFloat / first["lexer"].getFloat
proc sess(build, part: string): float = session[build][part].getFloat
let sessionParserCut = 1 - sess("after", "parseModule") / sess("before", "parseModule")
proc w(build, part: string): float = wall[build][part].getFloat

nbText: """
## The short version

- Pietro asked for a performance phase once the port was done. Its steps are on the
  [roadmap](../../roadmap/), phase 7; this is the one for the lexer and the parser, the code
  this thread wrote.
- A new tool, `tools/frontbench.nim`, lexes and parses every source of the corpus (""" &
  $wall["sources"].getInt & """ files, """ & $(wall["bytes"].getInt div 1_000_000) &
  """ MB) and prints a digest of every token and every tree.
- """ & $(steps.len - 1) & """ changes, measured one at a time, nearly all of one family: values that were copied are now moved, and two pieces of
  work that were done for every token are now done only when they matter. The parser does """ &
  percent(parserCut) & """ less work on the corpus, the lexer """ & percent(lexerCut) & """ less.
- In the language server session of the earlier posts (opening `alii__arc`, one hover),
  parsing takes """ & billions(sess("after", "parseModule")) & """ billion instructions instead
  of """ & billions(sess("before", "parseModule")) & """, """ & percent(sessionParserCut) &
  """ less. On the clock, the corpus parses in """ & secs(w("after", "parser")) & """ s
  instead of """ & secs(w("before", "parser")) & """ s.
- The digest is the same before and after, and so is everything else the port says: the
  corpus compiled to Erlang and JavaScript, its types, the language server's answers.

## The benchmark

The performance phase will share one benchmark (`docs/data/perf.json`, from the plan step).
Until it lands, this step measures the front end alone, where nothing else hides its changes:
`tools/frontbench.nim` reads every `.gleam` file of `.corpus-cache` once, then times the lexer
over every source (every token) and the parser (`parseModule`, which runs its own lexer).
With `--digest` it also hashes every token and every tree as `parsedump` prints them, so a
change that makes the front end faster has to leave the number alone.
"""

nbNote("""
The first run never ended. Upstream's lexer can be asked for tokens after an error, and some
errors do not consume the character that caused them, so asking again gives the same error
forever; the parser stops at the first one, and the doc comment of the port's `next` says so.
The benchmark's first loop did not stop. It does now, like the parser, and the lexer is
unchanged: that is upstream's behaviour.
""", nkWarning, "An endless loop that is upstream's")

nbText: """
Time on this machine is noisy, so each change was measured in instructions (callgrind's `Ir`)
on a fifth of the sources, and the clock was read only at the end, on all of them.

## The changes

Each row is one change, on top of the rows before it.
"""

block:
  type Row = object
    change, lexer, parser: string
  var rows: seq[Row]
  for step in steps:
    rows.add Row(change: step["change"].getStr, lexer: millions(step["lexer"].getFloat),
      parser: millions(step["parser"].getFloat))
  let t = tabella(rows, rownameCol = "change"):
    tabHeader "One change at a time", "millions of instructions, a fifth of the corpus"
    tabSourceNote "callgrind on tools/frontbench.nim --fast:20. The parser's column includes its own lexer. The lexer's column also counts a copy of each token that the benchmark's loop makes."
    optCssTheme()
  nbTable t

nbText: """
**The lexer's queue.** Upstream's lexer pushes tokens on a queue and pops them from its
front. The port popped with `seq.delete(0)`, which shifts what is left; the front is now an
index, and the queue is emptied when everything in it is taken. Tokens were also copied into
the queue (`emit` took them by value): they are moved now, with a `sink` parameter.

**Numbers.** Every integer literal was parsed with the general big-integer parser, as
upstream's `BigInt::parse_bytes` does. A literal with few enough digits always fits an
`int64`: those are now added up digit by digit and made into a big integer at the end. The
cutoff for each radix is computed from the type, so it cannot be wrong:
"""

nbCode:
  for radix in [2, 8, 10, 16]:
    echo "radix ", ($radix).alignLeft(3), " up to ", maxSmallDigits[radix], " digits"

nbCode:
  # A literal short enough for the fast path, one just past it, and one far past it: each
  # agrees with the big-integer parser on the same digits.
  for literal in ["1_000_000", "123456789012345678", "1234567890123456789",
                  "0xFFFF_FFFF_FFFF_FFFF_FFFF", "-42"]:
    let digits = literal.replace("_", "").replace("0x", "")
    let radix = if literal.startsWith("0x"): 16 else: 10
    echo literal.alignLeft(28), $parseIntValue(literal).get,
      (if parseIntValue(literal).get == initBigInt(digits, radix): "  same" else: "  DIFFERENT")

nbText: """
**Keywords.** Each name was looked up among the 22 keywords. Every keyword has 2 to 9
letters and starts with one of 12 letters, so most names are known not to be one at a glance.
A capitalised name was looked up too, as upstream does; no keyword starts with a capital, so
that lookup is gone.

**Moves in the parser.** Three copies of whole trees: the arguments of every function call
(`makeCall` took them by value and copied each one out of its box), and the parsed module,
copied once more when it was wrapped in a result. A `sink` parameter and a `move` at the last
use each.

**Tokens without an `Option`.** The lexer's `next` returns `Option[LexResult]`, as upstream's
iterator does. The parser now asks with `next(lexer, item)`, which fills a `LexResult` it
keeps and returns whether there was one, and saves building and taking apart an `Option` for
each token.

**The two slots.** Upstream's parser keeps two tokens of lookahead and shifts them at each
token:
"""

nbText: """
```rust
let t = self.tok0.take();
self.tok0 = self.tok1.take();
self.tok1 = next;
t
```

In Rust these are three moves, each a copy of a few bytes. In Nim each assignment of an
`Option` destroys what was there, and each `take` resets its source: hooks called a few
times a token. Two `swap`s move the same tokens with none of them, and the old first token
ends where it is returned. This was the largest single change.

**Unpacking a token.** Dozens of places read a token with `let (start, token, stop) = t0.get`,
which copies the token, and with it a name's string. Where the token is not read again they
now write `moveOut(t0.get)` (the move that works on JavaScript too, from part four of *Where
the time goes*). A script listed the places and what each read afterwards; the ones that put
the token back (`p.token0 = t0`) are left alone.

**Operators.** The precedence parser pushed operators on its stack by copying them out of
an `Option`; they are moved now.
"""

nbNote("""
What is left of the parser's time is spread thin: no copy left is more than a percent, and the
largest item is the lexer reading characters. The rest is the shape of the tree itself: an
untyped expression is 264 bytes and a statement 560, because the largest variant of each is
stored inline (decision 0010's shape for enums), so building one zeroes and moves that much.
Boxing the large variants would change every module that reads the tree, and the typer reads
it far more than the parser builds it: that is a question for the steps after this one.
""", nkNim, "What is left")

nbText: """
## In the language server

The same session as in the earlier posts, counted with callgrind:
"""

nbCode:
  # From session.json: the whole session, and parseModule with the lexer it runs.
  for build in ["before", "after"]:
    echo build.alignLeft(7), billions(sess(build, "total")).align(6), " billion in all,",
      billions(sess(build, "parseModule")).align(6), " in parseModule"

nbText: """
Parsing was """ & percent(sess("before", "parseModule") / sess("before", "total")) &
""" of the session and is now """ & percent(sess("after", "parseModule") / sess("after", "total")) &
""". On the clock the two builds are within the noise of this machine on that whole session;
on the corpus alone, where the front end is all there is, the lexer takes """ & secs(w("after", "lexer")) & """ s instead of """ &
secs(w("before", "lexer")) & """ s, and the parser """ & secs(w("after", "parser")) &
""" s instead of """ & secs(w("before", "parser")) & """ s.
"""

nbNote("""
`tools/frontbench.nim --digest` prints the same number before and after. The tests pass
(`tests/all.nim`, 838), and upstream's tests on Nim's JavaScript backend. The corpus compiles
to the same Erlang and JavaScript as the reference (`tools/difftest.nim`: 225 of 225, 94 of
94), `tools/wildtypes.nim` finds every public type the same (956 modules), and the language
server's answers in the session are byte for byte the ones before.
""", nkDone, "Same output")

nbText: """
## What this changes for the port

- **A benchmark for the front end.** `tools/frontbench.nim`, listed in *For coding agents*:
  run it with `--digest` before and after a change to the lexer or the parser.
- **The porting guide** has three more lines in *Copies that cost*: a parameter that keeps
  its argument is a `sink`; unpacking `x.get` into a tuple copies every field; values shifted
  through `Option` slots move best with `swap`.
- **Next for this thread:** the language server's own work (`perf-lsp`), on the same session.

## Sources

- The data: [`steps.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/a_faster_lexer_and_parser/steps.json),
  [`session.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/a_faster_lexer_and_parser/session.json) and
  [`wall.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/a_faster_lexer_and_parser/wall.json).
- Upstream's lexer and parser, `compiler-core/src/parse/lexer.rs` and
  `compiler-core/src/parse.rs`, in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src/parse), v1.19.2.
- The earlier measurements: [Where the time goes, part four](../where-the-time-goes-part-four/)
  and [part three](../where-the-time-goes-part-three/).
"""

nbSave
