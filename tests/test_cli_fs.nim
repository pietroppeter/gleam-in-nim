## port-part-of: compiler-cli/src/fs/tests.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the file above.
#
# The helpers live where the port put them: `git_init` and
# `is_inside_git_work_tree` in cli/new.nim, `hardlink_dir` in
# cli/dependencies.nim, `extract_distro_id` in cli/beam_compiler.nim.

import std/[algorithm, os, strutils]
import gleam_in_nim/cli/[beam_compiler, dependencies, fs, new]
import gleam_in_nim/build/package_loader/gleam_file
import gleam_in_nim/[flate, io]

proc tempDir(): string =
  result = getTempDir() / "gleam-in-nim-fs-" & $getCurrentProcessId()
  removeDir(result)
  createDir(result)

block isInsideGitWorkTreeOk:
  let path = tempDir()
  doAssert not isInsideGitWorkTree(path)
  gitInit(path)
  doAssert isInsideGitWorkTree(path)
  removeDir(path)

block gitInitSuccess:
  let path = tempDir()
  doAssert not dirExists(path / ".git")
  gitInit(path)
  doAssert dirExists(path / ".git")
  removeDir(path)

block gitInitAlreadyInGit:
  let path = tempDir()
  doAssert not dirExists(path / ".git")
  gitInit(path)
  doAssert dirExists(path / ".git")
  let sub = path / "subproject"
  createDir(sub)
  doAssert not dirExists(sub / ".git")
  gitInit(sub)
  doAssert not dirExists(sub / ".git")
  removeDir(path)

block excludeBuildDir:
  # a/gleam.toml, a/build/f.gleam (not a Gleam file: a project's build
  # folder), b/build/f.gleam (a Gleam file)
  let path = tempDir()
  fs.write(path / "a/gleam.toml", "")
  fs.write(path / "a/build/f.gleam", "")
  let gleamFile = path / "b/build/f.gleam"
  fs.write(gleamFile, "")
  doAssert gleamFiles(path) == @[gleamFile], $gleamFiles(path)
  removeDir(path)

block erlangFilesIncludeGitignoredFiles:
  let path = tempDir()
  let included = [".hidden.erl", "abc.erl", "abc.hrl", "build/include/abc.erl",
                  "build/include/abc.hrl", "ignored.erl", "ignored.hrl"]
  let excluded = [".gitignore", "abc.gleam", "abc.js", "build/abc.gleam", "build/abc.js"]
  for file in @included & @excluded:
    fs.write(path / file, if file == ".gitignore": "build/\nignored.*" else: "")
  var chosen = erlangFiles(path)
  chosen.sort()
  var expected: seq[string]
  for file in included: expected.add path / file
  doAssert chosen == expected, $chosen
  removeDir(path)

block isGleamPathTest:
  doAssert isGleamPath("/some-prefix/a.gleam", "/some-prefix/")
  doAssert isGleamPath("/some-prefix/one_two/a.gleam", "/some-prefix/")
  doAssert isGleamPath("/some-prefix/one_two/a123.gleam", "/some-prefix/")
  doAssert isGleamPath("/some-prefix/one_2/a123.gleam", "/some-prefix/")

block extractDistroIdTest:
  doAssert extractDistroId("""
PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
NAME="Debian GNU/Linux"
VERSION_ID="12"
VERSION="12 (bookworm)"
VERSION_CODENAME=bookworm
ID=debian
HOME_URL="https://www.debian.org/"
""") == "debian"
  doAssert extractDistroId("""
VERSION_CODENAME=jammy
ID=ubuntu
ID_LIKE=debian
HOME_URL="https://www.ubuntu.com/"
""") == "ubuntu"
  doAssert extractDistroId("") == ""
  doAssert extractDistroId("\n") == ""
  doAssert extractDistroId("ID=") == ""
  doAssert extractDistroId("ID= ") == " "
  doAssert extractDistroId("ID= space test ") == " space test "
  doAssert extractDistroId("id=ubuntu") == ""
  doAssert extractDistroId("NAME=\"Debian\"\nID=debian") == "debian"
  doAssert extractDistroId("\n\nNAME=\n\n\nID=test123\n") == "test123"
  doAssert extractDistroId("\nID=\"id first\"\nID=another_id") == "id first"

block hardlinkDirCopiesFilesAndDirectories:
  let base = tempDir()
  let src = base / "src"
  let dest = base / "dest"
  createDir(src / "sub")
  fs.write(src / "a.txt", "hello")
  fs.write(src / "sub" / "b.txt", "world")
  createDir(dest)
  hardlinkDir(src, dest)
  doAssert readFile(dest / "a.txt") == "hello"
  doAssert readFile(dest / "sub" / "b.txt") == "world"
  removeDir(base)

block hardlinkDirEmptySourceCreatesEmptyDest:
  let base = tempDir()
  createDir(base / "src")
  createDir(base / "dest")
  hardlinkDir(base / "src", base / "dest")
  doAssert dirExists(base / "dest")
  var count = 0
  for _ in walkDir(base / "dest"): inc count
  doAssert count == 0
  removeDir(base)

block hardlinkDirSkipsSymlinks:
  let base = tempDir()
  let src = base / "src"
  let dest = base / "dest"
  let outside = base / "outside"
  createDir(src)
  createDir(dest)
  createDir(outside)
  fs.write(src / "real.txt", "kept")
  fs.write(outside / "secret.txt", "stolen")
  createSymlink(outside, src / "escape")
  hardlinkDir(src, dest)
  doAssert fileExists(dest / "real.txt")
  doAssert not dirExists(dest / "escape") and not fileExists(dest / "escape")
  removeDir(base)

block createTarArchiveSetsProperPermissions:
  let compressed = createTarArchive(@[
    OutputFile(content: Content(kind: ckText, vText: "Hello"), path: "./wibble.txt"),
    OutputFile(content: Content(kind: ckBinary, vBinary: @[11'u8, 6, 7]), path: "./wobble.bin")])
  let archive = gunzip(compressed)
  # Walk the entries: a 512-byte header (name, then the mode in octal at
  # 100..107), then the data padded to 512 bytes.
  var offset = 0
  var names: seq[string]
  while offset + 512 <= archive.len and archive[offset] != 0:
    var name, mode, size: string
    for i in 0 ..< 100:
      if archive[offset + i] == 0: break
      name.add char(archive[offset + i])
    for i in 100 ..< 107: mode.add char(archive[offset + i])
    for i in 124 ..< 135: size.add char(archive[offset + i])
    doAssert parseOctInt(mode.strip(chars = {'\0', ' '})) == 0o600,
      "entry " & name & " has unexpected mode"
    names.add name
    offset += 512 + (parseOctInt(size.strip(chars = {'\0', ' '})) + 511) div 512 * 512
  doAssert names == @["wibble.txt", "wobble.bin"], $names

echo "cli fs: 11 tests passed"
