## port-part-of: opener 0.8.5 (src/lib.rs, src/linux_and_more.rs; the crate Gleam locks)
## port-status: verified
## (`open` and `open_browser` on Linux and other Unixes; not WSL, macOS or Windows)
# SPDX-License-Identifier: Apache-2.0
#
# The crate opener (MIT or Apache-2.0) opens a file or a link with the
# system's default program. Gleam calls `open_browser` to sign in to Hex
# (compiler-cli/src/hex/auth.rs) and `open` for `gleam docs build --open`
# (compiler-cli/src/docs.rs). On Linux, without WSL:
#
# - `open` starts `xdg-open PATH` and does not wait for it. When `xdg-open`
#   cannot be started, the crate runs its own copy of the xdg-open script with
#   `sh -s`; the port does not carry that script and gives up silently there,
#   as the crate does when the script fails (it does not wait for it either).
#   The only error left is the crate's: `sh` cannot be started.
# - `open_browser` starts `$BROWSER PATH` when the variable is set (an error
#   when it cannot be started), otherwise it is `open`.
#
# WSL's `wslview` and the other systems are not ported (docs/divergences.md).

import std/[options, os, osproc]

type OpenError* = object
  ## `OpenError`, by its `Display`: only `Spawn` can happen in what is ported.
  message*: string

func `$`*(error: OpenError): string = error.message

proc spawnDetached(command: string, args: openArray[string]): bool =
  ## `Command::new(command).args(args)` with null standard streams, `spawn()`,
  ## and the child left to run: true when it started.
  try:
    let process = startProcess(command, args = args, options = {poUsePath, poDaemon})
    process.close()  # the handles only; the program goes on
    true
  except OSError:
    false

proc open*(path: string): Option[OpenError] =
  ## `opener::open`: `xdg-open PATH`, not waited for.
  if spawnDetached("xdg-open", [path]): return none(OpenError)
  # The crate's fallback is its xdg-open script, run by `sh`.
  if findExe("sh").len == 0:
    return some(OpenError(message: "error spawning command(s) 'sh'"))
  none(OpenError)

proc openBrowser*(path: string): Option[OpenError] =
  ## `opener::open_browser`: `$BROWSER PATH` when the variable is set.
  if existsEnv("BROWSER"):
    let browser = getEnv("BROWSER")
    if spawnDetached(browser, [path]): none(OpenError)
    else: some(OpenError(message: "error spawning command(s) '" & browser & "'"))
  else:
    open(path)
