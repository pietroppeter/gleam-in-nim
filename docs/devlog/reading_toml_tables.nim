## devlog: 2 Dec 2026 M | Reading TOML, the top half | From events to tables, and from errors to the message with a caret that Gleam prints: the crate toml ported, and the reference gleam shown to print the same thing on six thousand broken gleam.toml files.
## kind: port
import std/[json, options, os, strutils]
import nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/toml

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  cases = readFile(root / "tests" / "golden" / "toml" / "cases.txt").strip.splitLines
  data = parseFile(docsDir / "devlog" / "data" / "reading_toml_tables" / "checks.json")

proc codeLines(files: openArray[string]): int =
  ## The lines of code of the port: no comments, no blank lines.
  for name in files:
    for line in lines(root / "src" / "gleam_in_nim" / name):
      let s = line.strip
      if s.len > 0 and not s.startsWith("#"): inc result

var fuzzed = 0
for run in data["fuzz"]: fuzzed += run["documents"].getInt

nbText: """
## The short version

[The bottom half](../reading-toml/) cut a TOML document into tokens and events. This step
ports the top half, the crate `toml` 1.1.4 (with `toml_datetime` 1.1.1 for dates). It does two
things:

- It turns the events into **tables**: `[package]` opens a table, `a.b.c = 1` makes two tables
  on the way, and a key or a table defined twice is an error.
- It turns an error into the **message** Gleam prints: line, column, the line itself, and a
  caret under the culprit.

Numbers:

- **Ported:** the reading half of the parser and its error type, and the date parser, in two
  files of """ & codeLines(["toml.nim", "toml_datetime.nim"]).thousands & """ lines of Nim. The
  Rust files they come from hold """ & data["rust_lines"].getInt.thousands & """ lines of code,
  part of which (serde support, conversions to numbers) is not needed yet.
- **Checked against the crate:** the table, with every key, value and span, and every error
  message, identical on """ & (cases.len + fuzzed).thousands & """ documents.
- **Checked against `gleam`:** """ & (data["gleam"]["goldens"].getInt + data["gleam"]["fuzz"].getInt).thousands & """ broken
  `gleam.toml` files, given to the reference compiler. For every one of them, its message is the
  crate's message, character for character. So the port can now print what `gleam` prints
  when a `gleam.toml` does not parse.

## From events to tables

Here is the port reading a small `gleam.toml`, while this page is built. Every key and value
keeps its span, the bytes it came from: that is what the error messages point at.
"""

nbCode:
  let text = """name = "app"
version = "1.0.0"
gleam = ">= 1.0.0"

[dependencies]
gleam_stdlib = ">= 0.44.0 and < 2.0.0"

[javascript.deno]
allow_net = ["example.com:443"]
"""
  var error = none(Error)
  let document = parse(text, error)
  proc show(table: DeTable, indent: string) =
    for key, value in table:
      let at = text[key.span.start ..< key.span.`end`]
      case value.value.kind
      of dvTable:
        echo indent, key.value, " (table)"
        show(value.value.vTable, indent & "  ")
      of dvString:
        echo indent, key.value, " = ", value.value.vString.escape, "   from bytes ",
          value.span.start, " to ", value.span.`end`
      else:
        echo indent, key.value, " = ", value.value.typeStr
  show(document.value.vTable, "")
  echo "error: ", error.isSome

nbText: """
`[javascript.deno]` made two tables: `javascript`, which nobody wrote as a header, and `deno`
inside it. The crate calls the first kind *implicit*, and the difference matters below.

## Defined twice

TOML forbids saying the same thing twice, and most of the code of this step is there to notice
it, in all the ways a table can come into being: a header, a dotted key, an inline table, an
array of tables. Each line below is one small document and the error the port gives for it:
"""

nbCode:
  for doc in ["a = 1\na = 2\n", "[a]\n[a]\n", "a.b = 1\n[a]\n", "[a.b]\n[a]\nc = 1\n",
              "x = {a = 1}\n[x.b]\n", "a = [1]\n[a.b]\n", "[[a]]\n[a]\n"]:
    var error = none(Error)
    discard parse(doc, error)
    let message = if error.isSome: error.get.message else: "fine"
    echo doc.replace("\n", "  ").alignLeft(26), message

nbText: """
The third and the fourth are the interesting pair. `[a.b]` then `[a]` is fine: `a` was only
implied by `a.b`, so a later `[a]` may still define it. `a.b = 1` then `[a]` is not: the dotted
key already defined `a`. The crate tells the two apart with two flags on every table,
*implicit* and *dotted*, and the port keeps them.

## The message

An error from either half has a span, the bytes it is about. The crate's `Display` turns that
into the message. The column counts characters, not bytes, so a line with `é` or `€` before
the error still puts the caret in the right place, and the carets never run past the end of the
line:
"""

nbCode:
  for doc in ["name = \"app\"\nversion = \"1.0.0\" \"again\"\n",
              "description = \"Gleam, en été\" x\n",
              "[dependencies]\nlustre = { version = \"~> 5.0\"\n"]:
    var error = none(Error)
    discard parse(doc, error)
    echo(if error.isSome: $error.get else: "(no error)")
    echo "---"

nbNote("""The output of `gleam build` on a `gleam.toml` holding the first of those documents
is this, and everything from `TOML parse error` down is what the port printed above:

```
error: File IO failure

An error occurred while trying to parse this file:

    ./gleam.toml

The error message from the file IO library was:

    TOML parse error at line 2, column 19
  |
2 | version = "1.0.0" "again"
  |                   ^
unexpected key or value, expected newline, `#`
```""", nkGleam, "What gleam prints")

nbText: """
## Dates

TOML has dates and times, and the crate parses them with its own small lexer in
`toml_datetime`, which knows how many days February has:
"""

nbCode:
  for doc in ["d = 1979-05-27T07:32:00Z", "d = 2000-02-29", "d = 1900-02-29",
              "d = 1979-05-27 07:32:00.5-07:00", "d = 1979-05-27T25:00:00",
              "d = 1979-05-27T07:32:00+07"]:
    var error = none(Error)
    let document = parse(doc, error)
    if error.isSome: echo doc.alignLeft(34), error.get.message
    else: echo doc.alignLeft(34), "read as ", document.value.vTable.get("d").get.value.vDatetime

nbText: """
Gleam's own files have no dates, but a `gleam.toml` with one must fail the same way, and it
does.

## How it was checked

The same test as for the bottom half, one level up: the Rust driver now also asks the crate
`toml` for the table and the errors of each document, and prints them, with every span, every
flag that shows, and every message as `Display` renders it. The documents are the ones of the
bottom half plus a few dozen written for this layer: tables defined twice in every
combination, dates with each part wrong, and nesting past the crate's limit of 80 levels.
"""

nbText: """
| Documents | How many | Different |
| --- | ---: | ---: |
| Committed goldens | """ & cases.len.thousands & """ | 0 |
""" & (block:
  var rows = ""
  for run in data["fuzz"]:
    rows.add "| Random mutations, seed " & $run["seed"].getInt & " | " & run["documents"].getInt.thousands & " | " & $run["different"].getInt & " |\n"
  rows) & """

Then the step that matters for the port: of those documents, the ones the crate cannot parse
were written, one at a time, as the `gleam.toml` of an empty project, and the reference
`gleam build` 1.19.2 was run on each. Its message, after *The error message from the file IO
library was*, was compared with the crate's rendering of the same error:
"""

nbText: """
| Broken `gleam.toml` files | How many | Printed as the crate renders them |
| --- | ---: | ---: |
| From the committed goldens | """ & data["gleam"]["goldens"].getInt.thousands & """ | """ & data["gleam"]["goldens"].getInt.thousands & """ |
| From random mutations, seed """ & $data["gleam"]["fuzz_seed"].getInt & """ | """ & data["gleam"]["fuzz"].getInt.thousands & """ | """ & data["gleam"]["fuzz"].getInt.thousands & """ |

Documents with a carriage return were left out of this last check: a terminal shows a lone
`\r` as a jump to the start of the line, so the comparison would test the terminal. They are
in the comparison with the crate.
"""

nbNote("""One thing is not here yet. The error at the top of
[the bottom half](../reading-toml/), `missing patch version: 1.0`, does not come from the
TOML syntax: the document is fine, and the version is wrong. That message comes from the next
layer, where serde reads the table into Gleam's `PackageConfig` and asks the Hex version parser
about the string. That layer is the next step.""", nkQuestion, "Not yet: errors about the values")

nbText: """
## Rust to Nim

- The crate's `Map` is an `IndexMap` in Gleam's build (a dependency turns on the feature
  `preserve_order`), so the tables keep the order of the document. The port keeps entries in a
  sequence with an index beside it. When a header reopens a table, the crate removes it with
  `shift_remove`, which moves the later entries up, and the port does the same, since the
  order shows in the tables.
- The parser descends into the table it is filling and changes it in place, where Rust hands
  out `&mut` references. The port makes `DeValue` a `ref object` for that.
- The serde `Deserializer` is not ported (decision 0015). The readers of Gleam's config types
  will read these tables directly, and report their errors through the same `Error` type.

## What this changes for the port

- `src/gleam_in_nim/toml.nim` reads a TOML document into tables, and `toml_datetime.nim` reads
  its dates, as the reference compiler does. A broken `gleam.toml` gets the same message.
- `tests/differential/toml/run.sh gleam` runs the check against the reference compiler again,
  on any machine with cargo and `gleam`.
- Next in the step `toml` ([Roadmap](../../roadmap/)): Gleam's `PackageConfig` and
  `Manifest`, read from these tables with the errors serde would give, checked on the
  snapshots of `compiler-core/src/config.rs` and on the corpus.

## Sources

- The crates `toml` 1.1.4+spec-1.1.0 and `toml_datetime` 1.1.1+spec-1.1.0, from crates.io, in
  the [toml-rs repository](https://github.com/toml-rs/toml) (MIT OR Apache-2.0); `serde_spanned`
  1.1.1 for how a spanned key compares.
- The reference compiler's `Cargo.lock` at v1.19.2, for the versions and for `indexmap` among
  the dependencies of `toml`.
- `compiler-core/src/error.rs` and `compiler-cli/src/config.rs` of Gleam v1.19.2, for how the
  error reaches the user.
- The outputs of the reference `gleam` 1.19.2, run in this sandbox.
"""

nbSave
