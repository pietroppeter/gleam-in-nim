## devlog: 2 Dec 2026 H | Reading TOML, the bottom half | Gleam prints the TOML library's own errors when a gleam.toml is broken, so the port reads TOML with a translation of that library. Part one: the lexer, the parser and the decoders, identical to the Rust on two and a half million documents.
## kind: port
import std/[json, options, os, strutils]
import nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/toml_parser

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  cases = readFile(root / "tests" / "golden" / "toml" / "cases.txt").strip.splitLines
  data = parseFile(docsDir / "devlog" / "data" / "reading_toml" / "checks.json")

proc nimLines(): int =
  ## The lines of code of the port: no comments, no blank lines.
  for path in walkFiles(root / "src" / "gleam_in_nim" / "toml_parser" / "*.nim"):
    for line in lines(path):
      let s = line.strip
      if s.len > 0 and not s.startsWith("#"): inc result

var fuzzed = 0
for run in data["fuzz"]: fuzzed += run["documents"].getInt

nbText: """
## The short version

Break a `gleam.toml` and Gleam answers with the words of the library that read it:

```
error: File IO failure

An error occurred while trying to read this file:

    ./gleam.toml

The error message from the file IO library was:

    TOML parse error at line 2, column 11
  |
2 | version = "1.0"
  |           ^^^^^
missing patch version: 1.0
```

Everything from `TOML parse error` down comes from the Rust crate `toml`, the line, the column,
the caret and the message. A port that wants to print the same thing, byte for byte, has to
read TOML exactly the way that crate does. So this step translates it, and its licence ("MIT
or Apache-2.0") lets us
([decision 0015](../../decisions/#0015-toml-is-read-by-a-port-of-the-crates-gleam-uses)).

`toml` stands on a smaller crate, `toml_parser`, and this post is about that one, the bottom
half:

- **Ported:** all of `toml_parser` 1.1.3, the version in the reference compiler's lock file:
  """ & data["rust_lines"].getInt.thousands & """ lines of Rust became """ & nimLines().thousands & """ lines of Nim,
  in four files.
- **Checked:** a Rust program linked to the real crate and the Nim port read the same
  documents and print everything they found: tokens, events, decoded values, errors. They
  agreed on all """ & (cases.len + fuzzed + data["real"]["documents"].getInt).thousands & """ documents, from the first run.
- **Next:** the top half, the crate that turns events into tables and errors into that
  message with a caret.

## Three layers

Reading TOML happens in three passes, each simple enough to fit in your head.

1. The **lexer** cuts the text into tokens: brackets, `=`, strings, whitespace, and *atoms*,
   anything else up to the next special character. Every byte ends up in exactly one token.
2. The **parser** walks the tokens and announces what it sees as **events**: *a table header
   opens*, *here is a key*, *here is a value*. It does not build anything.
3. The **decoders** look inside one key or value: remove quotes, resolve escapes like `\n`,
   drop the `_` from `1_000`, and say whether `1979-05-27` is a date or `0x1F` a number.

Here is the port on three lines of a `gleam.toml`, while this page is built:
"""

nbCode:
  let source = newSource("name = \"app\"\n[dependencies]\ngleam_stdlib = \">= 0.44.0\"\n")
  var line = ""
  for token in source.tokens:
    line.add ($token.kind)[2 .. ^1] & " "
  echo line

nbText: """
The atoms `name` and `gleam_stdlib` are not keys yet. That is for the parser to decide, from
where they are:
"""

nbCode:
  let events = newEventList()
  parseDocument(source.tokens, events, ignoreErrors())
  for event in events.events:
    if event.kind in {ekWhitespace, ekNewline}: continue
    echo ($event.kind)[2 .. ^1].alignLeft(16), source.get(event).get.raw

nbText: """
## A parser that never gives up

A compiler's parser often stops at the first error. This one never does: on a broken
document it reports what is wrong, turns the bad tokens into `Error` events, and carries on to
the end. The layer above then knows every error at once, and every byte of the input is still
in some event. Here are four mistakes in four lines:
"""

nbCode:
  let broken = newSource("[package\nname = app\nversion = \"1.0.0\" \"again\"\nlicences = [\"MIT\" \"Apache-2.0\"]\n")
  let errors = new seq[ParseError]
  let brokenEvents = newEventList()
  parseDocument(broken.tokens, newValidateWhitespace(brokenEvents, broken), collectErrors(errors))
  for event in brokenEvents.events:
    if event.kind == ekScalar:
      var value = ""
      discard broken.get(event).get.decodeScalar(value, collectErrors(errors))
  for e in errors[]:
    let at = e.unexpected.get
    let before = broken.input[0 ..< at.start]
    echo e.description, ": line ", before.count('\n') + 1, ", column ",
      at.start - before.rfind('\n'),
      (if at.len > 0: ", `" & broken.input[at.start ..< at.`end`] & "`" else: "")

nbText: """
`string values must be quoted` comes from the decoder, which looked at `app` and found neither
a number nor a date nor `true`. `missing comma between array elements` comes from the parser,
with an empty span where the comma should be.

## The decoders

Most of the crate is here, in about 1,300 lines of Rust: one decoder per kind of string, and
one for everything unquoted, which must tell integers, floats, booleans and dates apart and
explain what is wrong with each.
"""

nbCode:
  for text in ["\"tab\\there\"", "'C:\\no\\escapes'", "1_000", "0xdead_beef", "0X1F",
               "1__0", "+inf", "1979-05-27T07:32:00Z", "\"\\u00e9t\\u00e9\"", "\"\\uD800\""]:
    let raw = newSource(text).get(newSource(text).tokens[0])
    var value = ""
    let errors = new seq[ParseError]
    let kind = raw.get.decodeScalar(value, collectErrors(errors))
    let shown = "\"" & value.multiReplace(("\t", "\\t"), ("\\", "\\\\")) & "\""
    var line = text.alignLeft(24) & ($kind.kind)[2 .. ^1].alignLeft(10) & shown
    for e in errors[]: line.add "   (" & e.description & ")"
    echo line

nbText: """
Note that the decoders always produce a value, also when they complain: `0X1F` is still
hexadecimal `1F`, `"\uD800"` (half of a UTF-16 pair, not a character) becomes the replacement
character `�`. The layer above decides whether an error stops the reading.

## How it was checked

The test is the one the port uses for every piece taken from outside Gleam's own code: a Rust
program linked to the real crate, at the version of the reference compiler's lock file, reads
documents and prints one line for each, with every token, every event, every decoded key and
value, and every error with its spans. A Nim program prints the same line for the port. The
lines must be equal.
"""

nbText: """
| Documents | How many | Different |
| --- | ---: | ---: |
| Committed goldens: the inputs of the crate's own unit tests (alone, as a value, as a key), every `gleam.toml` and `manifest.toml` of the Gleam repository, and 1,000 random mutations of them | """ & cases.len.thousands & """ | 0 |
""" & (block:
  var rows = ""
  for run in data["fuzz"]:
    rows.add "| Random mutations, seed " & $run["seed"].getInt & " | " & run["documents"].getInt.thousands & " | " & $run["different"].getInt & " |\n"
  rows) & """| Every `.toml` file in the sandbox, """ & data["real"]["files"].getInt.thousands & """ of them (mostly `Cargo.toml` files of Rust crates), with the base documents | """ & data["real"]["documents"].getInt.thousands & """ | """ & $data["real"]["different"].getInt & """ |

A mutation inserts, deletes or repeats a few pieces of a document: a bracket, a quote, `\r`
without `\n`, `0x`, an emoji, a byte order mark. Most mutated documents are broken in some
way, which is the point: errors are what this step is for.

The committed goldens run with the other tests, in CI, without Rust. The random runs and the
run on real files are `tests/differential/toml/run.sh fuzz` and `run.sh real`, on any machine
with cargo.
"""

nbNote("""Everything agreed on the first run. The crate is written in a very plain style: no
parser library, no macros, a `match` on every token kind with every kind listed, so a
translation can follow it line by line. The one thing to get right was how
winnow's `find_slice` picks between two needles (the first place where either starts), which
the lexer uses to find the end of a multi-line string.""", nkDone, "No surprises")

nbText: """
## Rust to Nim

The port follows the porting guide, with three differences that the files list at the top:

- **A trait with many implementations.** Upstream, whoever wants the events implements
  `EventReceiver`, a trait with one method per event, seventeen of them. The crate implements
  it for a list, for a validator of whitespace and for a guard against deep nesting, and wraps
  them inside each other. In Nim it is a `ref object` with a single method, `receive`, given
  the kind of event; small procs with the upstream names call it, so the parser still reads
  `receiver.arrayClose(span, error)`.
- **Borrowed strings.** Rust's decoders take slices of the input (`&str`) and slice them
  further. The port passes indices into the raw text instead, which is what `offset_from`
  computes upstream anyway, to put spans in the errors.
- **Errors go to a sink.** Upstream reports errors to an `ErrorSink`, implemented for a
  closure, a vector and an `Option`. Here the sink is a closure, and three procs make the
  other two.
"""

nbNote("""The crate can be built with an `unsafe` feature, which skips the checks that a slice
falls on a character boundary. Each such place is written twice upstream, once per setting,
which is part of why 4,000 lines became fewer than 2,000. The port has the safe half.""", nkNim, "Half the lines")

nbText: """
## What this changes for the port

- `src/gleam_in_nim/toml_parser.nim` and its four modules are the TOML lexer, parser and
  decoders of the port. Nothing in the compiler uses them yet.
- [Decision 0015](../../decisions/#0015-toml-is-read-by-a-port-of-the-crates-gleam-uses):
  TOML is read by a port of the crates Gleam uses, the reading half only, at the versions of
  the reference compiler's lock file; serde is replaced by readers written for Gleam's config
  types.
- Next in the step `toml` ([Roadmap](../../roadmap/)): the crate `toml`, which turns events
  into tables (catching duplicate keys and tables defined twice), and its error type, whose
  `Display` is the message with a caret. Then `gleam.toml` and `manifest.toml` themselves.

## Sources

- The crate `toml_parser` 1.1.3+spec-1.1.0, from crates.io, in the
  [toml-rs repository](https://github.com/toml-rs/toml/tree/main/crates/toml_parser)
  (MIT OR Apache-2.0). Its unit tests are the source of the first cases.
- winnow 1.0.4 (`src/stream/mod.rs`, `src/stream/token.rs`), for what `find_slice`,
  `offset_for` and `TokenSlice` do.
- The reference compiler's `Cargo.lock` at v1.19.2, for the versions.
- The error at the top was printed by the reference `gleam` 1.19.2 in this sandbox, on a
  `gleam.toml` with `version = "1.0"`.
- The TOML specification itself was not read for this step (toml.io cannot be reached from the
  sandbox): here the crate is the specification.
"""

nbSave
