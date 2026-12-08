## devlog: 8 Dec 2026 Z | Writing it for you | Code actions that write whole definitions from how they are used: a function, a variant, a type, a decoder of dynamic data, a JSON encoder. Every upstream test of these actions answers as upstream does.
## kind: port
import std/[json, options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

var byName = initTable[string, Case]()
var actionCases, checkedActions, identicalActions = 0
var titles = initOrderedTable[string, int]()
var familyChecked, familyIdentical = 0
const caseFamily = ["Generate function", "Generate type", "Generate dynamic decoder",
  "Generate to-JSON function"]
for c in readCases():
  byName[c.test] = c
  if c.kind != "action": continue
  inc actionCases
  if not c.isChecked: continue
  inc checkedActions
  let (got, want, _) = run(c)
  if got == want: inc identicalActions
  var title = parseJson(c.data["extra"]["titles"].getStr)[0].getStr
  # "Generate `Wibble` variant" names the type: count them together.
  if title.startsWith("Generate `") and title.endsWith("` variant"):
    title = "Generate `…` variant"
  elif title notin caseFamily:
    continue
  inc familyChecked
  if got == want: inc familyIdentical
  titles.mgetOrPut(title, 0) += 1

proc replay(test: string) =
  let (got, want, _) = run(byName["tests::action::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- Write the call first, the definition later: when a name is unknown, the type checker
  still works out what it should be from how it is used, and these code actions write
  the missing function, variant or type from that.
- Two more write code for a type you already have: a decoder of dynamic data (what
  arrives from JSON, Erlang or JavaScript) and an encoder to JSON.
- **""" & $familyIdentical & " of " & $familyChecked & """** upstream tests of these
  actions answer as upstream does; with the earlier parts
  ([small fixes](../small-fixes-first/), [case expressions](../rewriting-a-case/),
  [rewrites](../same-code-another-shape/), [extractions](../giving-it-a-name/),
  [filling in the blanks](../filling-in-the-blanks/)),
  **""" & $identicalActions & " of " & $checkedActions & """** tests of the ported actions
  (of """ & $actionCases & """ recorded).

## A function that does not exist yet

An unknown name is not the end of type checking. The checker gives it a fresh type
variable and keeps going, so a call to it still says how many arguments it takes and of
which types, and what the caller does with the result. The tree keeps an *invalid*
expression with that type and the name it could not find. "Generate function" reads it
back and writes the function after the one that uses it. Argument names come from the
variables passed in, then from labels, then from the types:
"""

nbCode:
  replay("generate_function_generates_argument_names_from_variables")

nbText: """
The return type is `a` because nothing constrains it yet. When the unknown name is
`other.wubble`, the function goes at the end of the module `other`, as `pub`, and the
action's edits are for that other file.

## A variant, and a type

The same trick works for a capitalised name: an unknown constructor whose expected type
is known becomes a new variant of that type, with the labels used at the call:
"""

nbCode:
  replay("generate_variant_with_labels_in_same_module")

nbText: """
When the type lives in another module, the action edits two files: the variant goes
there, and here the new name is imported the way its siblings are, unqualified if any of
them is, otherwise qualified in place:
"""

nbCode:
  replay("generate_unqualified_variant_in_other_module_adds_an_unqualified_import_if_other_variants_are_unqualified")

nbText: """
An unknown type in an annotation becomes a stub just before the definition that uses it,
with one parameter per argument it was given:
"""

nbCode:
  replay("generate_type_works_for_unknown_type_with_parameters")

nbText: """
## Decoders and encoders

Gleam reads outside data (JSON, Erlang terms, JavaScript objects) as `Dynamic`, and
decodes it with `gleam/dynamic/decode`; it writes JSON with the `gleam_json` package. The
two actions are offered only when the project depends on those packages. A record type
with several variants is tagged by a `"type"` field, each field is decoded with the
decoder of its type, the type itself recursively, and anything the action does not know
becomes a `todo` with a message:
"""

nbCode:
  replay("generate_dynamic_decoder_uses_smallest_possible_constructor_for_zero_value")

nbText: """
The last clause is the subtle one. A failing decoder still needs a value of the type, a
*zero value*, so the action looks for the variant with the fewest fields that it can
build out of zeros: not `Wobble`, which would need a `Wobble` to build (it keeps the path
of types it is inside to stop the loop), and not `WibbleWobble`, whose `Wibble` comes from
another package (zeros are built only for types of your own package). `Dummy` it can.

The encoder is the mirror image, with a `case` over the variants:
"""

nbCode:
  replay("generate_json_encoder_for_multi_variant_type")

nbText: """
## Notes from the port

- The language server's compiler keeps the modules of the root package only, while the
  port's test project keeps every module with source (so that hover and go to
  definition can look into dependencies). Generating a function in a module of a
  dependency must not be offered, so the generating actions check the package of the
  module they would edit (an upstream test, `do_not_generate_function_in_other_package`,
  caught this on the first run).
- When a zero value needs more than one module imported, upstream collects the modules
  in a hash set, so the order of the new imports would depend on hashing. The port keeps
  them in the order it meets them; no upstream test imports two.

The ported actions of this part and their tests:
"""

nbCode:
  for title, n in titles:
    echo ($n).align(3), "  ", title

nbText: """
## What this changes for the port

- `code_action.nim` gains the five actions above, with the decoder printer and the
  JSON encoder printer, and `LspModule` says which package a module belongs to.
- Next: the actions about imports and names (import a module, qualify or unqualify a
  name, fix a misspelt one, create a missing module), which finish the code actions.

## Sources

- [`language-server/src/code_action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/code_action.rs)
  and `code_actions` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/action.rs),
  Gleam v1.19.2.
- The packages the generated code calls:
  [`gleam/dynamic/decode`](https://hexdocs.pm/gleam_stdlib/gleam/dynamic/decode.html) and
  [`gleam_json`](https://hexdocs.pm/gleam_json/).
"""

nbSave
