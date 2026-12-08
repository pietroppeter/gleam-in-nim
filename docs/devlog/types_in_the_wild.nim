## devlog: 8 Dec 2026 H | What the type checker finds in real Gleam | A side quest: the port's type checker on every package of the corpus. It agrees with the reference compiler on every public type, and on the way it finds the most generic function, the longest type, the types everybody uses, and how many annotations could go.
## kind: side
import std/[algorithm, json, math, os, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import ../../tools/inferdump

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "types_in_the_wild"

# What `nim r -d:release tools/wildtypes.nim` wrote after typing the corpus
# (build/wildtypes/summary.json, copied here: the corpus is not in the repo).
let summary = parseJson(readFile(data / "summary.json"))
let totals = summary["totals"]
let notes = summary["annotations"]

proc n(node: JsonNode): int = node.getInt

type
  Total = object
    what: string
    number: int
  VarRow = object
    variables: string
    functions: int
  NamedRow = object
    name: string
    packages, functions: int
  Outcome = object
    outcome: string
    functions: int
proc thousands(x: int): string = insertSep($x, ',')
proc percent(part, whole: int): string = $int(round(100 * part / whole)) & "%"

let annotated = n(notes["same"]) + n(notes["more_general"]) + n(notes["errors"])
let generic = summary["most_generic"]
let longest = summary["longest"]

proc short(qualified: string): string =
  ## `gleam/http/response.Response` as `response.Response`, as a reader says it.
  let dot = qualified.rfind('.')
  let module = qualified[0 ..< dot]
  module.split('/')[^1] & qualified[dot .. ^1]

proc compact(t: string): string =
  ## A canonical type with short module names, and the prelude's without one.
  var word = ""
  proc flush(result: var string) =
    if '.' in word:
      let s = short(word)
      result.add(if s.startsWith("gleam."): s[6 .. ^1] else: s)
    else:
      result.add word
    word = ""
  for c in t:
    if c in {'a'..'z', 'A'..'Z', '0'..'9', '_', '/', '.'}: word.add c
    else:
      flush(result)
      result.add c
  flush(result)

proc values(source: string): string =
  ## The public values of a module as the port types it, and its errors.
  let dump = dumpModule(source)
  var section = ""
  for line in dump.splitLines:
    if line.startsWith("-- "): section = line[3 .. ^1]; continue
    if section == "values" and line.startsWith("Public "):
      let name = line[7 .. ^1].split(':')[0]
      if name.len > 0 and name[0] in {'a'..'z'}:
        result.add line[7 .. ^1] & "\n"
    if section == "errors" and line.len > 0 and line[0] in {'A'..'Z'}:
      result.add "error: " & line.split(' ')[0] & "\n"
  result = result.strip

nbText: """
## The short version

- The port's type checker can now type a whole module
  ([Typing a whole module](../typing-a-module/)). So it was let loose on the
  [corpus](../a-corpus-of-real-gleam/): """ & $n(totals["packages"]) & """ packages,
  """ & $n(totals["modules"]) & """ modules, each with its Hex dependencies typed first.
- **It agrees with the reference compiler on every public type:** """ &
  thousands(n(totals["identical"])) & """ public functions and constants, compared with what
  `gleam export package-interface` says, """ & $n(totals["different"]) & """ different. Every
  module typed, none failed.
- The most generic public function has **""" & $n(generic[0]["vars"]) & """ type variables**;
  the longest type is **""" & thousands(n(longest[0]["length"])) & """ characters** long.
  """ & percent(n(summary["type_variables"]["0"]), n(totals["public_functions_counted"])) & """ of public functions have no type variable at all.
- Of the """ & thousands(annotated) & """ functions written with annotations, """ &
  percent(n(notes["same"]), annotated) & """ get the very same type with every annotation
  removed. """ & percent(n(notes["more_general"]), annotated) & """ get a **more general**
  one, so there the annotation is a choice of the author, not a need of the checker; """ &
  percent(n(notes["errors"]), annotated) & """ no longer type at all.

## Typing a corpus without a package compiler

Typing one module needs the types of every module it imports, so modules go in order:
dependencies first, then the modules that import them. Upstream's package compiler does that,
and it is the step another thread is porting now. For this side quest a small stand-in in
`tools/wildtypes.nim` does just enough:

1. The reference compiler built every package of the corpus once
   ([What the reference says](../what-the-reference-says/)), so each package has its Hex
   dependencies on disk, its `manifest.toml` says in which order, and `interface.json` holds
   the public types the reference gave it.
2. For each package, the tool parses and types each dependency (once for every version and
   target), then the package itself, module by module in import order, with the port's
   `inferModule`.
3. It prints each public type in one canonical form, `module.Name(args)`, type variables named
   `a`, `b`, `c` in order of appearance, the reference's JSON the same way, and compares the two.
"""

nbNote("""
The stand-in is not the package compiler. It types `src/` only, not tests, never writes
caches, and reads the order of packages from `manifest.toml` instead of resolving it. That is
enough to give the type checker the modules it imports, which is all this question needs.
""", nkNim, "What the stand-in leaves out")

nbText: """
## Is it right?

Before any fun, the check. The reference compiler's interface of each package is the oracle:
"""

nbCode:
  let rows = @[
    Total(what: "packages", number: n(totals["packages"])),
    Total(what: "modules", number: n(totals["modules"])),
    Total(what: "modules typed", number: n(totals["modules_typed"])),
    Total(what: "public functions", number: n(totals["functions"])),
    Total(what: "public constants", number: n(totals["constants"])),
    Total(what: "same type as the reference", number: n(totals["identical"])),
    Total(what: "a different type", number: n(totals["different"])),
  ]
  let t = tabella(rows, rownameCol = "what"):
    tabHeader "The port's type checker on the corpus", "compared with gleam export package-interface"
    fmtInteger()
    tabSourceNote "Packages are counted once per place in the corpus (an example folder is a package too); dependencies are typed but compared only where they are in the corpus themselves."
    optCssTheme()
  nbTable t

nbNote("""
Every public type of every package, identical to the reference. The type checker passed
upstream's tests already; this is the first time it met real code at scale, with records,
opaque types, `use`, externals and generics all together, and it had nothing to say.
""", nkDone, "No differences")

nbText: """
## The most generic function

A type variable is a hole in a type that any type can fill: `fn(a) -> a` works for every `a`.
How many holes does real Gleam use? Over the """ & thousands(n(totals["public_functions_counted"])) &
  """ public functions of the distinct packages:
"""

nbCode:
  var hist: seq[VarRow]
  for k, v in summary["type_variables"]:
    hist.add VarRow(variables: k, functions: v.getInt)
  let h = tabella(hist, rownameCol = "variables"):
    tabHeader "Type variables per public function", "public functions by how many type variables their type has"
    fmtInteger()
    optCssTheme()
  nbTable h

nbText: """
The top of the list:
"""

nbCode:
  for f in generic.elems[0 ..< min(4, generic.len)]:
    echo f["vars"].getInt, "  ", f["package"].getStr, ": ", f["module"].getStr, ".", f["name"].getStr
    echo "   ", compact(f["type"].getStr)

nbText: """
The winners are where you would look for them: `qcheck`, a property testing library, maps six
generators into one (`map6`, seven variables: six inputs and the result), and the interpreter
inside `arc` threads six values of any type through a guard (`guarded7`, seven too). Below them, the interpreter of
[EYG](https://github.com/CrowdHailer/eyg-lang) carries its context as type variables in every builtin.

## The longest type

The canonical form spells each type with its module, so this is a fair ruler more than a
pretty one. The longest public type in the corpus:
"""

nbCode:
  for f in longest.elems[0 ..< min(3, longest.len)]:
    echo f["length"].getInt, " characters  ", f["package"].getStr, ": ", f["module"].getStr, ".", f["name"].getStr

nbFold("The longest type, in full"):
  nbCode:
    echo compact(longest[0]["type"].getStr)

nbText: """
Both are from [EYG](https://github.com/CrowdHailer/eyg-lang), a language whose type checker
and interpreter are written in Gleam: a type checker's own types are made of types, so they
nest deep.

## The types everybody uses

Which named types appear in public signatures, ranked by how many distinct packages use them:
"""

nbCode:
  var named: seq[NamedRow]
  for row in summary["named_types"].elems[0 ..< min(15, summary["named_types"].len)]:
    named.add NamedRow(name: compact(row["type"].getStr), packages: row["packages"].getInt,
      functions: row["functions"].getInt)
  let u = tabella(named, rownameCol = "name"):
    tabHeader "Named types in public signatures", "packages that use each, and public functions"
    fmtInteger()
    optCssTheme()
  nbTable u

nbText: """
The prelude wins, as it should, and `String` beats `Int`. Then `Option`, `BitArray` and
`Float`; `Dict` and the decoders of `gleam/dynamic/decode`; and the `Request` and `Response`
of `gleam_http`: a good part of the corpus serves web pages.

## Could the annotations go?

Gleam does not need annotations: a function's type is inferred from its body. Authors write
them anyway, for readers and for errors that point at the right place. So, for every function
with an annotation (public or private, with a Gleam body), the tool removed every annotation
of every function in the module, typed the module again, and compared.
"""

nbCode:
  let a = @[
    Outcome(outcome: "the same type", functions: n(notes["same"])),
    Outcome(outcome: "a more general type", functions: n(notes["more_general"])),
    Outcome(outcome: "an error", functions: n(notes["errors"])),
  ]
  let v = tabella(a, rownameCol = "outcome"):
    tabHeader "Annotated functions of the corpus, typed again without annotations"
    fmtInteger()
    optCssTheme()
  nbTable v

nbText: """
Most annotations repeat what the checker would find anyway. The other two rows are the
interesting ones, and a module small enough to run on this page shows both: each function
is written twice, with its annotations and without (`_bare`), and the port types them all:
"""

nbCode:
  echo values("""
pub type Response(body) { Response(status: Int, body: body) }
pub type Body { Text(String) Empty }

pub fn set_body(response: Response(Body), body: Body) -> Response(Body) {
  Response(..response, body: body)
}

pub fn set_body_bare(response, body) {
  Response(..response, body: body)
}

pub fn status(response: Response(Body)) -> Int { response.status }

pub fn status_bare(response) { response.status }
""")

nbText: """
**More general.** `set_body_bare` works on a response with any body, and may change the
body's type: `fn(Response(a), b) -> Response(b)`. The annotated `set_body` promises less on
purpose. This is the shape of `wisp.set_body` in the corpus, and of many of the """ &
  thousands(n(notes["more_general"])) & """ functions in that row: the author narrows a
generic type to the one the library means.

**An error.** `status_bare` reads a field of a value whose type is not known yet, and Gleam
does not guess records from field names: the access needs to know the type. The reasons the
corpus fails without annotations:
"""

nbCode:
  var kinds: seq[(string, int)]
  for k, v in notes["error_kinds"]:
    kinds.add (k[2 .. ^1], v.getInt)
  for (k, v) in kinds[0 ..< min(6, kinds.len)]:
    echo align(thousands(v), 6), "  ", k

nbText: """
`RecordAccessUnknownType` is far ahead: an annotation is most often needed so that
`value.field` works. Errors are put on the function whose span holds them, so a function
broken by a neighbour that lost its annotations counts as broken too: the row is a little
generous.

## What this taught the port

- **A test, carried out here.** `tools/wildtypes.nim` compares the type checker with the
  reference on every public type of the corpus, and found nothing. AGENTS.md now lists it
  with the other tools; it is the check to run after any change to the type checker, until the
  package compiler can run the same comparison on the corpus by itself.
- **Something for the package compiler, filed.** The first full run was stopped after more
  than half an hour. One reason: the analyser copies the table of importable modules it is
  given, as a Nim `Table` of values does, where upstream borrows an `im::HashMap`; with every
  module of a big dependency tree in that table, each module copies them all. The stand-in
  passes each module only what it imports (and what those import), which made wisp's run
  clearly faster, and the whole corpus then finished in under half an hour on one core. The
  roadmap step *package-compiler* now says it: share the interfaces (a `ref` or a borrowed
  table) instead of copying them.
- **Nothing to change in the type checker.** No difference on """ &
  thousands(n(totals["identical"])) & """ public types is the expected answer, but it had
  never been seen on real code.

### Next side quests

- **Hover over the corpus.** When the language server's hover lands, hover over every
  identifier of a corpus package and compare with the reference server: a test of the typed
  tree's locations that this post did not check.
- **The generic-free diet.** Two public functions out of three have no type variable. Which
  Gleam features do the others use, and does the style differ between libraries and
  applications?
- **What the warnings say about real code.** The tool collects warnings and throws them away;
  counting them (unused imports, deprecated functions, redundant patterns) would show what the
  corpus gets told most often.

## Sources

- The tool: `tools/wildtypes.nim`; its output, `docs/devlog/data/types_in_the_wild/summary.json`.
- The corpus: `corpus/corpus.json` (the list of packages, in
  [A corpus of real Gleam](../a-corpus-of-real-gleam/)), built by the reference compiler with
  `tools/golden.nim`.
- The oracle:
  [`package_interface.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/package_interface.rs),
  what `gleam export package-interface` writes, Gleam v1.19.2.
- The packages named above:
  [qcheck](https://github.com/mooreryan/gleam_qcheck),
  [arc](https://github.com/alii/arc),
  [eyg-lang](https://github.com/CrowdHailer/eyg-lang),
  [wisp](https://github.com/gleam-wisp/wisp).
"""

nbSave
