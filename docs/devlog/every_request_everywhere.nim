## devlog: 9 Dec 2026 C | Every request, everywhere | The corpus editor session of Hover over the corpus, now with every request the language server answers: references, rename, completion, signature help, highlights, code actions, symbols, folding and formatting. On a sample of every corpus project, the port's answers match the reference's on every request.
## kind: side
import std/[algorithm, json, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "every_request_everywhere"

# runs.json: drive.py's results (per project, per method, the requests and how many answers
# are identical and answered), one entry per run: 100 and 400 names per project.
let runs = parseJson(readFile(data / "runs.json"))

proc fmt(n: int): string = insertSep($n, ',')

type Totals = object
  requests, identical, answered, projects, names: int
  byMethod: OrderedTable[string, (int, int, int)]

proc totals(run: JsonNode): Totals =
  result.names = run["names"].getInt
  for p in run["projects"]:
    inc result.projects
    for m, v in p["methods"]:
      var t = result.byMethod.getOrDefault(m)
      t[0] += v["requests"].getInt
      t[1] += v["identical"].getInt
      t[2] += v["answered"].getInt
      result.byMethod[m] = t
      result.requests += v["requests"].getInt
      result.identical += v["identical"].getInt
      result.answered += v["answered"].getInt
  result.byMethod.sort(proc (a, b: (string, (int, int, int))): int = cmp(a[0], b[0]))

let small = totals(runs[0])
let large = totals(runs[^1])

nbText: """
## The short version

- [Hover over the corpus](../hover-over-the-corpus/) drove both language servers through
  the same editor session on every corpus project, and compared the hover and the
  definition of every name. This side quest asks **every** request the server answers at a
  position or for a whole module, on the same projects.
- The largest run asked up to """ & fmt(large.names) & """ names in each of """ & $large.projects &
""" projects, """ & fmt(large.requests) & """ requests in all. **""" & fmt(large.identical) &
"""** answers are identical to the reference's, byte for byte once the parts upstream keeps
  in no fixed order are sorted. """ & fmt(large.answered) & """ of the requests got an
  answer other than nothing.
- No differences were found, so there is nothing to fix and no divergence to record.

## The session

`docs/devlog/data/every_request_everywhere/drive.py` reuses the hover driver: one session per
project, opened on its first module. At each name of a sample of the project's `src` (the
same seed every run) it asks:

| Request | Where |
|---|---|
| hover, definition, type definition | at the name |
| references, document highlight | at the name |
| prepare rename, rename | at the name; the new name is `renamed` or `Renamed` |
| code actions | a range of no width at the name, no diagnostics |
| completion | at the name, and again where it ends, as while typing |
| signature help | at the name, and just after the next `)` of the line |

and, for each module, folding ranges, document symbols and formatting.
"""

nbNote("""
Signature help answers only when the cursor is inside a call but not on one of its
arguments: after a comma, or just after the `)`. At the start of a name it is nearly always
nothing. Asked there alone, the first try of the driver got nothing from both servers. That
was not a test of anything, so the driver now also asks after the next `)`.
""", nkInfo, "Where signature help answers")

nbText: """
Upstream keeps the items of a completion, of references and of highlights, and the edits of
each file of a rename, in a `HashMap`. Their order changes from run to run, so both sides
are sorted before comparing, as `tests/lsp_sessions.nim` does. Every other answer is
compared as it comes.

## Request by request
"""

block:
  type Row = object
    request, asked, identical, answered: string
  var rows: seq[Row]
  for m, (requests, identical, answered) in large.byMethod:
    let name = m.replace("textDocument/", "").replace("@end", " (at the end)").replace("@paren", " (after `)`)")
    rows.add Row(request: name, asked: fmt(requests), identical: fmt(identical),
                 answered: fmt(answered))
  let t = tabella(rows, rownameCol = "request"):
    tabHeader "Every request, " & fmt(large.names) & " names per project", $large.projects & " corpus projects"
    tabSourceNote "Answered: the reference's answer is not null. Identical: the port's answer is the same, after sorting what upstream keeps unordered."
    optCssTheme()
  nbTable t

nbCode:
  # Each run, from runs.json: names asked per project, requests, identical answers.
  for run in runs:
    let t = totals(run)
    echo ($t.names).align(4), " names: ", fmt(t.requests).align(8), " requests, ",
      fmt(t.identical).align(8), " identical"

nbNote("""
Both runs cover every corpus project whose dependencies are downloaded, but each samples its
names: """ & $small.names & " and then " & $large.names & """ per project, the same seed
each time. A project with fewer names is asked all of them. Every request at every name of
the corpus would have taken hours for each server, so this post does not claim it. What it
claims is every kind of request, on every project, at a large sample of places.
""", nkWarning, "A sample, said plainly")

nbText: """
## What this taught the port

- **Nothing to fix.** The language server's upstream tests, the recorded sessions of *The
  server, whole* and now the corpus agree. The final audit can count the language server as
  checked on real code, and this post tells it so.
- **A tool's cost counts too.** The first run with 400 names stalled for two hours on one
  project. The servers were fine: the driver read their answers by slicing the rest of the
  stream after each message, which is quadratic, and with completions everywhere the stream
  is hundreds of megabytes. The hover driver had the same `split`. Both now read by offset,
  and the project takes seconds.
- **The driver stays.** `drive.py` is listed in `AGENTS.md` beside the hover driver, to run
  after a change to the language server.

### Next side quests

- **The editor that types.** A repository's history replayed as `didChange` messages, which
  this session never sends: every answer here is about saved files.
- **Where the allocator goes.** An eighth of what is left of the port's time is Nim's
  allocator.

## Sources

- The data: [`runs.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/every_request_everywhere/runs.json)
  and the driver, [`drive.py`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/every_request_everywhere/drive.py).
- Upstream's language server, `language-server/src/` in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/language-server/src), v1.19.2.
- The earlier sessions: [Hover over the corpus](../hover-over-the-corpus/) and
  [The server, whole](../the-server-whole/).
"""

nbSave
