## Hex packages for the tools and tests, until the port downloads them itself
## (the step hex-client): the tarballs of a `manifest.toml`, fetched with curl
## into .corpus-cache/hex/, checked against the manifest's checksum and
## unpacked into build/packages/<name>.
import std/[os, osproc, strutils]

const root = currentSourcePath().parentDir.parentDir

proc run(cmd: string): (string, int) = execCmdEx(cmd)

proc hexDependencies*(dir: string) =
  ## Every package of manifest.toml into build/packages/<name>, from Hex.
  ## Raises `IOError` when a download, checksum or unpacking fails.
  let manifest = readFile(dir / "manifest.toml")
  for line in manifest.splitLines:
    if not line.strip.startsWith("{ name = "): continue
    proc field(name: string): string =
      let start = line.find(name & " = \"")
      if start < 0: return ""
      let from0 = start + name.len + 4
      line[from0 ..< line.find('"', from0)]
    let (name, version, checksum) = (field("name"), field("version"), field("outer_checksum"))
    let tarball = root / ".corpus-cache" / "hex" / name & "-" & version & ".tar"
    if not fileExists(tarball):
      createDir tarball.parentDir
      let (output, code) = run("curl -sSfL -o " & quoteShell(tarball) &
        " https://repo.hex.pm/tarballs/" & name & "-" & version & ".tar")
      if code != 0: raise newException(IOError, "downloading " & name & ": " & output)
    let (sum, _) = run("sha256sum " & quoteShell(tarball))
    if sum.splitWhitespace[0].toUpperAscii != checksum.toUpperAscii:
      raise newException(IOError, "the checksum of " & tarball & " is not the manifest's")
    let target = dir / "build" / "packages" / name
    createDir target
    let (output, code) = run("tar -xOf " & quoteShell(tarball) & " contents.tar.gz | tar -xz -C " &
      quoteShell(target))
    if code != 0: raise newException(IOError, "unpacking " & name & ": " & output)

