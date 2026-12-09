# Working on gleam in nim

Notes for coding agents (and people) changing this repository: a port of the Gleam compiler to
Nim, made one explained step at a time. This file holds the working rules. It is rendered on
the site as *For coding agents*, so a change here is reviewed like any page.

## The goal, and the reference

- Port a snapshot of the [Gleam compiler](https://github.com/gleam-lang/gleam) to Nim. The
  snapshot is pinned: tag `v1.19.2`, commit `ed41eace2dd89054eb2d744c33925261d1eff32e`
  (`docs/data/coverage.json` holds the pin the pages show; `reference/` holds how to fetch it).
- The Rust compiler is the specification. When the Nim and the Rust disagree, the Nim is wrong,
  unless a decision record says the difference is wanted.
- Gleam is Apache-2.0, and so is this repository (`LICENSE`, `NOTICE`). A file ported from it
  starts with a header naming the Rust file it comes from (`## port-of:`). Never copy from a source whose
  licence does not allow it.
- Everything outside this repository is read only: no issues, comments or pull requests on other
  projects, Gleam's included.

## Steps

- The work goes in steps. A step is a well defined task (research, a plan, a piece of the port,
  tooling), small enough to verify, and it ships with an explainer: a devlog post.
- One branch and one pull request per step, with the code and the post together. A thread may
  review and merge its own pull request when CI is green; rebase on `main` first. Tags and
  releases wait for Pietro.
- The pull request that starts, ships or replans a step updates `docs/data/roadmap.json`; the
  one that ports a module updates its row in `docs/data/coverage.json`. Both are living pages
  (Roadmap, Coverage map), so the site always says where the port stands.
- Claim a step before starting it: set its `owner` (the thread's title) and `status: started`
  in `docs/data/roadmap.json` on `main`, in a small pull request of its own when the work is
  long. A step with an owner is not started by anyone else; a doubt goes to the plan thread.
- **Side quests.** After a milestone, or about every five port steps, one thread takes a side
  quest: a post of kind `side` that either researches something recent work made us curious
  about, or uses what is ported so far for something playful. It is its own step in *Along the
  way* (`along` in `docs/data/roadmap.json`), added and claimed there first, and it never holds
  up a port step.
- A side quest ends with `## What this taught the port`, before the sources. Each lesson there
  is carried out in the same pull request or filed: a rule in this file or in the porting
  guide, a decision record, a roadmap step that says which post found it, or a tool. "Nothing
  to change" is a fine answer, said plainly. It also proposes the next two or three side quests.
- The work must survive a session reset. What a later session needs is in the repository (this
  file, the roadmap, the coverage map, the devlog, decision records), not in a chat.

## Porting

- Read the porting guide (`docs/porting.nim`, the page *Porting guide*) before porting a file,
  and the decision records (`docs/decisions/`, the page *Decisions*) before choosing anything a
  later session could choose differently. A new choice of that kind is a new record
  (`docs/decisions/NNNN-slug.md`: front matter with title, status, date; then Context, Decision,
  Consequences); a record is not rewritten, a new one supersedes it.
- A ported Nim file (in `src/` or `tests/`) starts with `## port-of: <path of the Rust file in
  the Gleam repository>` and `## port-status: draft` (then `verified`, then `conformant`).
  `nim r tools/portmap.nim` builds the port map from these headers (`docs/data/portmap.json`);
  run it in the pull request that ports or advances a file.
- A Rust enum with data is written in one shape (`src/gleam_in_nim/rust_enum.nim`, decision
  0010): `kind`, then one field `v<Variant>` per variant; a struct variant's fields are an
  object that inherits `StructVariant`. `Box<T>` is `ref T`, `()` is `Unit`. A file that ports
  only a part of a Rust file starts with `## port-part-of:` instead of `port-of`.
- Upstream tests are replayed, not retyped: `tools/snapshots.nim` reads the `.snap` files,
  `tools/harvest.nim` the `assert_*!` calls of the Rust tests. A stage is done when
  `tools/difftest.nim` finds its output identical to the reference `gleam`, byte for byte. A
  wanted difference is an entry in `docs/divergences.md`.
- The tools find the Gleam checkout in `reference/gleam` or `$GLEAM_REF`, and the reference
  binary in `$GLEAM_BIN` or on the `PATH`. They print a few lines, one `ERROR ...` line per
  problem, and a summary last; anything slow takes `--fast:N` (a sample of N percent).

## Setup

- In a fresh checkout or sandbox, run `sh tools/setup.sh` first. It installs what is missing
  (Nim from GitHub nightlies, PCRE) and clones the docs' dependencies at the commits of
  `deps.lock` into `deps/` (not committed); `nim.cfg` puts them on the path. Safe to rerun.
- `nim r tests/all.nim` runs the tests. `nim r docs/all.nim` builds every page (add
  `-d:release` when the pages run heavy code). The HTML is not committed: CI builds it and
  deploys `docs/` to GitHub Pages from `main`.
- `sh tools/smoke.sh` compiles a tiny package (`tests/smoke/hello`) and runs the output on the
  BEAM and on Node; CI runs it with OTP 28 (workflow *Smoke*). `GLEAM_BIN` picks the compiler,
  `SMOKE_SKIP_MISSING=1` skips the routes whose runtime is not installed.
- The Erlang source that Gleam 1.19.2 writes uses string sigils (`~"..."`), which an older OTP
  (25, in some sandboxes) cannot parse. To run the port's Erlang there, run its abstract format:
  `escript tools/run_abstr.escript FILE.abstr` compiles it without the parser and calls `main/0`.
  `bash tools/tworuntimes.sh` runs the programs of the side quest *One typed tree, two runtimes*
  through both generators, on the BEAM and on Node.
- `bash tools/abstrcheck.sh` compiles the packages of `.corpus-cache` with the reference
  compiler and rebuilds their `.abstr` files with the Nim builder of the abstract format, byte
  for byte; the same workflow runs it for the standard library.
- `nim r -d:release tools/wildtypes.nim` types every package of the corpus with the port's type
  checker (dependencies first, from each package's goldens) and compares every public type with
  the reference's `interface.json`; it needs `tools/corpus.nim fetch` and `tools/golden.nim run`
  first. Run it after a change to the type checker.
- `nim r -d:release tools/speed.nim NAME=BINARY ...` times compilers (the reference and builds
  of the port's `tools/gleamc.nim`) on gleam_stdlib, or with `--cases:FILE` on the corpus. Run it
  before and after a change meant to make the port faster, and profile with valgrind's
  callgrind on a build with `--debugger:native`. A clean `gleam build --target erlang` is mostly
  the Erlang compiler's time (side quest *How much of a build is Erlang's?*), so measure a
  speed-up where the BEAM is not involved: `compile-package`, check, the language server, the
  JavaScript target, cached builds.
- `sh tools/bench.sh OUT.json [NAME='NIM OPTIONS' | NAME=@BINARY ...]` runs the benchmark of the performance
  phase (the post *The benchmark and the plan*): gleam_stdlib, the corpus and three language
  server sessions, the reference against builds of the port with the given options (or a
  compiler built elsewhere, `@BINARY`, such as an older commit's). A
  performance step runs it before and after and adds its result to `docs/data/perf.json`. Time
  is noisy here: when the reference's own times move between two runs, time the two builds in
  one `tools/speed.nim` run, where they take turns. To profile one part of a build, give
  callgrind `--toggle-collect='codegen::render*'` (the post *Faster caches and Erlang*).
  The benchmark builds the port with link time optimisation (`-d:lto`, decision 0023), the build
  a release would ship; `nim.cfg` turns off gcc's identical code folding, which miscompiles the
  port under `-d:lto` (the post *Link time optimisation, and a gcc bug*).
- `python3 docs/devlog/data/how_much_is_erlang/measure.py [--reps N] [--corpus]` times whole
  clean Erlang builds with the reference and `build/gleamc`, and how much of each is spent
  waiting for the BEAM compiler (a stand-in `escript` on the `PATH` logs the requests).
- `python3 docs/devlog/data/hover_over_the_corpus/drive.py REFERENCE PORT OUT.json [LIMIT]
  [PROJECT ...]` starts both language servers (`gleam lsp`, `gleamc lsp`) on the corpus projects
  whose dependencies are downloaded, asks hover and definition at every name, and compares the
  answers and the time. Run it after a change to the language server or to the locations of the
  typed tree.
- `python3 docs/devlog/data/every_request_everywhere/drive.py REFERENCE PORT OUT.json [LIMIT]
  [PROJECT ...]` does the same with every request the server answers at a name (references,
  rename, completion, signature help, highlights, code actions, type definition) and for each
  module (folding, symbols, formatting), at LIMIT names per project (100 by default), and
  compares the answers request by request. After a change to `located.nim`, run the drivers on
  a build with `-d:checkBorrows` too, which fails on a borrow of a copy (the post *A language
  server that borrows*).
- `nim r -d:release tools/frontbench.nim [--digest] [--fast:N]` times the port's lexer and
  parser alone on every source of the corpus; `--digest` hashes every token and tree, and must
  print the same number before and after a change to the front end (the post *A faster lexer
  and parser*).
- `tools/audit.nim` keeps the ledger of upstream's tests (the post *The audit, part one*): run
  `nim r -d:release tests/all.nim` (and the Smoke-only tests) with `GLEAM_AUDIT_LOG=build/audit.log`
  set, then `nim r tools/audit.nim build/audit.log [OUT.json] [--evidence:DIR]`; it lists, file by
  file, the `#[test]` functions nothing in the port replays. A step that ports a file checks that
  its tests are in. `docs/devlog/data/final_audit/regenerate.sh` runs the whole audit.
- `bash docs/devlog/data/final_audit/closing.sh [CHECK ...]` runs every comparison of the port
  with the reference, one after the other (a few hours; name checks to run only those), and
  writes a summary to `build/closing/summary.txt` (the post *The audit, closing*). Run it before
  a release and after a change that touches many stages. The corpus dumps of some checks take
  gigabytes: it deletes them as it goes, and a full disk shows up as checks that fail in seconds.
- `sh tools/m6check.sh [GLEAMC]` is the proof of milestone M6: with the port alone, `gleam new`,
  `add` (a Hex package), `build`, `test` and `run`, on JavaScript and, where `erl` is installed, on
  Erlang. It needs a `build/gleamc` built with `-d:ssl`.
- `nim r tools/clicheck.nim` compares the command line of `build/gleamc` with the reference's
  (every help, wrong command lines, then format, check, export and clean on a small project);
  `nim r -d:release tests/test_commands.nim` runs upstream's test-commands (needs OTP 27 or
  later). `docs/devlog/data/shipping_a_program/rebar_and_mix.sh` builds a project with a rebar3
  and a mix dependency with both compilers and compares; it needs rebar3 and Elixir with Hex.
- The compiler also builds with Nim's JavaScript backend, for the browser (`src/gleam_in_nim/wasm.nim`,
  the post *The compiler in the browser*): `nim js -d:nodejs -r tests/test_wasm.nim` runs upstream's
  tests there (CI does), and `nim r -d:release tools/browsercheck.nim` compiles the corpus on both
  backends and compares, byte for byte. Run it after a change that could behave differently on
  JavaScript (the porting guide lists the traps).
- The compiler (`src/`) needs Nim's standard library and one package, `bigints`, for integer
  literals of any size. nimib and tabelline are for the pages.
- To change a dependency, change its commit in `deps.lock` (and `nim.cfg` for a new one), rerun
  the setup, build the pages.

## Layout

```
src/gleam_in_nim/      the compiler, module names after the Rust ones
tests/                 tests; tests/all.nim runs them all
reference/             the pin of the Gleam snapshot and how to fetch it
tools/                 setup.sh and the tools of the port
docs/                  the site: every page is a nimib notebook
  all.nim              builds every page in one program; a new page adds its import here
  theme.nim            the look: fonts, colours, every CSS rule
  blocks.nim           the blocks of the pages, and usePage / usePost
  site.nim             the data the living pages share
  review.nim           the review mode (tabelline's, copied unchanged), assets/review.js
  data/                roadmap.json, coverage.json and other data of the living pages
  decisions/NNNN-*.md  the decision records; decisions.nim is their page
  porting.nim          the porting guide: how Rust is written in Nim here
  devlog/<slug>.nim    a post; devlog/data/<slug>/ its data, images and reference code
```

## A devlog post

- One notebook, `docs/devlog/<slug>.nim` (snake_case; `the_beam.nim` is served at
  `devlog/the-beam/`), and one line for it in `docs/all.nim`.
- Its first line is `## devlog: 12 Nov 2026 A | Title | One-sentence lede.` The letter orders
  the posts of one day (A, B, C, in the order they were written, which is the order to read
  them in): take the next free one, also counting the posts of open pull requests. After Z
  come ZA, ZB and so on, which sort after Z as they are. The devlog index and the home page
  find the post from this line and show the letter; two posts of one day with the same letter
  fail the build.
- Its second line is `## kind: research` (or `plan`, `port`, `tooling`, `side` for a side quest).
- After `nbInit`, call `nb.usePost()`: it sets the output file, the look, the title, the
  contents and the review mode. Then Markdown and blocks, then `nbSave`.

```nim
## devlog: 12 Nov 2026 C | The BEAM, explained | What the BEAM is and how Gleam lives on it.
## kind: research
import nimib
import ../blocks

nbInit
nb.usePost()

nbText: """
## First section
Markdown here.
"""

nbSave
```

- A post tells one step as it happened. It is dated and not rewritten afterwards; typos, links
  and small corrections are fine. What must stay true goes in a living page or in this file.
- Lead with the findings. Readable on a phone in ten to fifteen minutes; long listings and raw
  data go in `nbFold`. End with `## What this changes for the port` (in a side quest, `## What
  this taught the port`) and `## Sources`.
- Nim code that can run, runs (`nbCode`), so the page proves itself. Numbers in the text come
  from code or a data file, not typed by hand. Code in other languages is a fence with its
  language (`gleam`, `rust`, `erlang`, `elixir`, `js`, `python`, `sh`, `toml`, `json`), highlighted
  at build time.
- The series on the stages of a compiler (*What a lexer is*, and the parts after it) explains
  each stage from scratch with a toy language, Barlume, whose compiler grows by one file per
  post in `docs/devlog/data/barlume/`. `series.json` there lists the parts: a new part sets its
  `post`, and every post of the series prints the list with `seriesTable`. Barlume is ours,
  not a port, and stays out of `src/`.
- Say what was checked and what was not. A claim about Gleam, the BEAM or a person links its
  source. If a source could not be read, say so.

## Pages

- **Blocks, not HTML.** A page is Markdown in `nbText`, nimib's blocks, tabelline's `nbTable`
  and the blocks of `docs/blocks.nim`: `nbTitle`, `nbToc`, `nbNote(text, kind, title)`,
  `nbCards`/`nbCard`, `nbFold`, `nbPipeline`, `status`. No HTML tags in `nbText`, no CSS and no
  colours in a page. What is needed a second time becomes a block in `docs/blocks.nim`, and its
  CSS goes in `docs/theme.nim`, from the tokens. `nbRawHtml` is a last resort, with a comment
  saying why.
- Notes have kinds: `nkGleam` for how the original does it (pink), `nkNim` for how the port
  does it and why it differs (yellow), `nkDone` for what was verified, `nkWarning`,
  `nkQuestion` for what is open (for Pietro or a later step), `nkInfo`, `nkPlain`.
- Tables: a Markdown table for a few rows of text; tabelline (`tabella(rows): ...` with
  `optCssTheme()`, then `nbTable t`) for data.
- The look is Lucciola (`docs/theme.nim`), in two modes, giorno and notte. Colours are tokens:
  six values per mode (paper, ink, primary, secondary, warning, success), the rest mixed from
  them. Pink (primary) is Gleam, yellow (secondary) is Nim. Check a new block in both modes and
  at 390px wide.
- Every page shows its own notebook, folded in the footer (*Show the nimib source of this
  page*): nothing to do in a page, `usePage` does it.
- No remote assets: fonts, scripts and styles are in `docs/assets/`. `-d:singleFile` inlines
  them, for a page that must work alone.
- A living page (home, roadmap, coverage map, this one) is kept up to date and reads its data
  from `docs/data/`. A new living page gets a card on the home page (`docs/index.nim`).
- Every link leads somewhere. Pages are served as `<name>/index.html`, so a post links the
  roadmap as `../../roadmap/` and another post as `../<slug>/`. After building the pages,
  `nim r tools/links.nim` checks every link inside the site (files and `#anchors`) and to files
  of this repository; `nim r -d:ssl tools/links.nim --external` asks other sites too (404 and
  410 fail). CI runs the first on every run and the second once a week.
- `nim r tools/drift.nim --fail --allow:docs/theme.nim --allow:docs/blocks.nim
  --allow:docs/review.nim docs/` (in CI) fails when a page holds HTML, a style, a script or a
  hex colour.

## Review mode

- Every page has it (`usePage`, `usePost`): *Version N · updated D* under the lede, and
  **✎ Review** beside it. The version is the number of commits that changed the page's source,
  so CI checks out the whole history.
- Pietro selects text, comments, and exports the comments as Markdown with a YAML block
  (`format: nimib-review/5`). When such an export is pasted in a chat, follow the skill
  `.claude/skills/nimib-review/`.
- `docs/review.nim` and `docs/assets/review.js` are tabelline's, copied unchanged
  (`docs/assets/REVIEW_VERSION` has the commit). Do not edit them here: change the review mode
  in tabelline, then `sh tools/sync_review.sh`.

## Tone and privacy

- This is built in public. Professional, playful, kind to every project and person named;
  credit sources and people for their work.
- The site says in its footer that the project is independent and not affiliated with Gleam.
  Do not use Gleam's logo or mascot.
- Nothing personal about Pietro goes in the repository or on the site, beyond his being the
  author and reviewer.

## Handing work to Pietro

- He reviews on his phone. A reply that delivers a page links it rendered (the GitHub Pages
  URL after merge; before, a published preview), and links the pull request.
- A visual change comes with a phone-width screenshot.
