## devlog: 8 Dec 2026 I | What is under the cursor | The first piece of the language server: given a byte of a module, find the smallest node of the typed tree that holds it, and say where its definition is. Identical to the Rust at every byte of thirteen hundred test modules and ten thousand broken ones.
## kind: port
import std/[os, strutils, tables]
import nimib
import ../blocks
import ../../tools/[lexdump, locatedump]

nbInit
nb.usePost()

const here = currentSourcePath().parentDir
const golden = here.parentDir.parentDir / "tests" / "golden"
const data = here / "data" / "under_the_cursor"

proc expectedBlocks(path: string): Table[int, string] =
  var current = -1
  for line in lines(path):
    if line.startsWith("== "):
      current = parseInt(line[3 .. ^1])
      result[current] = ""
    else:
      result[current].add line & "\n"

type Check = object
  modules, typed, identical, bytes: int

proc check(sources, expected: string): Check =
  ## The port's answers against the reference's, module by module.
  let blocks = expectedBlocks(expected)
  for line in lines(sources):
    inc result.modules
    let source = unescapeBytes(line)
    let got = dumpModuleLocate(source)
    if got.startsWith("ok\n") or got.startsWith("partial\n"):
      inc result.typed
      result.bytes += source.len + 1
    if got == blocks[result.modules]: inc result.identical

let lsp = check(golden / "locate" / "lsp.txt", golden / "locate" / "lsp.expected")
let infer = check(golden / "infer" / "modules.txt", golden / "locate" / "modules.expected")

var mutated = Check()
for line in lines(data / "mutate.out.txt"):
  # `seed 1: identical 5264, different 0 of 5264 modules (1565 typed)`
  let words = line.replace(",", "").replace("(", "").splitWhitespace
  mutated.identical += parseInt(words[3])
  mutated.modules += parseInt(words[7])
  mutated.typed += parseInt(words[9])

proc thousands(n: int): string = insertSep($n, ',')

proc answers(source: string, cursors: seq[int]) =
  ## For each cursor, the line of the module with a mark under the cursor, and
  ## what the port's `findNode` answers there.
  var runs: seq[(int, int, string)]
  for line in dumpModuleLocate(source).splitLines:
    let dash = line.find('-')
    let space = line.find(' ')
    if dash <= 0 or space < dash or not line[0].isDigit: continue
    runs.add (parseInt(line[0 ..< dash]), parseInt(line[dash + 1 ..< space]), line[space + 1 .. ^1])
  for cursor in cursors:
    let lineStart = source.rfind('\n', last = cursor - 1) + 1
    var lineEnd = source.find('\n', cursor)
    if lineEnd < 0: lineEnd = source.len
    echo source[lineStart ..< lineEnd]
    echo repeat(' ', cursor - lineStart) & "^"
    for (a, b, answer) in runs:
      if cursor >= a and cursor <= b:
        echo "  ", answer.split(" | ")[0]
    echo ""

nbText: """
## The short version

- A language server answers questions about a position in a file: what is this, what type
  does it have, where is it defined, where else is it used. Every one of those starts with the
  same step: find the node of the typed tree under the cursor. Upstream calls it `find_node`,
  and its answer is a `Located`.
- This step ports `find_node` (and its sibling `find_statement`) for every node of the typed
  tree, `Located` with its 27 variants, and the functions that turn a `Located` into a
  definition: the start of hover, go to definition and find references.
- The check asks both compilers at **every byte** of a module. On the code of upstream's
  language server tests (""" & $lsp.typed & """ modules), on the modules of its type checker
  tests (""" & $infer.typed & """) and on """ & thousands(mutated.modules) & """ broken
  variants of them (""" & thousands(mutated.typed) & """ still typed), the answers are
  identical.

## One byte at a time

A cursor is a byte offset. The question "what is here" has a precise answer: the smallest node
of the typed tree whose span holds that byte, along with what it means. Take a small module and
put the cursor in a few places:
"""

const example = """
pub type Pet {
  Pet(name: String, age: Int)
}

pub fn greet(pet: Pet, title: Result(String, Nil)) -> String {
  case title {
    Ok(t) -> t
    Error(_) -> pet.name
  }
}"""

nbCode:
  let source = example
  answers(source, @[
    source.find("Pet {") + 1,          # the type being defined
    source.find("name: String") + 1,   # a field label where it is defined
    source.find("title:"),             # a labelled argument of the function
    source.find("Ok(t)") + 3,        # a variable bound by a pattern
    source.find("pet.name") + 5,       # a field accessed on a record
  ])

nbText: """
Each answer is the `Located` variant and its span (in bytes), then `=>` and where go to
definition leads (`module@span`, with no module when it is this one), and after `types` where
go to type definition leads. The argument `title` is defined right there, so go to definition
has nowhere to go (`-`), but its type has three places to go: `Result`, `String` and `Nil`,
all in the prelude, which has no source and so no span. The field `name` leads back to its
definition in `Pet`. That is the whole of go to definition, minus turning bytes into lines and columns.
"""

nbNote("""
Upstream's `Located<'a>` borrows the nodes of the tree: `Located::Expression { expression:
&'a TypedExpr, .. }`. The port's `Located` holds a copy of the node instead. Nim passes an
object to a function by copy when it is small, so the address of a parameter can be the
address of a copy that is gone when the function returns; a copy made once, of the node that
is found, cannot dangle and costs little.
""", nkNim, "Copies, not borrows")

nbText: """
## What the walk looks like

`find_node` is a family of functions, one per kind of node, each asking its children first
and answering for itself when none of them does. A function definition asks its statements,
then its arguments (with a special answer for the label of an argument), then its return
annotation, and only then says "the head of the function" or "somewhere in its body". A few
rules are worth knowing, because they shape what the language server can do:

- **A block stops early.** Statements are in order, so once a statement starts after the
  cursor, nothing later can hold it.
- **The implicit callback of `use` is invisible.** `use x <- f()` turns the rest of the block
  into a function passed to `f`. The cursor never lands on that function as a whole, only on
  what is inside it.
- **An argument at its very end may be a label.** `f(wibble|)` could be the start of a label
  `wibble:`, so the answer carries the called function and its arguments, for completion.
- **A record update spread knows the other fields.** On `..pet` in `Pet(..pet, age: 3)` the
  answer lists the fields that are not being changed, for hover.

## How it was checked

The analysis oracle (the Rust program that runs upstream's type checker for the port's tests)
gained a `locate` section: for each byte of a typed module, it prints the variant of `Located`,
its span and its distinguishing fields, where go to definition and go to type definition lead,
and the span of the statement `find_statement` finds. Runs of bytes with the same answer are
collapsed into one line. `tools/locatedump.nim` prints the same for the port, and
`tools/locatecheck.sh` compares the two.
"""

nbCode:
  echo "language server test code:  ", lsp.identical, " of ", lsp.modules, " modules identical (",
    lsp.typed, " typed, ", thousands(lsp.bytes), " bytes)"
  echo "type checker test modules:   ", infer.identical, " of ", infer.modules, " modules identical (",
    infer.typed, " typed, ", thousands(infer.bytes), " bytes)"
  echo "broken modules, two seeds:   ", thousands(mutated.identical), " of ",
    thousands(mutated.modules), " modules identical (", thousands(mutated.typed), " typed)"

nbText: """
The first two lines run on this page, with the port, against the reference's answers stored in
`tests/golden/locate`; the third is from `tools/locatecheck.sh mutate`, which deletes, doubles
or copies a few bytes in each module, four times over, and asks both compilers again. Broken
modules matter: a file being edited is broken most of the time, and the language server must
still find its way in the parts that did type.

## What this changes for the port

- New: `src/gleam_in_nim/located.nim`, with `Located`, `ExpressionPosition`, every
  `findNode` and `findStatement`, and the definition and type definition locations. Upstream
  these live in four files (`ast.rs`, `ast/typed.rs`, `ast/constant.rs`, `build.rs`); here they
  are together, because the tree's own files are included by `ast.nim` before the type
  checker's types exist.
- New tools: `tools/locatedump.nim`, `tools/locatecases.nim`, `tools/locatecheck.sh`, and
  the oracle's `--only:locate`. `tests/test_locate.nim` replays the goldens.
- The roadmap step *lsp-engine* goes on: next, hover and go to definition, with a test harness
  that replays upstream's snapshots of them.

## Sources

- [`build.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/build.rs)
  (`Located`),
  [`ast.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/ast.rs),
  [`ast/typed.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/ast/typed.rs)
  and [`ast/constant.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/ast/constant.rs)
  (`find_node`), Gleam v1.19.2.
- The tests whose code is checked:
  [`language-server/src/tests`](https://github.com/gleam-lang/gleam/tree/v1.19.2/language-server/src/tests).
"""

nbSave
