## devlog: 2 Dec 2026 B | The same calls, in bytes | The second Erlang builder is ported: it writes the abstract format, the bytes `gleam build` gives to Erlang. The port rebuilds the standard library's files byte for byte.
## kind: port
import std/[json, options, os, strformat, strutils, sequtils]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import pkg/bigints
import gleam_in_nim/src_span
import gleam_in_nim/erlang_generation

nbInit
nb.usePost()

const here = currentSourcePath().parentDir
const data = here / "data" / "the_same_calls_in_bytes"
let sizes = parseJson(readFile(data / "sizes.json"))
let calls = parseJson(readFile(data / "calls.json"))
let packages = parseJson(readFile(data / "packages.json"))
let erlcheck = readFile(data / "erlcheck.out.txt").strip
let abstrcheck = readFile(data / "abstrcheck.out.txt").strip
let area = readFile(data / "area.out.txt").strip

proc thousands(n: int): string = insertSep($n, ',')

# The numbers of the text come from the lines the two checks printed:
# "ok: binary (binary), N scripts, N calls, N lines and N bytes of output identical, N of the ..."
proc numbers(line: string): seq[int] =
  for word in line.replace(",", " ").splitWhitespace:
    if word.allCharsInSet(Digits): result.add parseInt(word)
let fuzz = numbers(erlcheck.splitLines[^1])
let rebuilt = numbers(abstrcheck.splitLines[^1])
let compiledPackages = numbers(abstrcheck.splitLines[0])[0]
let realCalls = numbers(abstrcheck.splitLines[1])[1]
let
  rustLines = sizes["rust_lines_ported"].getInt
  nimLines = sizes["nim_lines"].getInt
  textLines = sizes["rust_lines_file"].getInt - rustLines
  positionKinds = sizes["position_kinds"].getInt
  escriptLines = readFile(here.parentDir.parentDir / "tools" / "abstr2calls.escript").countLines
  usedKinds = calls["used"].len
  never = calls["never"].mapIt("`" & it.getStr & "`").join(", ")
var stdlibFiles, stdlibBytes: int
for package in packages:
  if package["package"].getStr == "gleam_stdlib":
    stdlibFiles = package["files"].getInt
    stdlibBytes = package["bytes"].getInt

nbText: fmt"""
## The short version

- Gleam's Erlang code generator talks to a builder, and there are two builders. The first
  writes Erlang source, and [was ported three weeks ago](../the-erlang-builder/). The second
  writes the same module as **data**: Erlang's *abstract format*, the tree the Erlang compiler
  makes after parsing, encoded in bytes. That is the `.abstr` file `gleam build` writes. This
  step ports it: the last {thousands(rustLines)} lines of `erlang-generation/src/lib.rs`, so
  that file is now whole in Nim.
- Against the Rust builder: **{thousands(fuzz[0])} random scripts, {thousands(fuzz[1])}
  calls, {thousands(fuzz[3])} bytes of output, identical**, the first time the two ran side
  by side. {thousands(fuzz[4])} of those scripts end in an internal error, with the same
  message.
- Against real files: a small Erlang script reads an `.abstr` file back into the calls that
  write it. The reference compiler compiled {compiledPackages} packages of the corpus; the Nim
  builder replayed the {thousands(realCalls)} calls and wrote the same **{rebuilt[0]} files,
  {thousands(rebuilt[1])} bytes**. The {stdlibFiles} modules of the standard library are among
  them, which is what the roadmap asked of this step.
- The interesting part is what the second builder has to know that the first did not: how
  many things are in every list **before** the list is over, which **line** each thing is
  on, and what the escapes in a string **mean**.

## One module, two outputs

The code generator makes calls: start a function, start a tuple, an atom, an integer, end the
tuple, end the function. Here are those calls once, as a generic proc, given to both builders.
The page runs this code as it is built.
"""

nbCode:
  const source = "// a module\n\npub fn main() {\n  #(ok, 42)\n}\n"
  proc at(text: string): SrcSpan =
    ## where `text` is in the source, in bytes
    initSrcSpan(source.find(text), source.find(text) + text.len)

  proc module[Builder](b: var Builder) =
    b.moduleDeclaration(newErlangModuleName("my/app"))
    let function = b.startFunction(at("pub fn"), "main", 0, newSeq[(SrcSpan, string)]())
    let tup = b.startTuple(at("#("))
    b.atomExpression(at("ok"), "ok")
    b.intExpression(at("42"), initBigInt(42))
    b.endTuple(tup)
    b.endFunction(function)

  var text = default(ErlangSourceBuilder)
  module(text)
  echo text.intoOutput()

nbCode:
  var binary = newErlangBinaryBuilder(some(initLineNumbers(source)))
  module(binary)
  let bytes = binary.intoOutput()

  var row = ""
  for i, byte in bytes:
    row.add toHex(byte).toLowerAscii & " "
    if i mod 16 == 15 or i == bytes.high:
      echo row
      row = ""

nbText: """
Those bytes are the [Erlang term format](../the-erlang-term-format/), the encoding the port
already had: `83` is its version, `6c` opens a list, `68` a tuple, `77` an atom, `61` a small
integer. To see what they say without an Erlang at hand, here is a reader for the six kinds of
value this page meets. It is not part of the port, only of this page.
"""

nbCode:
  proc read(bytes: seq[uint8], i: var int): string =
    let tag = bytes[i]
    inc i
    case tag
    of 97:                                    # a small integer
      result = $bytes[i]
      inc i
    of 70:                                    # a float: its 64 bits
      var bits = 0'u64
      for _ in 1 .. 8:
        bits = bits * 256 + uint64(bytes[i])
        inc i
      result = $cast[float64](bits)
    of 119:                                   # an atom: its length, then its name
      let length = int(bytes[i])
      result = cast[string](bytes[i + 1 .. i + length])
      i += 1 + length
    of 104:                                   # a tuple: how many, then each
      let count = int(bytes[i])
      inc i
      var items: seq[string]
      for _ in 1 .. count: items.add read(bytes, i)
      result = "{" & items.join(",") & "}"
    of 108:                                   # a list: how many (4 bytes), each, the tail
      var count = 0
      for _ in 1 .. 4:
        count = count * 256 + int(bytes[i])
        inc i
      var items: seq[string]
      for _ in 1 .. count: items.add read(bytes, i)
      discard read(bytes, i)
      result = "[" & items.join(",") & "]"
    of 106: result = "[]"                     # the empty list
    else: raiseAssert "a tag this page does not read: " & $tag

  proc term(bytes: seq[uint8]): string =
    var i = 1   # after the version
    read(bytes, i)

  echo term(bytes).replace("},{function", "},\n {function")

nbText: """
That is the module as the Erlang compiler would hold it after reading the text above:
a list of *forms*. `{attribute,0,module,my@app}` is `-module(my@app).`; the function is a
`{function,Line,Name,Arity,Clauses}` with one clause, whose body is a tuple of an atom and an
integer. The Erlang documentation lists every shape in
[The Abstract Format](https://www.erlang.org/doc/apps/erts/absform.html), and the Rust source
quotes it above each function, a habit the Nim keeps:
"""

nbText: """
```nim
proc startTuple*(self: var ErlangBinaryBuilder, location: SrcSpan): ListEnder =
  self.newExpression()
  self.position.add atTuple()

  # {E_1, ..., E_K}
  #   becomes
  # {tuple,ANNO,[Rep(E_1), ..., Rep(E_k)]}
  self.etf.smallTuple(3)
  self.etf.atom("tuple")
  self.annotation(some(location))

  self.etf.startList()
```
"""

nbNote(fmt"""
Why write data when Erlang reads text perfectly well? I did not find the reason written down,
so this is what the code shows, not what its authors said: text has to be printed here and
then scanned and parsed there, and it has to be *valid* text, with atoms quoted, operators
parenthesised and strings escaped the Erlang way. The abstract format skips all of it: the
text builder is {thousands(textLines)} lines, this one is {thousands(rustLines)}, and most of
the difference is the pretty printing. At the pin, `gleam build`, `run` and `export` ask for
the binary output; `gleam publish` and `compile-package --no-beam` ask for the text
(`erlang_output` in `compiler-cli/src/` of the Gleam repository).
""", nkGleam, "Why two builders")

nbText: """
## What the bytes need that the text did not

### How many

Text can be written as it comes: a comma before every item but the first, a `}` at the end.
The text builder's positions say just that: `Tuple { first: true }`. In the term format a list
starts with its **length**, and the length is not known when the list starts. So the encoder
writes four zero bytes and hands back a `ListEnder`, a token that remembers where they are;
`endList(token, count)` goes back and fills them in. And somebody has to count, so the
positions of this builder hold numbers: `Tuple { items: 2 }`.

That is also why the `start` procs return something here. For the text builder every one of
them returned `Unit`, and the pairing of `start` and `end` was only good manners. Here
`startTuple` returns the `ListEnder` that `endTuple` needs.
"""

nbCode:
  var wrong = newErlangBinaryBuilder(none(LineNumbers))
  discard wrong.startFunction(at("pub fn"), "f", 0, newSeq[(SrcSpan, string)]())
  discard wrong.startTuple(at("#("))
  wrong.atomExpression(at("ok"), "ok")
  wrong.atomExpression(at("ok"), "ok")
  try:
    wrong.typeVariable("A")   # a type, inside a tuple of values
  except AssertionDefect as error:
    echo error.msg

nbText: """
### Which line

Every node of the abstract format carries an annotation, and the one Gleam writes is a line
number: the `3` and the `4` in the term above. The code generator knows byte offsets (a
`SrcSpan`), so the builder is given the `LineNumbers` of the module, the table of where each
line starts, which the port [already had](../../coverage/) in `src_span.nim`. Forms that come
from nowhere in particular (attributes, types) get line 0. With the `-file` attribute that
names the `.gleam` file, this should be what makes the BEAM report Gleam lines in a crash; I
did not test a crash, only the numbers.

### What a string means

The text builder copied a string almost as it was, changing `\u{e9}` to Erlang's `\x{e9}` and
leaving the rest to Erlang's scanner. There is no scanner on this road. The abstract format
wants the characters themselves, so this builder decodes Gleam's escapes:
"""

nbCode:
  proc expression(body: proc (b: var ErlangBinaryBuilder)): string =
    ## the abstract format of one expression: the body of `f() -> EXPRESSION.`
    var b = newErlangBinaryBuilder(none(LineNumbers))
    let function = b.startFunction(at("pub fn"), "f", 0, newSeq[(SrcSpan, string)]())
    body(b)
    b.endFunction(function)
    let all = term(b.intoOutput())
    all[all.find("[],[],[") + 7 ..< all.len - 5]

  echo expression(proc (b: var ErlangBinaryBuilder) =
    b.stringExpression(at("ok"), "caf\\u{e9}\\n"))

nbText: """
`99,97,102,233,10`: c, a, f, é as one number, and a real line break. Around them is a
*binary with one utf8 segment*, which is what a Gleam `String` is on the BEAM. A string that
is itself the value of a bit array segment is written bare, without the wrapping, and the
builder knows which case it is in from the top of its stack.

Two more things that text hid. An atom that is a **value** in the program is not an atom in
the data, it is the description of one, `{atom,4,ok}`; the tags `tuple` and `function` around
it are plain atoms. The Rust keeps the two apart as `self.atom` and `self.etf.atom`, with a
comment where it matters, and so does the Nim (`atomRepresentation` and `etf.atom`). And a
float that is zero is written as a sign applied to `0.0`, so that `-0.0` survives:
"""

nbCode:
  echo expression(proc (b: var ErlangBinaryBuilder) = b.atomExpression(at("ok"), "ok"))
  echo expression(proc (b: var ErlangBinaryBuilder) = b.floatExpression(at("42"), -0.0))

nbNote(fmt"""
The translation is line for line: {thousands(rustLines)} lines of Rust, {thousands(nimLines)}
of Nim, the {positionKinds} kinds of position in the one shape of
[decision 0010](../../decisions/), every upstream comment kept. Three things are worth knowing.

**No trait, still.** The procs of the binary builder have the names of the source builder's,
and code that must work with both is generic, like `module` above. The Erlang code generator
will be written that way.

**`atom`, `int` and `float` got longer names.** They are private helpers upstream; `int` and
`float` are types in Nim, so they are `intRepresentation` and friends, after upstream's own
`variable_representation`.

**The builder keeps a copy of the line table.** Upstream borrows it (`Option<&LineNumbers>`).
One copy per module is cheap, and a borrowed pointer in Nim would be a promise nobody checks.
""", nkNim, "How it is written")

nbText: fmt"""
## Checked against Rust

The oracle of the last step, a Rust program that links Gleam's own crate at the pinned commit
and replays a script of calls, was generic over the builder from the start. It got a `binary`
mode, and so did its Nim twin; the output is the bytes in hexadecimal. The random scripts
needed three changes, because this builder reads what the other only copied:

- a script starts with a source text, so that locations have lines (one script in seven has
  none, and gets line 0 everywhere);
- the escapes in strings are valid, except in one script in twenty-five;
- an atom is sometimes longer than 255 bytes, which the term format writes differently.

```text
{erlcheck}
```

There was no first difference to tell a story about this time: the two were identical on the
first run. I take that less as skill than as what a line-for-line translation of code with no
arithmetic in it should do. The scripts that fail on purpose found the two oddities worth
writing down:

- **One error message names the wrong position.** Everywhere else the message shows the
  position that was on top of the stack. `bit_array_segment_specifiers` pops first and builds
  the message after, so it shows the one *underneath*. The port does the same, with a comment
  and a test.
- **One failure prints first.** A string with an escape that does not exist is printed on the
  standard output before the panic (a `println!` that reads like a debugging aid). The port
  prints it too, and the comparison covers what both programs print. The type checker never
  lets such a string reach code generation, so nobody should ever see either.
"""

nbText: fmt"""
## Checked against real files

Random scripts say the two builders agree. They do not say the scripts look like what the
compiler really asks for. For the text builder I rebuilt one real module by hand, in a long
test. This time the file itself can be asked: an `.abstr` file *is* the calls, as a tree. So
`tools/abstr2calls.escript`, {escriptLines} lines of Erlang, reads one with `binary_to_term`, walks the
forms and writes the script that would produce them: a `{{tuple,Line,Items}}` becomes
`start_tuple`, the items, `end_tuple`. Then:

1. the reference `gleam` compiles packages of [the corpus](../a-corpus-of-real-gleam/), each at
   its pinned commit;
2. the escript turns every `.abstr` file into a script;
3. the Nim builder replays the script;
4. the bytes are compared with the file.

```text
{abstrcheck}
```
"""

block:
  type Row = object
    package: string
    modules, bytes: int
  var rows: seq[Row]
  for package in packages:
    rows.add Row(package: package["package"].getStr, modules: package["files"].getInt,
      bytes: package["bytes"].getInt)
  nbFold("The packages, with their modules and bytes"):
    let t = tabella(rows, rownameCol = "package"):
      tabHeader "Rebuilt byte for byte", "the .abstr files the reference compiler wrote"
      fmtInteger()
      tabSourceNote "Compiled with gleam 1.19.2 from the commits pinned in corpus/corpus.json. Two more packages of the selection need dependencies that were not fetched."
      optCssTheme()
    nbTable t

block:
  var listing = ""
  for name, count in calls["used"]:
    listing.add &"{name}\t{thousands(count.getInt)}\n"
  nbFold("How often each call is in those files"):
    nbText "```text\n" & listing & "```"

nbText: fmt"""
Real code uses {usedKinds} kinds of call, `variable` far ahead of everything. Three are never
there: {never}. Records go to the `.hrl` header files, which the compiler writes as text. Only
the random scripts cover those three.

Two honest limits of this check. Where two different calls write the same bytes (a string, or
a bit array with one utf8 string segment on a single line), the escript picks one, so it
proves the bytes can be rebuilt, not that the compiler made exactly those calls. And it starts
from files the reference compiler wrote, so it says nothing yet about the Erlang code
generator, which is not ported: that one decides *which* calls to make.

And the other direction, as a last look: the bytes the Nim builder wrote for the `shapes`
module of [The BEAM, explained](../the-beam/), read by Erlang (OTP 25, `binary_to_term`) and
printed back as source by Erlang's own pretty printer.

```erlang
{area}
```
"""

nbNote(fmt"""
- Identical to the Rust builder on the random scripts above, output and error messages.
- {rebuilt[0]} real `.abstr` files of {compiledPackages} packages rebuilt byte for byte, the
  standard library included.
  The standard library's part now runs in CI (workflow *Smoke*, with OTP 28).
- `shapes.abstr` is rebuilt in the tests, with 100 of the random scripts as golden files.

Not checked: that the Erlang compiler of OTP 27 or newer accepts the files (they are the same
bytes as the reference's, which it does accept); a count that does not fit 32 bits; and the
check I announced in the last post, asking Erlang whether the text and the bytes of one script
are the same program. The Erlang in this sandbox is OTP 25, which cannot read the `~"..."`
strings the text builder writes, and the real files turned out to be the better witness.
""", nkDone, "What was verified")

nbText: """
## What this changes for the port

1. **`erlang-generation` is whole.** Both builders are ported and `conformant`; roadmap step
   `erlang-abstract-format` is done. Its condition was "byte identical `.abstr` files for
   `gleam_stdlib`": met for the builder, from the reference's own calls. It will be asked again,
   for real, when the port makes the calls itself.
2. **The Erlang code generator has both its outputs.** It should be written once, generic over
   the builder, as upstream is.
3. **A new oracle for that step: `abstr2calls`.** When the code generator is ported, its calls
   can be recorded and compared with the calls read back from the reference's `.abstr` file. A
   difference then names a call, not a byte offset.
4. **`tools/abstrcheck.sh` is the acceptance test of the Erlang backend in waiting.** Today
   the reference compiler makes the files and the port rebuilds them. With `GLEAM_BIN` pointing
   at the port, the same script will say whether the port's files are right.
5. **Next for this thread: types.** `type_.rs`, on top of the definitions the typed syntax
   tree shares with it.

## Sources

- `erlang-generation/src/lib.rs` in Gleam at the pin, v1.19.2, written by the Gleam
  contributors: every comment in the ported module is theirs. Who asks for which output:
  `compiler-core/src/codegen.rs` and the `erlang_output` options in `compiler-cli/src/`.
- [The Abstract Format](https://www.erlang.org/doc/apps/erts/absform.html) and
  [External Term Format](https://www.erlang.org/doc/apps/erts/erl_ext_dist.html), Erlang
  documentation. erlang.org cannot be reached from this sandbox: I used the quotations of the
  first in the Rust source, and Erlang itself (`binary_to_term`, `erl_pp`) as the judge.
- The packages rebuilt are listed, with authors and licences, in
  [A corpus of real Gleam](../a-corpus-of-real-gleam/). None of their code is in this
  repository.
- In this repository: `src/gleam_in_nim/erlang_generation.nim`,
  `tests/test_erlang_generation.nim`, `reference/erldump/`, `tools/erldump.nim`,
  `tools/erlfuzz.nim`, `tools/erlcheck.sh`, `tools/abstr2calls.escript`, `tools/abstrcheck.sh`,
  and `docs/devlog/data/the_same_calls_in_bytes/regenerate.sh` for the numbers of this page.
"""

nbSave
