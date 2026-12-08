## port-part-of: compiler-core/src/io/memory.rs
## (its tests)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/io/memory.rs.

## The in-memory file system, with upstream's tests of it, and the paths.
import std/[algorithm, options, sets, unittest]
import ../src/gleam_in_nim/io
import ../src/gleam_in_nim/io/memory

suite "io/memory.rs":
  test "empty in memory fs has root":
    let imfs = newInMemoryFileSystem()
    check imfs.exists("/")

  test "compile beam names modules":
    let imfs = newInMemoryFileSystem()
    let modules = toHashSet(["app/login/user.ex", "wibble.ex", "nested/thing.erl"])
    imfs.compileBeam("/out", "/lib", modules, sdNull)
    check imfs.exists("/out/ebin/Elixir.App.Login.User.beam")
    check imfs.exists("/out/ebin/Elixir.Wibble.beam")
    check imfs.exists("/out/ebin/thing.beam")

  test "cannot remove root from in memory fs":
    let imfs = newInMemoryFileSystem()
    imfs.write("/a/b/c.txt", "a")
    imfs.deleteDirectory("/")
    check not imfs.exists("/a/b/c.txt")
    check imfs.exists("/")

  test "files":
    let imfs = newInMemoryFileSystem()
    imfs.write("/a/b/c.txt", "a")
    imfs.write("/d/e.txt", "a")
    check imfs.files.sorted == @["/a/b/c.txt", "/d/e.txt"]

  test "in memory dir walking":
    let imfs = newInMemoryFileSystem()
    for path in ["/a/b/a.txt", "/a/b/b.txt", "/a/b/c.txt", "/b/d.txt", "/a/c/e.txt",
        "/a/c/d/f.txt", "/a/g.txt", "/h.txt"]:
      imfs.write(path, "a")
    imfs.mkdir("/a/e")
    var walked: seq[string]
    for path in newDirWalker("/a/").intoFileIter(imfs): walked.add path
    check walked.sorted == @["/a/b/a.txt", "/a/b/b.txt", "/a/b/c.txt", "/a/c/d/f.txt",
      "/a/c/e.txt", "/a/g.txt"]

suite "io: paths as camino has them":
  test "parent and ancestors":
    check "/a/b".parent == some("/a")
    check "/a".parent == some("/")
    check "/".parent == none(string)
    check "a".parent == some("")
    check "a/b".ancestors == @["a/b", "a", ""]
  test "extension, stem, with_extension":
    check "a/b.tar.gz".extension == some("gz")
    check ".hidden".extension == none(string)
    check "a/b.gleam".fileStem == some("b")
    check "a/b.gleam".withExtension("mjs") == "a/b.mjs"
  test "a file that is missing":
    let imfs = newInMemoryFileSystem()
    expect FileIoFailure:
      discard imfs.read("/nothing")
