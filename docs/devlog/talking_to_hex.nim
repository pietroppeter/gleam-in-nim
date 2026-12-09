## devlog: 9 Dec 2026 B | Talking to Hex | gleam publish now uploads, and the Hex account commands work: signing in, a token kept encrypted on disk, retiring, reverting, owners. All of it tested against a stand-in for Hex on this machine, side by side with the reference, without a single request to the real one.
## kind: port
import std/[base64, json, os, sequtils, strformat, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/encryption

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  dataDir = docsDir / "devlog" / "data" / "talking_to_hex"
  api = parseFile(dataDir / "hexapi.json")
  cli = parseFile(dataDir / "hexcli.json")
  ageLines = readFile(dataDir / "age.txt").splitLines

proc codeLines(path: string): int =
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

proc mutants(): (int, int) =
  ## "mutants: SAME of TOTAL identical (...)", the last line of the age test.
  for line in ageLines:
    if line.startsWith("mutants: "):
      let words = line.splitWhitespace
      return (words[1].parseInt, words[3].parseInt)

let
  src = root / "src" / "gleam_in_nim"
  authLines = codeLines(src / "cli" / "hex" / "auth.nim")
  ageCode = codeLines(src / "age.nim") + codeLines(src / "crypto" / "scrypt.nim") +
    codeLines(src / "crypto" / "chacha20poly1305.nim") + codeLines(src / "crypto" / "hmac.nim")
  (mutSame, mutTotal) = mutants()
  scenarios = cli["scenarios"]
  withTty = toSeq(scenarios).filterIt(it{"tty"}.getBool).len
  requests = toSeq(scenarios).mapIt(it["requests"].getInt).foldl(a + b, 0)

nbText: fmt"""
## The short version

- **What**: the second part of `gleam publish` and the commands that need a Hex account:
  `publish` uploads the tarball of [part one](../publishing-a-package/) and the documentation,
  `docs publish` and `docs remove`, `hex retire`, `unretire`, `revert`, `owner add`,
  `owner transfer` and `hex authenticate`. Under them, signing in to Hex
  (`cli/hex/auth.nim`, {authLines} lines) and the rest of the Hex client.
- **Signing in** is the interesting part. Gleam asks Hex for a code, opens your browser, waits
  for you to approve, and gets a token back. It keeps that token in a file, encrypted with a
  password you choose, in the format of the tool *age*. The port now reads and writes that
  file: age, scrypt, ChaCha20-Poly1305 and HKDF in Nim, {ageCode} lines
  ([decision 0023](../../decisions/#0023-the-encryption-of-the-hex-token-age-with-a-passphrase-is-written-here-too)).
- **Checked, piece by piece, against the Rust crates**: every request the Hex client builds
  and every answer it reads, {api["identical"].getInt} of {api["cases"].getInt} cases identical;
  {mutSame} of {mutTotal} broken encrypted files give the same answer as the crate age, down to
  the kind of error.
- **Checked, whole, against the reference `gleam`**: {cli["total"].getInt} scenarios, each run
  by both compilers against a stand-in for Hex on this machine, {withTty} of them typed into a
  real terminal. {cli["same"].getInt} of {cli["total"].getInt} give the same output, the same
  exit code, the same requests to Hex and the same files on disk. A token stored by either
  compiler is read by the other ({cli["crossed"].getInt} of 2).
- **Nothing was sent to Hex.** No real publish, no real account, no real token.
"""

nbText: """
## Signing in, from the beginning

A command that changes something on Hex (publishing, retiring a release) must say who is
asking. Hex calls that an API key, or now a token. How Gleam gets one is worth telling in
order, because each step leaves a trace on your disk or your screen.

1. **A code for your browser.** Gleam asks Hex for a *device authorisation*: a short code
   (`ABCD-1234`) and a page where you type it. This is OAuth's *device flow*, made for
   programs that cannot show a login form themselves, like a TV or a terminal
   ([RFC 8628](https://www.rfc-editor.org/rfc/rfc8628)). Gleam prints the code, waits for
   Enter, and opens the page in your browser.
2. **Polling.** While you approve in the browser, Gleam asks Hex every few seconds whether
   you have. Hex answers *not yet*, *slow down*, or with two tokens: an access token, good
   for a short while, and a refresh token, good for much longer, that buys new access tokens.
3. **A local password.** The refresh token is as good as your account, so Gleam does not
   store it as it is. It asks for a password (at least eight characters, not printed as you
   type), encrypts the token with it, and writes the result to
   `~/.cache/gleam/hex/hexpm/credentials.toml`, with a SHA-256 of the token beside it.
4. **Old keys go.** If an older Gleam left an API key on disk, Gleam revokes it on Hex and
   deletes the file.
5. **Next time**, Gleam asks for the local password, decrypts the refresh token, trades it for
   a fresh access token, and asks for your two-factor code when the command writes.

If Hex has revoked the session in the meantime, step 5 fails and Gleam goes back to step 1,
in the same run. The port does all of this as upstream does, in the same order, with the same
words on the screen.
"""

nbNote("""
Gleam's `auth.rs` is `async` (it runs on the tokio runtime) because the HTTP client is. The
port sends its requests one after the other, and the poll of step 2 waits with `sleep`. There
is never more than one request in flight in this code, so nothing is lost.
""", nkNim, "No async")

nbText: """
## age, a file format for one secret

[age](https://age-encryption.org) is a small tool and format for encrypting files, by Filippo
Valsorda and Ben Cartwright-Cox; Gleam uses its Rust implementation, the crate `age`. A file
encrypted to a passphrase has a header that is plain text, then the encrypted payload, and the
whole is wrapped in base64 (*armor*) so it can sit in a TOML file. The port's
`encryptWithPassphrase` writes one (here with a tiny work factor, so this page builds fast):
"""

nbCode:
  let armored = encryptWithPassphrase(cast[seq[byte]]("not a real token"), "local password", 4)
  echo armored

nbText: """
Under the armor, the header says what is needed to open it: the format's version, one
*stanza* for the passphrase (`scrypt`, a random salt, and the work factor, here 4), the file
key wrapped with the passphrase, and a MAC over the header so nobody can change it unseen.
"""

nbCode:
  let body = armored.splitLines[1 .. ^3].join
  let raw = decode(body)
  echo raw[0 ..< raw.find("\n---")]

nbText: """
- **scrypt** turns the passphrase into a key, slowly on purpose: it fills and reads memory
  2^N times ([RFC 7914](https://www.rfc-editor.org/rfc/rfc7914)), so guessing passwords is
  expensive. age picks N by timing scrypt on your machine until one try takes about a second.
- The key from scrypt unwraps the **file key**, a random 16 bytes. From it, HKDF
  ([RFC 5869](https://www.rfc-editor.org/rfc/rfc5869)) derives a MAC key for the header and,
  with a random nonce, the key of the payload.
- The payload is cut in chunks of 64 KiB, each sealed with **ChaCha20-Poly1305**
  ([RFC 8439](https://www.rfc-editor.org/rfc/rfc8439)): ChaCha20 hides the bytes, Poly1305
  makes a tag that fails if one bit changes. The last chunk carries a flag, so a file cut short
  is caught.

And the other way, with the right password:
"""

nbCode:
  echo decryptWithPassphrase(cast[seq[byte]](armored), "local password")

nbNote("""
None of this is in Nim's standard library, and the compiler depends on one package only
(`bigints`). So, like the hashes and the gzip of the Hex client
([decision 0018](../../decisions/#0018-the-hex-client-s-hashes-signatures-and-gzip-are-written-here-only-tls-comes-from-the-system)), it is written
here from the RFCs, checked against their test vectors, and then against the crate: each side
encrypts and the other decrypts, and both are fed the crate's own files broken in every way
we could think of (armor lines cut, headers with a byte changed, stanzas swapped, payloads
truncated). A broken file must not only fail on both sides, it must fail with the same kind
of error, so the port follows the crate's parser even in the order it gives up.
""", nkNim, "Written here, checked against the crate")

nbText: fmt"""
## A Hex on this machine

The rule for this part was set before it started: Hex is only ever talked to through recorded
or local answers. No real publish, no real API key. So how do you run `gleam publish` and see
what it does?

- **Below the network**, as before: the Hex client builds requests and reads answers without
  sending anything (upstream's `hexpm` crate is written that way, the caller sends). So a Rust
  program calls the crate and a Nim program calls the port with the same arguments, thousands
  of times, and the two outputs are compared ({api["identical"].getInt} of
  {api["cases"].getInt} identical, upstream's 50 tests of the crate pass too).
- **At the network**, for the commands themselves: `tests/differential/hexcli/fake_hex.py` is
  a small HTTPS proxy. Both compilers are started with `HTTPS_PROXY` pointing at it and a
  certificate authority made for the run, so when they connect to `hex.pm`, `repo.hex.pm` or
  `github.com`, they reach the proxy, which answers as the scenario says and writes down every
  request. Nothing leaves the machine.
- **At the terminal**: some questions are asked on the terminal itself (`/dev/tty`), not on
  standard input, like the local password. The harness runs those scenarios in a
  pseudo-terminal and types the answers when the prompts appear.

Each scenario runs twice, once per compiler, in a fresh home directory, and four things must
match: what is printed, the exit code, the requests Hex received (method, path, headers, body),
and the credentials file left on disk, once decrypted. Over the {cli["total"].getInt} scenarios
the reference sent {requests} requests to the stand-in, and the port the same ones.
"""

let rows = toSeq(cli["scenarios"]).mapIt((
  scenario: it["scenario"].getStr,
  exit: it["exit"].getInt,
  requests: it["requests"].getInt,
  terminal: (if it["tty"].getBool: "yes" else: ""),
  same: (if it["same"].getBool: "✓" else: "✗")))

nbFold("The scenarios"):
  let t = tabella(rows):
    optCssTheme()
  nbTable t

nbText: """
## What the comparison found

The first runs did not all agree, and each difference was a small lesson.

- **An option called `--version`.** `gleam hex retire --package wibble --version 1.0.0`
  printed the port's version and stopped. The port's command-line parser (a translation of
  the part of clap that Gleam uses) took any argument spelled `--version` for the built-in
  version flag; clap does that only when the command has no option of that name. Fixed in
  `clap.nim`; the earlier comparison of 207 command lines had no command with such an option.
- **`accept: */*`.** reqwest, the HTTP client of Gleam, adds this header to a request that has
  none. Hex does not care, but the requests were not the same until the port added it too.
- **File times in the tarball.** A tar header holds each file's modification time, so the
  same project copied twice gave two different uploads. Not a bug, a harness lesson: the
  projects are now written with a fixed time.
- **A terminal left without echo.** After the local password, the two-factor code was not
  shown as it was typed. Reading a password turns the terminal's echo off, on the input and
  on the output side, which here are the same terminal. The port saved the output side's
  settings after it had already changed the input's, so it "restored" the terminal without
  echo. rpassword saves both before changing either; so does the port now.
- **A TOML error, printed raw.** A broken `credentials.toml` printed the port's error object
  instead of the message with the line and a caret: a missing import.

After these, {cli["same"].getInt} of {cli["total"].getInt}.
""".fmt

nbNote("""
Two scenarios cannot be compared byte for byte, and are not in the list: the browser (the
harness sets `BROWSER=true`, so nothing opens; the port tries `$BROWSER` and `xdg-open` but not
the copy of the xdg-open script that the crate opener carries, see *Divergences*), and the
scrypt work factor, which depends on how fast each machine, and each scrypt, is. The port's
scrypt is about 1.8 times slower than the crate's, so it sometimes picks one step less. Either
compiler reads the other's file.
""", nkWarning, "What is not the same")

nbText: """
## What this changes for the port

- `gleam publish` is whole, and with it the Hex account commands: `compiler-cli/src/hex.rs`,
  `hex/auth.rs`, `owner.rs`, `publish.rs`, `compiler-core/src/hex.rs`, `encryption.rs` and the
  whole of the `hexpm` crate are ported (see the [coverage map](../../coverage/)).
- `tests/differential/hexcli/run.py REFERENCE PORT` is the check for any later change to these
  commands, and the way to look at a new Hex scenario without touching Hex.
- Signing in with a real account was not tried, on purpose. If one day it is, the first run
  should be by a person, with their own account.
- What is left of the [roadmap step](../../roadmap/) is part three: `gleam shell` and the last
  pieces of the command line.

## Sources

- The Gleam source at v1.19.2:
  [compiler-cli/src/hex/auth.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/hex/auth.rs),
  [compiler-cli/src/hex.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/hex.rs),
  [compiler-cli/src/publish.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/publish.rs),
  [compiler-core/src/encryption.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/encryption.rs),
  [hexpm/src/lib.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/hexpm/src/lib.rs).
- The age format: [the specification](https://github.com/C2SP/C2SP/blob/main/age.md) and the
  crate [age 0.12.1](https://docs.rs/age/0.12.1/age/), read in the pinned Cargo registry.
- [RFC 8628](https://www.rfc-editor.org/rfc/rfc8628) (OAuth device flow),
  [RFC 7914](https://www.rfc-editor.org/rfc/rfc7914) (scrypt),
  [RFC 8439](https://www.rfc-editor.org/rfc/rfc8439) (ChaCha20-Poly1305),
  [RFC 5869](https://www.rfc-editor.org/rfc/rfc5869) (HKDF).
- The crates rpassword 7.5 (reading a password from the terminal), reqwest (the default
  `accept` header) and clap, read in the Cargo registry.
- The port: `src/gleam_in_nim/cli/hex/auth.nim`, `age.nim`, `crypto/`, `hexpm.nim`, and the
  tests `tests/differential/hexapi`, `tests/differential/age`, `tests/differential/hexcli`.
"""

nbSave
