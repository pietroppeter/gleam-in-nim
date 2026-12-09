Every place where the Nim port knowingly behaves differently from Gleam at the pin, with the
reason ([decision 0003](#0003-the-pinned-compiler-and-its-tests-are-the-specification)). Anything not listed here must be identical.

- **An unprintable character in a version requirement.** When a requirement holds a character
  the version lexer does not know, the error shows it the way Rust's `{:?}` does. Rust escapes
  every character Unicode calls non-printable (`\u{200b}`); the port escapes only the control
  characters and prints the others as they are. Tables for the full rule are not worth their
  size for an error message about a character nobody types. (`hexpm/version/parser.nim`,
  `debugEscape`.)

- **`0.0` and `-0.0` in one `case`.** Upstream's case compiler keeps its choices in a
  `HashMap` keyed by the check; a float check hashes the float's bits but compares the floats,
  so `0.0` and `-0.0` are equal with different hashes. Whether `-0.0` finds the choice made for
  `0.0` then depends on the random seed of the map: in 2 runs out of 300 the reference merges
  them and reports the `-0.0` clause as unreachable, in the others it keeps them apart. The port
  always keeps them apart, the reference's usual answer. (`exhaustiveness.nim`,
  `BranchSplitter`; the post *Every case, covered*.)

- **The order of requirements in the resolver.** Upstream hands the solver the requirements of
  a release, and of the project, in the order of a Rust `HashMap`, which changes from run to
  run; on a few invented package worlds in a hundred, two runs pick other versions or print
  another error. The port takes them in the order of their names, and pubgrub's maps keep
  insertion order: one answer, the one the reference gives with that order. Decision 0012 and
  the post *The resolver changes its mind*. (`pubgrub/internal/core.nim`,
  `addIncompatibilityFromDependencies`.)

- **Which variable an alternative pattern misses.** When an alternative pattern of a clause
  (`a as b | _`) binds fewer variables than the first one, the error names one of the missing
  ones. Upstream takes the first of a `HashSet`, so the name changes from run to run when more
  than one is missing (`a` in about half the runs, `b` in the other half). The port takes the
  first of a Nim `HashSet`, which is always the same. (`typ/pattern.nim`,
  `inferAlternativeMultiPattern`; the post *Typing a case*.)

- **Which alias names an internal type that two modules re-export.** When two public modules
  each alias the same internal type (`pub type Fragment = internal.Fragment`), a signature that
  uses the type shows one of the aliases, and it links to that alias's page. Upstream records
  the aliases while walking its importable modules, an `imbl::HashMap` whose order changes from
  run to run, and the last one wins: `gleam docs build` of the same package gives one alias in
  some runs and the other in the rest (the same for the type printer of errors and hovers). The
  port walks a Nim `Table`, in an order that is always the same, so it always gives one of
  upstream's answers. `tools/docscheck.nim` asks the reference again when the pages differ.
  (`typ/environment.nim`, the names of a module; the post *The documentation pages*.)

- **The order of the conflicting packages in the last-resort error.** When upstream cannot
  explain a failed resolution as paths from the project to a package, it lists the packages
  involved from an `imbl::HashSet`, in an order that changes from run to run. The port sorts
  them by name. The differential test sorts upstream's list the same way before comparing.
  (`derivation_tree.nim`, `fallbackExplanation`; the post *Why no version fits*.)

- **When the parameters of a request are read.** Upstream's message buffer deserialises the
  parameters of a request into their `lsp_types` struct as soon as it reads the message, and the
  server panics when they do not fit. The port keeps them as JSON until the server reads them,
  so a request with broken parameters fails a little later, in the server. Notifications are read
  where upstream reads them, URLs included. (`language_server/messages.nim`; the post *Talking to
  the editor*.)

- **Hosts in URLs.** The port reads the host of a URL for ASCII names only: a non-ASCII name,
  an `xn--` label, or an IP address raises `UrlNotPorted`, where upstream runs IDNA and the IP
  parsers. A URL with such a host has no path for the language server anyway, unless a Windows
  drive letter after the host removes it. In the recorded URLs, 93 of 2,000 have such a host and
  are left out of the comparison. (`url.nim`; the post *Talking to the editor*.)

- **Editing `gleam.toml`.** `gleam add` and `gleam remove` edit `gleam.toml` and
  `manifest.toml` the way the crate toml_edit does, keeping the rest of the file as written; the
  crate is not ported, only the edits those commands make. A dependency table written inline
  (`dependencies = { ... }`) or with dotted keys is not edited: `gleam remove` says the package
  is not there, where upstream removes it. (`cli/toml_edit.nim`; the post *Git, add, remove and
  a tree*.)

- **The order of `build/packages/packages.toml`.** Upstream writes the packages from a
  `HashMap`, in an order that changes from run to run, and the `[git.NAME]` tables too; the
  port writes them sorted by name. The tables are the same. (`cli/dependencies.nim`, `LocalPackages.toToml`.)

- **Where a Hex API answer is wrong.** When the JSON of a release from the Hex API is not what
  the client expects, serde_json's message ends with where the problem is (`at line 1 column
  42`); the port's, read with `std/json`, ends before. Hex has not sent such an answer in our
  runs. (`hexpm.nim`, `parseReleaseWithMeta`.)

- **The order of some language server answers.** Upstream keeps the diagnostics of several
  files, completion items, references, highlights and the text edits of one file in a `HashMap`
  or `HashSet`, so their order changes from run to run. The port's order is fixed. LSP gives
  these lists no meaning in their order; the recorded sessions are compared with them sorted.
  (`tests/test_lsp_sessions.nim`; the post *The server, whole*.)

- **The order of requirements in a Hex package.** `gleam publish` and `gleam export
  hex-tarball` write the requirements of `metadata.config` from the project's dependencies, a
  `HashMap` upstream: their order, and so the package's checksum, changes from one run of the
  reference to the next (five runs on one package, five checksums). When a dependency is not
  from Hex, the error names the first one in that order. The port goes in the order of
  `gleam.toml`. `tools/hextarballcheck.nim` compares these with the requirements sorted.
  (`cli/publish.nim`, `metadataConfig`; the post *Publishing a package*.)

- **Sparse and special files in a Hex package.** The crate tar writes a sparse file, a FIFO or
  a device file found in `src` or `priv` with its own kind of entry. The port's tar writer has
  only regular files and directories, and fails with an error naming the file. A package
  carries none of these. (`tar_builder.nim`.)

- **Opening the browser or the documentation.** Upstream opens the Hex sign-in page and
  `gleam docs build --open` with the crate opener 0.8.5: `$BROWSER` (for the sign-in), otherwise
  `xdg-open`, otherwise a copy of the xdg-open script the crate carries, run with `sh`. The port
  (`opener.nim`) does the first two and, where upstream would run its script, gives up silently,
  as upstream does when the script fails (it is not waited for). WSL, macOS and Windows are not
  ported.

- **Where a compiler bug happened.** Upstream's message for a panic names the Rust file and line
  (`Panic: .../parse.rs:2256`). The port's bugs are Nim exceptions; a release build keeps no
  stack trace, so the line is left out, as upstream does for a panic without a location, and
  the message is Nim's (`value out of range: ...`). (`cli/panic.nim`.)

- **The scrypt work factor of a stored Hex token.** age picks it by timing scrypt on the
  machine, aiming at one second; the port's scrypt is about 1.8 times slower than the crate's,
  so it picks a factor one step lower more often. Either compiler reads the other's file
  (decision 0023). (`age.nim`, `targetScryptWorkFactor`.)
