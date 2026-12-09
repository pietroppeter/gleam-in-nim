## devlog: 9 Dec 2026 M | The last of config.rs | The step on files, configuration and metadata closes: config.rs's last function, the one that reads gleam.toml from disk and turns a TOML error into the error the build prints, is ported, and upstream's three snapshots of that error now match whole.
## kind: port
import std/[strutils]
import nimib
import ../blocks
import ../../src/gleam_in_nim/[config, error]
import ../../src/gleam_in_nim/config/read

nbInit
nb.usePost()

nbText: """
## The short version

The roadmap step *Files, configuration and metadata* was the last one still open from the
early plan. Most of it had landed piece by piece, in other steps, as they needed it:

- **`io.rs`**, the file system the compiler works through, came with the package compiler
  ([Loading a module](../loading-a-module/)).
- **`metadata.rs`**, the cache of a module, came with it too ([The cache of a
  module](../the-cache-of-a-module/)).
- **`config.rs`**: reading `gleam.toml` came with the step on TOML ([Reading
  gleam.toml](../reading-gleam-toml/)), and `locked`, which decides which dependencies keep
  their versions when the manifest is stale, came with writing `manifest.toml`.

What was left is one small function, `PackageConfig::read`, and the helper behind it,
`deserialise_config`. They are ported now, in `src/gleam_in_nim/config/read.nim`, and with them
every test of `config.rs` is replayed in full.

## The error a person sees

`toml` renders a broken `gleam.toml` as a caret under the line. The build does not print that
alone: `deserialise_config` wraps it in the compiler's own `Error::FileIo`, which names the
action and the file. Here is the port doing it while this page is built, on the document of
upstream's test `deny_extra_deps_properties` (a git dependency with a key it does not know):
"""

nbCode:
  let toml = """
name = "wibble"
version = "1.0.0"

[dependencies]
aide_generator = { git = "git@github.com:crowdhailer/aide.git", ref = "f559c5bc", extra = "idk what this is" }
"""
  try:
    discard deserialiseConfig("gleam.toml", toml)
  except CompileFailure as failure:
    echo failure.error.prettyString.strip

nbText: """
Until now `tests/test_config.nim` checked only the TOML part of the three snapshots that show
this message, since the step on TOML came before the compiler's errors were ported. It now
compares the whole of each, byte for byte, as `insta` does.
"""

nbNote("""`config.rs` holds both the types and `read`. In the port, `config.nim` cannot make the
compiler's `Error`: `error.nim` reaches `config.nim` through the resolver and the manifest, and
that circle of imports does not compile. So `read` lives in its own small file, `config/read.nim`, which
imports both, as `locked` already lives beside the stale package remover. The command line's
`readConfig` calls the same procedure, so there is one place that turns a TOML error into a
build error.""", nkNim, "How the port does it")

nbText: """
## What this changes for the port

- The step `io-config-metadata` is done ([Roadmap](../../roadmap/)), and the row of `config` in
  the [Coverage map](../../coverage/) with it.
- `PackageConfig.read(path, fs)` reads a `gleam.toml` through any of the port's file systems,
  the in-memory one of the tests included.

## Sources

- `compiler-core/src/config.rs` and its snapshots, Gleam v1.19.2.
"""

nbSave
