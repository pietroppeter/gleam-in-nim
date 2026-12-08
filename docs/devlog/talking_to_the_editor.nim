## devlog: 8 Dec 2026 ZD | Talking to the editor | How an editor and the language server talk: framed JSON on standard input and output, a buffer that waits for you to stop typing, and file URLs that turn into paths in surprising ways. Ported and checked on generated message streams.
## kind: port
import std/[json, options, streams, strutils]
import nimib
import ../blocks
import gleam_in_nim/lsp_server
import gleam_in_nim/language_server/messages
import ../../tools/messagetrace

nbInit
nb.usePost()

nbText: """
## The short version

- An editor and a language server talk in **JSON-RPC** over the server's standard input and
  output. Each message is a JSON object behind a `Content-Length` header. Gleam uses the Rust
  crate `lsp-server` for that part, so the port now has it too (`lsp_server.nim`).
- Gleam does not answer every keystroke. Its **message buffer** (`messages.rs`) collects the
  edits and waits for a pause of 100 milliseconds, or for a question (a request), before it
  asks for a compile. That is now `language_server/messages.nim`.
- Files are named by **URLs** (`file:///home/me/app/src/app.gleam`), and turning one into a
  path is a small adventure: `untitled:///x` has a path, `http://localhost/x` too, and
  `file://server/C:/x` loses its host. The port reads them as the Rust crate `url` does.
- Checked against upstream with generated input: 150 of 150 message streams and 1,907 of 1,907
  URLs give the same answer. Plus the 10 tests of `lsp-server` itself.

## A message on the wire

A language server is a program the editor starts and talks to through pipes. What goes
through the pipes is text: a header with the length of the JSON that follows, a blank line,
then the JSON. Here is a hover request, written by the port and read back:
"""

nbCode:
  let hover = toMessage(Request(id: requestId(7), `method`: "textDocument/hover",
    params: %*{"textDocument": {"uri": "file:///home/me/app/src/app.gleam"},
               "position": {"line": 3, "character": 10}}))
  let wire = newStringStream()
  hover.write(wire)
  echo wire.data
  wire.setPosition(0)
  echo read(wire).get.vRequest.`method`

nbText: """
Three kinds of message share the pipe. A **request** has an `id` and wants an answer (hover,
go to definition). A **response** carries the answer back with the same `id`. A
**notification** has no `id` and wants nothing back (I opened a file, I typed).

Two details matter when the answer must be byte for byte Rust's. The keys of a JSON value
the server writes come out sorted, because `serde_json` keeps an object in a `BTreeMap`
(`position` before `textDocument` above). And `jsonrpc` comes first, then the fields of the
message in the order the Rust struct declares them.

## Waiting for a pause

If the server compiled after every keystroke, typing would feel slow. So `MessageBuffer`
collects notifications, and gives them to the server in one batch, with a `CompilePlease` at
the end, in two cases: when no message arrives for 100 milliseconds, or when a request
arrives, which needs an answer from up-to-date code. Here a file is opened and edited twice,
the editor pauses, then asks for a hover:
"""

nbCode:
  proc framed(o: JsonNode): Message = messageFromJson(o)
  let (server, client) = Connection.memory
  let uri = "file:///home/me/app/src/app.gleam"
  client.sender.send framed(%*{"method": "textDocument/didOpen", "params": {"textDocument": {
    "uri": uri, "languageId": "gleam", "version": 1, "text": "pub fn main() { 1 }"}}})
  for (version, text) in [(2, "pub fn main() { 12 }"), (3, "pub fn main() { 123 }")]:
    client.sender.send framed(%*{"method": "textDocument/didChange", "params": {
      "textDocument": {"uri": uri, "version": version},
      "contentChanges": [{"text": text}]}})
  var buffer = initMessageBuffer()
  proc show(next: Next) =
    case next.kind
    of nxMorePlease: echo "more please"
    of nxStop: echo "stop"
    of nxHandle:
      echo "handle:"
      for m in next.messages: echo messageLine(m)
  for _ in 1 .. 4: show buffer.receive(server) # three messages, then the pause
  client.sender.send hover
  show buffer.receive(server)

nbText: """
The two edits both reach the server, and the server keeps the last text of each file, so
the compile sees `123`. A request skips the wait: the compile and the hover go out together.

Two more cases: a change that is not the whole document (a range and its new text) is
dropped, because Gleam asks editors for whole documents; and a `shutdown` request is
answered at once, then the buffer waits up to 30 seconds for `exit` and stops.

## From a URL to a path

The editor names a file with a URL, and the server needs a path. Upstream asks the crate
`url` to parse it and then calls `to_file_path`. The parsing follows the
[WHATWG URL standard](https://url.spec.whatwg.org/), the one browsers use, so a URL is
cleaned up before anything looks at its path:
"""

nbCode:
  for u in ["file:///home/me/my%20app/src/app.gleam",
            "file://localhost/home/me/app/src/./lib/../app.gleam",
            "FILE:\\\\\\home\\me\\app.gleam",
            "file:///home/me/app/src/app.gleam?line=3#top",
            "file://server/C:/share/app.gleam",
            "untitled:///scratch.gleam",
            "http://%6cocalhost/home/me/app.gleam",
            "file://server/share/app.gleam",
            "untitled:Untitled-1"]:
    echo u, "\n    ", urlLine(u)

nbText: """
Percent escapes are decoded, `.` and `..` are resolved, backslashes count as slashes in a
`file:` URL, and the query and the fragment are not part of the path. `panic` is what the
server does with a URL it cannot turn into a path: it stops.

The last four lines surprised me. A host makes `to_file_path` fail (`file://server/...`),
except that a Windows drive letter after the host removes the host while parsing, so
`file://server/C:/share` becomes `/C:/share`. And `to_file_path` never looks at the scheme: a
URL of any scheme with no host and a path that starts with a slash has a path. Even `http`
qualifies, if its host decodes to `localhost`. An editor will not send these, but the
comparison below did, and the port now agrees.
"""

nbNote("""Upstream panics on a URL it cannot read, in the middle of reading the message, before
the buffer decides whether it wants the message at all. The first comparison found this:
two streams differed because a change notification named `src/app.gleam` (no scheme), in a
message the buffer then drops. The port checks every URL of a notification when it reads it,
as serde does.""", nkGleam, "Read everything, use a little")

nbText: """
## How it was checked

Nothing in upstream's test suite exercises these files, so the check makes its own input.
A Python script writes 150 streams of messages as an editor would send them: opens, edits
(whole and partial), saves, closes, every request the server knows and some it does not,
responses, pauses, progress reports, shutdowns, headers in odd capitals, JSON with keys in
any order, and URLs from the table above and worse. A Rust test added to the pinned
compiler feeds each stream to the real `MessageBuffer` and prints what it hands the server;
the port prints the same for the same bytes. A second script writes 2,000 URLs from pieces
(`%2e%2E`, `C|`, `localhost`, tabs, `%FF`) and both sides print the path or `panic`.
"""

nbCode:
  var same = 0
  let all = scripts()
  for path in all:
    if trace(readFile(path)) == readFile(path.changeFileExt("trace")): inc same
  echo same, " of ", all.len, " message streams identical"
  let urls = readFile(messagesDir / "urls.jsonl").strip.splitLines
  let expected = readFile(messagesDir / "urls.trace").strip.splitLines
  var urlSame, notPorted = 0
  for i, line in urls:
    let got = urlLine(parseJson(line).getStr)
    if got == "not ported": inc notPorted
    elif got == expected[i]: inc urlSame
  echo urlSame, " of ", urls.len - notPorted, " URLs identical, ", notPorted,
    " with a host the port does not read"

nbText: """
The first run of the URLs found 223 differences, all the same story: the port refused every
scheme but `file`, and upstream does not. A run with 600 streams and 30,000 URLs (another
seed, not kept in the repository) agreed everywhere too.

The hosts the port does not read are names with non-ASCII letters, `xn--` labels and IP
addresses: upstream runs them through IDNA and the IP parsers, which would be a port of their
own for URLs that have no path anyway. They are in the list of
[divergences](../../decisions/#divergences), with the one other difference: a request keeps its parameters
as JSON until the router reads them, where upstream reads them with the message.

## What this changes for the port

- New: `lsp_server.nim` (the crate `lsp-server` 0.10.0: messages, framing, channels in memory
  and over standard input and output, the handshake, shutdown), `url.nim` (the crate `url`
  2.5.8, as much as `to_file_path` needs), `language_server/messages.nim` (`messages.rs`) and
  `language_server/progress.nim` (`progress.rs`). `error.nim` gains `LspMessageSendFailed`
  and `LspMessageReceiveFailed`.
- `tests/differential/lsp/capture_messages.sh` records the streams (`gen_messages.py`,
  `gen_urls.py`, `port_trace.rs`); `tests/test_messages.nim` replays them, and ports the ten
  tests of `lsp-server`.
- The transport over standard input and output was checked by hand: a small server answered
  `initialize`, a hover and `shutdown` from a Python client. It will be tested for real with
  the server loop.
- Left in `lsp-server`: the router and the server, which need the project compiler, and the
  one completion test that needs the last good compile.

## Sources

- [`language-server/src/messages.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/messages.rs),
  [`progress.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/progress.rs)
  and `path` in [`lib.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/lib.rs),
  Gleam v1.19.2.
- The crate [lsp-server 0.10.0](https://docs.rs/lsp-server/0.10.0/lsp_server/) (part of
  rust-analyzer) and the crate [url 2.5.8](https://docs.rs/url/2.5.8/url/), the versions in
  Gleam's `Cargo.lock`; read from their published sources.
- The [Language Server Protocol](https://microsoft.github.io/language-server-protocol/) and the
  [WHATWG URL standard](https://url.spec.whatwg.org/).
"""

nbSave
