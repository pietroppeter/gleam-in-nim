## devlog: 2 Dec 2026 F | The resolver changes its mind | We built the test that will judge the port of Gleam's dependency resolver, and its first finding was about the judge: asked the same question twice, the reference does not always give the same answer.
## kind: research
import std/[json, os, strformat, strutils]
import nimib
import ../blocks

nbInit
nb.usePost()

const dataDir = currentSourcePath.parentDir / "data" / "the_resolver_changes_its_mind"
let data = parseFile(dataDir / "measure.json")

proc thousands(n: int): string = insertSep($n, ',')
proc percent(part, whole: int): string = formatFloat(100 * part / whole, ffDecimal, 1) & "%"

var universes, solved, oneAnswer, anotherError, otherVersions, solvedOrNot, seenAsIs = 0
var orderedStable = true
for run in data["runs"]:
  universes += run["universes"].getInt
  solved += run["solved"].getInt
  oneAnswer += run["one_answer"].getInt
  anotherError += run["another_error"].getInt
  otherVersions += run["other_versions"].getInt
  solvedOrNot += run["solved_or_not"].getInt
  seenAsIs += run["ordered_answer_seen_as_is"].getInt
  orderedStable = orderedStable and run["ordered_stable"].getBool
let
  runs = data["runs"][0]["runs"].getInt
  several = universes - oneAnswer

proc describe(universe: JsonNode): string =
  ## A universe of the test, written for people.
  result = "your project requires:\n"
  for requirement in universe["requirements"]:
    result.add "  " & requirement[0].getStr & "  " & requirement[1].getStr & "\n"
  result.add "the package repository has:\n"
  for name, releases in universe["packages"]:
    for release in releases:
      result.add "  " & name & " " & release["version"].getStr
      if release["retired"].getBool: result.add " (retired)"
      var needs: seq[string]
      for requirement in release["requirements"]:
        needs.add requirement[0].getStr & " " & requirement[1].getStr &
          (if requirement[2].getBool: " (optional)" else: "")
      if needs.len > 0: result.add ", which requires " & needs.join(" and ")
      result.add "\n"

proc answers(example: JsonNode): string =
  for i, answer in example["answers"].elems:
    result.add "answer " & $(i + 1) & ":\n"
    let text =
      if answer.getStr.startsWith("ok"): "the versions " & answer.getStr[3 .. ^1]
      else: parseJson(answer.getStr[6 .. ^1]).getStr.strip
    for line in text.splitLines: result.add "  " & line & "\n"

nbText: fmt"""
## The short version

- **What we built**: the judge for the port of `gleam deps`. A small Rust program calls the
  reference compiler's own `resolve_versions` on package repositories we invent, thousands at
  a time, and prints what it decides. The Nim port will have to print the same.
- **What it found first**: the reference disagrees with itself. We asked it about
  {thousands(universes)} invented repositories, {runs} times each. For {thousands(several)} of
  them ({percent(several, universes)}) it gave more than one answer: usually another error
  message ({thousands(anotherError)}), sometimes **other versions** ({thousands(otherVersions)}),
  a few times a solution in one run and an error in the next ({solvedOrNot}).
- **Why**: the requirements of a package sit in a hash map, and Rust shuffles hash maps on
  purpose, differently in every run. The solver meets the requirements in that order.
- **Is that a bug?** Not in the sense of a wrong answer: every set of versions it returns
  satisfies every requirement. But "print what the reference prints" needs one answer to aim at.
- **What we do**: the port takes requirements in the order of their names, and the judge is the
  reference with that one choice made. That build answered every question the same way on
  every run.

## What a resolver is for

A Gleam project says what it needs in `gleam.toml`, as requirements
([the previous step](https://github.com/pietroppeter/gleam-in-nim/pull/23) was about those):

```toml
[dependencies]
gleam_stdlib = ">= 0.44.0 and < 2.0.0"
lustre = "~> 5.0"
```

Each of those packages has many releases, and each release has requirements of its own, on
packages that have requirements of their own. The resolver must choose **one version of every
package** so that every requirement of every chosen release is met. Then `gleam` writes the
choice in `manifest.toml` and downloads exactly that.

It sounds like bookkeeping and it is one of the hard problems of computer science: there can be
an enormous number of combinations, and sometimes none works. Gleam solves it with
[pubgrub](https://github.com/pubgrub-rs/pubgrub), a Rust library that implements PubGrub, the
algorithm written for Dart's package manager. Its plan, in three verbs:

- **decide**: pick a package and a version for it (Gleam says which: the newest that fits, and
  a pre-release only when nothing else does);
- **propagate**: work out what that choice forces on other packages;
- **learn**: when two requirements collide, write down *why* as a new rule, go back, and never
  walk into the same wall again.

The rules it learns are also what makes its errors good. When there is no solution, it can say
which requirements, taken together, make one impossible.

## The judge

For the pretty printer and for versions, the port was checked against the Rust code itself: a
small Rust program links the real crate, a Nim program does the same job with the port, and the
two outputs must be the same file. The resolver gets the same treatment, and the judge had to
exist before the port, for a reason that will be clear in a minute.

The Rust program reads one invented world per line: what the project requires, what is locked
in the manifest, and a whole package repository (packages, releases, their requirements, some
optional, some releases retired). It hands them to upstream's `resolve_versions`, the function
`gleam deps download` calls, and prints either the versions or the error exactly as `gleam`
would show it. The worlds are small on purpose, up to seven packages with version numbers up
to 3, so that requirements collide: {percent(solved, universes)} have a solution.
"""

nbNote("""
The reference compiler at the pin needs a newer Rust than the sandbox has: it calls one function
of the standard library that our Rust still marks as unstable. `build.sh` lets that one
function through. It is the only liberty taken with the reference's own code.
""", nkInfo, "A small liberty")

nbText: fmt"""
## Same question, twice

Before writing a line of the port we ran the judge on the same file twice, as a sanity check.
The two outputs were not the same file.

So we measured. {thousands(universes)} worlds, each asked {runs} times, each time in a fresh
process:

| What the reference answered | Worlds | Share |
| --- | ---: | ---: |
| always the same thing | {thousands(oneAnswer)} | {percent(oneAnswer, universes)} |
| an error, but not always the same one | {thousands(anotherError)} | {percent(anotherError, universes)} |
| versions, but not always the same ones | {thousands(otherVersions)} | {percent(otherVersions, universes)} |
| sometimes versions, sometimes an error | {thousands(solvedOrNot)} | {percent(solvedOrNot, universes)} |

(One message ends with a list of package names that comes out in any order; we sorted that list
before counting, so it is not in these numbers.)

Here is the smallest world we found where the versions change:
"""

nbFold "The world":
  nbText: "```text\n" & describe(parseJson(data["examples"]["other_versions"]["universe"].getStr)) & "```"

nbText: "```text\n" & answers(data["examples"]["other_versions"]) & "```"

nbText: """
Both answers are right. Check any requirement in the fold against either line and it holds.
They are two different correct solutions, and which one you get depends on a coin that is
tossed when the program starts.

And the smallest one where the error changes:
"""

nbFold "The world":
  nbText: "```text\n" & describe(parseJson(data["examples"]["another_error"]["universe"].getStr)) & "```"

nbText: "```text\n" & answers(data["examples"]["another_error"]) & "```"

nbText: """
Both are true again: the project asks for two things that cannot be had, and the solver reports
whichever it runs into first.

## Where the coin is

A release, in upstream's `hexpm` crate, keeps its requirements like this:

```rust
pub struct Release<Meta> {
    pub version: Version,
    pub requirements: HashMap<String, Dependency>,
    // ...
}
```

A Rust `HashMap` does not keep the order in which things were put in, and it does not keep
*any* fixed order either: each run of a program seeds its hash maps with fresh random numbers,
a defence against attackers who would craft keys that collide. Walk the same map in two runs
and the entries come out in two orders. Upstream walks it to tell the solver what a release
needs:

```rust
for (name, dependency) in &release.requirements {
    // ...
    let _ = deps.insert(name.clone(), range);
}
```

The requirements of your own project take the same road: they are collected into a `HashMap`
before the solver sees them. From there, the order in which the solver learns the requirements
is the order in which it meets conflicts, and a different first conflict can send the search
down another path.
"""

nbNote("""
Nothing here is careless. A hash map is the natural thing to reach for, the solver is correct
for every order, and Gleam writes the result to `manifest.toml` so that a project, once
resolved, stays put. The coin is only tossed when there is no manifest yet, or when you ask for
an update. We did not look for whether this is known or discussed upstream, and we tested
invented repositories, not Hex: the worlds are built to collide, so real projects will see
this far less often than one time in a hundred. We did not measure how much less.
""", nkGleam, "In fairness")

nbText: fmt"""
## One answer to aim at

The port needs a target, and "one of the things the reference might say" is a poor one: to
check it we would have to run the reference until it happened to agree. So the port will make
the choice upstream leaves to chance, and the judge will make the same choice:

- the requirements of a release, and of the project, are taken **in the order of their names**;
- inside the solver, maps keep the order in which things were put in.

`vendor.sh` makes that judge: it copies the pubgrub crate, changes the type of its maps to one
that keeps insertion order (a type the crate already uses elsewhere) and sorts the requirements
where they enter. It is a handful of lines, written out in the script. Asked the same
{thousands(universes)} questions twice, this build gave the same answers both times:
**{(if orderedStable: "0 differences" else: "differences remain")}**.

How far is its answer from upstream's? In {percent(seenAsIs, universes)} of the worlds it is
an answer upstream itself gave in one of its {runs} runs. In the rest it is an answer upstream
did not give in those runs: still a correct one, but found by walking the requirements in an
order upstream's own maps would not produce.
"""

nbNote("""
That last gap has a cause, and closing it is possible. After Gleam's shuffled map, the
requirements pass through a second hash map inside pubgrub, and that one is seeded the same way
every time, so it re-sorts them into an order that depends on the names and on how the table
is laid out in memory. A port could reproduce that layout and would then always give an answer
upstream can give. It would also be the strangest code in the port. This is for the step that
ports the solver to decide, and for Pietro: it is written down as open in
[decision 0012](../../decisions/#0012-where-upstream-s-answer-depends-on-the-order-of-a-hash-map-the-port-picks-an-order).
""", nkQuestion, "Closer to upstream, at a price")

nbNote(fmt"""
- The judge runs upstream's own `resolve_versions`, from the pinned checkout, with pubgrub at
  the version of Gleam's lock file.
- {thousands(universes)} worlds, {runs} runs each of upstream as it is, 2 runs of the ordered
  build. The ordered build never disagreed with itself.

Not checked: real packages from Hex; locked versions and retired releases are in the worlds but
were not studied on their own; `provided` packages (path and git dependencies) are not generated
yet. And there is no Nim side yet: this step built the judge, the next ones port what it judges.
""", nkDone, "What was verified")

nbText: """
## What this changes for the port

- "Byte for byte" gets a careful reading for the resolver: identical to the reference *with an
  order chosen*, and the choice is a decision record, proposed, for Pietro to confirm.
- The port's resolver will be deterministic: the same project, the same versions, every run.
  It will be listed in the divergences as what it is, one answer where upstream has several.
- The judge decides a question that was open: whether to translate pubgrub or to write a solver
  from the description of the algorithm. The error messages come out of the solver's record of
  what it learned, in the order it learned it. A solver of our own would find correct solutions
  and, almost surely, print *other* errors (reasoned from the code, not tried). To print upstream's, the port has to follow pubgrub step by step,
  which means translating it, and pubgrub is under the MPL-2.0 licence. That question is with
  Pietro.
- Lesson for every later oracle: **run the reference twice before trusting it once**.

## Sources

- `compiler-core/src/dependency.rs` and `hexpm/src/lib.rs` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/dependency.rs).
- [pubgrub](https://github.com/pubgrub-rs/pubgrub) 0.3.0, read from the crate as cargo downloads
  it. Its source points to the description of the algorithm in
  [Dart's pub](https://github.com/dart-lang/pub/blob/master/doc/solver.md), which was not read
  again for this step.
- Rust's documentation of [HashMap](https://doc.rust-lang.org/std/collections/struct.HashMap.html),
  for the random seed. Not read again for this step; the behaviour is what the measurements
  show.
- [Hex versions and requirements](https://github.com/pietroppeter/gleam-in-nim/pull/23), the step before this one.
"""

nbSave
