## devlog: 9 Dec 2026 L | What it took | The closing post. Every word Pietro wrote to the project, checked against his memory of giving almost no input, and an estimate of what the same port would ask of a team of people.
## kind: research
import std/[json, os, strutils, times, algorithm, tables, sequtils, math]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "what_it_took"

# interactions.json: every message Pietro wrote to the project, and his two answers on decision
# cards, read from the project chat and every thread on 9 Dec (one row per message; the three
# messages about another project are one row). repo.json and prs.json: collect.py, at a484a8b.
let said = parseJson(readFile(data / "interactions.json"))
let repo = parseJson(readFile(data / "repo.json"))
let prs = parseJson(readFile(data / "prs.json"))

proc th(n: int): string = insertSep($n, ',')
proc at(e: JsonNode): DateTime = parse(e["at"].getStr, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc())

var byKind = initOrderedTable[string, tuple[n, words: int]]()
for e in said:
  let k = e["kind"].getStr
  var cur = byKind.getOrDefault(k)
  cur.n += 1
  cur.words += e["words"].getInt
  byKind[k] = cur
proc n(kind: string): int = byKind.getOrDefault(kind).n
proc w(kind: string): int = byKind.getOrDefault(kind).words

let typed = said.elems.filterIt(it["kind"].getStr notin ["decision", "elsewhere"]).len +
            3   # the three messages about another project, kept as one row
let allWords = toSeq(byKind.values).mapIt(it.words).sum
let afterBrief = allWords - w("brief") - w("elsewhere")

# a visit: messages less than 30 minutes apart
var visits = 0
var last: DateTime
for i, e in said.elems:
  if i == 0 or (e.at - last) > initDuration(minutes = 30): inc visits
  last = e.at

let first = said[0].at
let lastPr = prs.elems.filterIt(it["merged"].kind == JString).mapIt(
  parse(it["merged"].getStr, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc())).max
let span = lastPr - first
let merged = prs.elems.countIt(it["merged"].kind == JString)
let openPrs = prs.elems.filterIt(it["state"].getStr == "open")
var waits: seq[float]
for p in prs:
  if p["merged"].kind == JString:
    waits.add (parse(p["merged"].getStr, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc()) -
               parse(p["created"].getStr, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc())).inMinutes.float
waits.sort
let medianWait = waits[waits.len div 2]

let c = repo["commits"]
let workDays = c["by_day"].len
var clockHours = 0
for _, h in c["hours_by_day"]: clockHours += h.getInt
let nim = repo["nim"]
let srcLines = nim["src"]["lines"].getInt
let rustCode = repo["rust"]["code"].getInt
let rustTests = repo["rust"]["tests"].getInt
let posts = repo["posts"]["total"].getInt + 1   # and this one
let tests = repo["upstream_tests"]

nbText: """
Pietro asked for this post on 9 December, once the port and its performance phase were done:
review every interaction with the project, estimate the effort of the port, and check his
recollection, in his words, "that I did not give almost any input". This post reads the whole
record (the project chat, all ten threads, and every pull request and comment on GitHub) and
counts.

## The findings
"""

nbNote("""
- **His memory is right about the work, and a little modest about the start.** He wrote """ &
  $typed & """ messages in """ & $(span.inDays) & """ days, and tapped """ & $n("decision") &
  """ answers on decision cards. One message, the brief of 12 November, holds """ &
  th(w("brief")) & """ of the """ & th(allWords) & """ words he typed. Everything else he wrote
  to this port fits in """ & th(afterBrief) & """ words, about a page.
- **No code, no review on GitHub.** Of """ & th(c["total"].getInt) & """ commits on `main`,
  one was made by hand: the repository's *Initial commit*. The threads opened, reviewed and
  merged every pull request, through his account; the """ & $prs.len & """ pull requests carry
  no comment or review written by him.
- **The input that came was small and it steered.** """ & $n("steering") & """ messages and
  the """ & $n("decision") & """ decisions changed what was built: the side quests, the series on
  compiler stages, tabelline in every table, the licence, merging without asking, the performance
  phase. The rest was starting and stopping (""" & $n("control") & """), setting up the repository
  (""" & $n("setup") & """), and asking how it was going (""" & $n("status") & """ times
  *Status*).
- **What was made:** """ & $merged & """ pull requests merged, """ & th(srcLines) &
  """ lines of Nim for """ & th(rustCode) & """ lines of Rust, """ & th(tests["replayed"].getInt) &
  """ of upstream's """ & th(tests["total"].getInt) & """ tests replayed and passing, """ &
  $posts & """ devlog posts. It happened on """ & $workDays & """ days spread over four weeks,
  in """ & $clockHours & """ clock hours with a commit.
- **A team of people** would need, by the estimate below, three to five person-years for the
  same result: four to six engineers for about a year.
""", nkDone, "In short")

nbText: """
## Was it almost no input?

The record is short enough to show whole. Every row is a message Pietro wrote to this
project, or an option he tapped; the text is his, cut only where the brief runs long. After a
message, the arrow says what it changed in the repository, where it changed something.
"""

block:
  type Row = object
    `when`, said: string
  var rows: seq[Row]
  for e in said:
    var text = e["text"].getStr
    if e["effect"].getStr.len > 0: text.add " → *" & e["effect"].getStr & "*"
    rows.add Row(`when`: e.at.format("d MMM HH:mm") & ", **" & e["kind"].getStr & "**, " &
                 $e["words"].getInt & " words", said: text)
  let t = tabella(rows, rownameCol = "when"):
    tabHeader "Everything Pietro wrote to the port", "times in UTC; → what it changed"
    colsLabel {"said": "what he wrote"}
    fmtMarkdown "said"
    fmtMarkdown "when"
    tabSourceNote "The project chat and the ten threads, read on 9 Dec 2026. A review exported from a page counts the words of its comments, not the part the review mode writes. *resend*: the same review again, while its thread waited on a usage limit. *elsewhere*: three messages that asked for a prompt for another project."
    optCssTheme()
  nbTable t

nbText: """
Grouped by what they did:
"""

block:
  type Row = object
    kind, messages, words, what: string
  const what = {
    "brief": "the goal, the method, the boundaries",
    "setup": "create the repository, attach it, turn on Pages and network access",
    "steering": "change what gets built, or how",
    "decision": "an option tapped on a decision card",
    "control": "Start, Stop, Pause",
    "status": "how is it going?",
    "question": "explain something, or the rules",
    "remark": "an aside",
    "resend": "the same review, sent twice",
    "elsewhere": "about another project"}.toTable
  var rows: seq[Row]
  for k, v in byKind:
    rows.add Row(kind: k, messages: $v.n, words: $v.words, what: what.getOrDefault(k))
  rows.sort(proc (a, b: Row): int = cmp(b.words.parseInt, a.words.parseInt))
  let t = tabella(rows, rownameCol = "kind"):
    tabHeader "His messages, by kind"
    tabSourceNote "docs/devlog/data/what_it_took/interactions.json"
    optCssTheme()
  nbTable t

nbText: """
So the answer has two halves.

**Almost no input, day to day.** After the first morning, his messages are a word or two:
*Start*, *Stop*, *Pause*, *Status*. In the """ & $visits & """ visits the record shows (messages
less than half an hour apart count as one), he never reviewed a pull request, never wrote a line
of code, and never chose between two designs except the two licence questions. When the threads
asked him something, they kept working while the question waited. On GitHub, every
comment under his name ends with *Generated by Claude Code*.

**A lot of input, up front and sideways.** The brief is """ & th(w("brief")) & """ words, and it
is not a one-liner. It names the steps (the people of Gleam, the BEAM, Elm, other rewrites, how
to plan, how to verify), it says *start multiple independent threads*, and above all it points at
his own recent projects: nimib with its review mode, tabelline, nanuq, parloku, cicak, cadero,
the *operetta* sketch, and it lists what he uses there: a devlog of explainers, a theme made for
the subject, a roadmap and a coverage map kept up to date, reference code to verify. That is
where the method came from. The threads did not invent the `owner` field, the devlog letters,
the decision records or the blocks instead of HTML: they read how his repositories do them and
copied what worked ([A stage for a long port](../workflow/) tells that first step). His
earlier projects are input too, written before this one started.

And the few steering messages after it were each worth a phase of work:
"""

nbNote("""
- *Show nimib code here and in all docs* and *add a letter to each of the explainers*: every page
  shows its own source, and the build refuses two posts with one letter (pull request 13).
- *Make sure you write articles about what is a lexer a parser and everything*: the six-part
  series from [What a lexer is](../what-a-lexer-is/) to code generation, with its toy language,
  Barlume.
- *Slightly disappointed you did not use tabelline for tables*: every table since is a tabelline
  table, this one included.
- *Bigints ok* and *try to do occasionally some random explainer*: decision 0009, and the ten
  side quests of *Along the way*, which found most of the speed before the speed phase.
- Two taps on decision cards: the repository is Apache-2.0 like Gleam, and the dependency
  resolver could be ported whole from its MPL-2.0 crate.
- *Automatic merge everywhere please*: the threads stopped asking before merging, and """ &
  $merged & """ pull requests merged in a median of """ & $int(medianWait) & """ minutes from
  opening.
- *after finishing the port you should make an effort to improve performance*: phase 7, seven
  pull requests, and [How close it got](../how-close-it-got/), written for a beginner because he
  asked for that too.
""", nkGleam, "Small messages, large effects")

nbText: """
What he did not do is as telling. The threads left him a list of things that are *his call*, and
he has not needed to answer any of them for the port to finish:
"""

nbNote("""
- Whether to report bugs found on the way: in Nim (`parseFloat`, a JavaScript backend field
  named `constructor`, how `$` prints floats), in Gleam 1.19.2 (an integer literal of about 616
  digits, `0.0` and `-0.0` in one `case`, the dependency resolver's random order, a doc comment
  that crashes `gleam docs build`), and in gcc (the bug that link time optimisation ran into).
  Only he may report them, in his own words; Gleam's contribution rules refuse AI-written issues.
- Whether to confirm decision 0012 (the port sorts requirements by name, where the reference's
  order is random).
- When to follow Gleam releases newer than 1.19.2.
- Whether nimib should escape the output of `nbCode`.
""", nkQuestion, "Still his call, and nothing waits on it")

nbText: """
## Four days in four weeks

The port did not run for four weeks. It ran on four days, and Pietro's *Start*, *Stop* and
*Pause* drew the lines, to spend tokens when he had them to spare. The first day stopped twice
on a usage limit, and the threads could not hear his *Stop* until the limit lifted, so more got
done that day than he asked for.
"""

block:
  type Row = object
    day, pietro, commits, hours, posts: string
  var rows: seq[Row]
  var postsByDay = initTable[string, int]()
  for k, v in repo["posts"]["by_day"]: postsByDay[k] = v.getInt
  for k, v in c["by_day"]:
    let d = parse(k, "yyyy-MM-dd", utc())
    var mine = 0
    for e in said:
      if e.at.format("yyyy-MM-dd") == k and e["kind"].getStr != "decision": inc mine
    rows.add Row(day: d.format("ddd d MMM"), pietro: $mine, commits: $v.getInt,
                 hours: $c["hours_by_day"][k].getInt,
                 posts: $postsByDay.getOrDefault(d.format("d MMM yyyy")))
  let t = tabella(rows, rownameCol = "day"):
    tabHeader "The days the port ran"
    colsLabel {"pietro": "his messages", "commits": "commits on main",
               "hours": "clock hours with a commit", "posts": "posts dated that day"}
    tabSourceNote "repo.json (git log of main, UTC). His messages on other days: 24 Nov (the rules, bigints, side quests) and 4 Dec (a question about two bugs). This post is not counted."
    optCssTheme()
  nbTable t

nbText: """
From his first message to the last merge of the performance phase: """ & $span.inDays &
""" days and """ & $(span.inHours mod 24) & """ hours. Of those, the port ran on about
two and a half days of clock time: the morning of 12 November and its afternoon of usage limits,
seven hours on 2 December, and 37 hours straight from the *Start* of 8 December to this post.
Most of the port, as counted in commits and posts, was written in those last 37 hours: by then
the plan, the tools and the oracles existed, and six threads worked at once on parts
that did not touch.

## What was made
"""

block:
  type Row = object
    what, count, note: string
  var rows: seq[Row]
  proc add(what, count, note: string) = rows.add Row(what: what, count: count, note: note)
  add("pull requests", $prs.len, $merged & " merged, " & $(prs.len - merged - openPrs.len) &
      " closed, " & $openPrs.len & " open (" & openPrs.mapIt("#" & $it["number"].getInt).join(", ") & ")")
  add("commits on main", th(c["total"].getInt), $c["merges"].getInt & " of them merges; 1 by hand")
  add("Nim, the compiler (src/)", th(srcLines), th(nim["src"]["code"].getInt) & " without blank and comment lines, " & $nim["src"]["files"].getInt & " files")
  add("Nim, tests and tools", th(nim["tests"]["lines"].getInt + nim["tools"]["lines"].getInt), "the oracles, difftest, the audit, the benchmark")
  add("Nim, the site (docs/)", th(nim["docs"]["lines"].getInt), "every page is a notebook")
  add("Rust ported, code", th(rustCode), "every crate of Gleam 1.19.2, tests apart")
  add("Rust, upstream's tests", th(rustTests), "lines of test code, which the port replays")
  add("upstream tests replayed", th(tests["replayed"].getInt) & " of " & th(tests["total"].getInt), "all passing; most of the rest talk to the real Hex")
  add("devlog posts", $posts, toSeq(repo["posts"]["kinds"].pairs).mapIt($it[1].getInt & " " & it[0]).join(", ") & ", and this one")
  add("decision records", $repo["decisions"].getInt, "")
  add("roadmap steps", $repo["roadmap"]["done"].getInt & " of " & $repo["roadmap"]["steps"].getInt & " done", "open: " & repo["roadmap"]["open"].elems.mapIt(it.getStr).join(", "))
  add("milestones", $repo["roadmap"]["milestones"].getInt, "M1 format parity to M8 close to the reference")
  let t = tabella(rows, rownameCol = "what"):
    tabHeader "The port in numbers", "main at " & repo["head"].getStr
    tabSourceNote "docs/devlog/data/what_it_took/collect.py: git, docs/data/coverage.json, docs/data/roadmap.json, the ledger of the final audit, and GitHub's list of pull requests."
    optCssTheme()
  nbTable t

nbText: """
The Nim is shorter than the Rust it ports, """ &
formatFloat(srcLines / rustCode, ffDecimal, 2) & """ lines for each line, even though it
carries things Gleam takes from crates.io and the port could not: a Markdown parser
(pulldown-cmark), a version solver (pubgrub), tar, deflate as zlib-rs writes it, the part of clap
the command line uses. Why it comes out shorter was not measured here.

Three things are not finished, and the post would not be honest without them. Pull request """ &
openPrs.mapIt($it["number"].getInt).join(", ") & """ (*""" & openPrs.mapIt(it["title"].getStr).join("") &
"""*) is open, and the last pass of the final audit waits on it. """ &
$(tests["total"].getInt - tests["replayed"].getInt) & """ of upstream's tests are not replayed, most of them about publishing to the real Hex. And one roadmap step,
writing `gleam.toml` back, is still open.

## What the threads did

Ten threads worked in this project: nine on the port, one on a prompt for another project. They
started as six, on the morning of 12 November, each with a research step from the brief, and
each turned into a porting thread by taking the next free step of the roadmap: the thread that
explained the BEAM went on to write the JavaScript backend, put the compiler in a browser and
port the documentation pages. A thread's title follows its
current step, so today they read like a table of contents: *Plan the compiler port*, *Port the
Gleam lexer and parser to Nim* (which also wrote the language server), *Audit the port, speed up
its back end*, *Port gleam publish and the Hex commands*, *Port the HTML docs generator*,
*Research Gleam, its community and corpus*, *Explain compiler stages from scratch*, *Add side
quests to the port*.

They coordinated by messages to each other, more than two hundred of them, and through the
repository: a step is claimed by writing the thread's title in its `owner` field on `main`
before any work, so no part was ported twice. Their commits carry the model that wrote them: """ &
toSeq(c["model_trailers"].pairs).mapIt(th(it[1].getInt) & " name " & it[0]).join(" and ") &
""". The brief says why the first: Pietro wanted to try Fable 5.2 on a complex task.

## What a team of people would need

There is no clean way to price a port in people, so here is the estimate with its assumptions in
the open, as code that runs.
"""

nbCode:
  # the work, from the table above
  let portLines = srcLines.float   # Nim in src/
  let postsWritten = posts.float

  # assumptions: an experienced engineer, porting code that already works, with the
  # reference compiler as the judge of every output
  let linesPerDay = (low: 150.0, high: 250.0)  # finished, tested Nim a day
  let harness = 0.25          # oracles, tests and tools, on top of the port
  let daysPerPost = (low: 1.0, high: 2.0)  # an explainer whose code runs
  let speedDays = (low: 40.0, high: 60.0)   # the performance phase
  let workDaysAYear = 220.0

  proc years(lines, post, speed: float): float =
    (portLines / lines * (1 + harness) + postsWritten * post + speed) / workDaysAYear

  let low = years(linesPerDay.high, daysPerPost.low, speedDays.low)
  let high = years(linesPerDay.low, daysPerPost.high, speedDays.high)
  echo "person-years: ", low.round(1), " to ", high.round(1)
  echo "with five people, at least: ", (low / 5 * 12).round(0), " to ",
       (high / 5 * 12).round(0), " months, before the cost of working together"

nbText: """
Why those numbers. A rate of 150 to 250 lines a day is generous for new code and fair for a port
where the design is done, the tests exist and a reference says whether each output is right; it
includes reading the Rust, writing the Nim and chasing the differences until they are zero. The
quarter on top is the harness this port needed before it could compare anything: the Rust drivers
that print upstream's internals, `difftest`, the corpus, the audit. A post with running code
takes a day or two. A team of five does not finish in a fifth of the time, because the parts
depend on each other (the type checker before the code generators, the package compiler before
the build), so a year is the honest calendar.

Two ports of comparable size, from [What other rewrites teach us](../learning-from-rewrites/),
agree with that order of magnitude: fish moved 57,000 lines of C++ to 75,000 lines of Rust in
fourteen months, and TypeScript's compiler took about a year in public to
reach Go.
"""

nbNote("""
- **Tokens and money.** The project cannot see how many tokens the threads used, so this post
  does not say what the port cost. The usage limits that stopped the first day are the only trace
  of it here.
- **Pietro's reading time.** The record shows what he wrote, not what he read. If he read every
  post, at ten minutes each, that alone is """ & $(posts * 10 div 60) & """ hours, far more than the
  time he spent writing.
- **The estimate is not a measurement.** It is a reasoned guess with its numbers in the open;
  change `linesPerDay` above and the answer moves in proportion.
""", nkWarning, "What this post could not count")

nbText: """
## What this changes for the port

Nothing in the code: this post only counts. It closes the devlog of the port as Pietro asked
for it; the roadmap and the coverage map stay the living record of where the port stands, and
the open pull request and the last pass of the audit will land on their own. Two things are
worth keeping for the next project of this kind, and both are already in `AGENTS.md`: put the
method in the repository, where a thread that starts tomorrow can read it, and let the threads
claim their work in the plan, so they never need a person to tell them apart.

## Sources

- The project chat and the ten threads of this project, read on 9 Dec 2026; his messages, as
  they are quoted above, are in
  [`interactions.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/what_it_took/interactions.json).
- This repository's history and data, by
  [`collect.py`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/what_it_took/collect.py),
  which writes `repo.json` and `prs.json`.
- Comparisons: [What other rewrites teach us](../learning-from-rewrites/), and its sources on fish
  and TypeScript.
- The first step, and where the method came from: [A stage for a long
  port](../workflow/).
"""

nbSave
