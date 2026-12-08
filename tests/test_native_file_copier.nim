## port-of: compiler-core/src/build/native_file_copier/tests.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
#
# The tests of the native file copier (Gleam v1.19.2), translated one for
# one by tools/copiertests.py from the Rust file: every test writes files to an in-memory
# file system, runs the copier with root `/` and output `/out`, and checks
# what it returned and what the file system holds after.
import std/[sets, tables, times, unittest]
import ../src/gleam_in_nim/[error, io]
import ../src/gleam_in_nim/io/memory
import ../src/gleam_in_nim/build/native_file_copier

proc expected(pairs: seq[(string, string)]): Table[string, Content] =
  for (path, text) in pairs:
    result[path] = Content(kind: ckText, vText: text)

suite "native file copier":
  test "javascript_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.js", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.js", "1"), ("/out/wibble.js", "1")])

  test "javascript_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.js", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.js", "1"), ("/out/wibble.js", "1")])

  test "javascript_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.js", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.js", "1"), ("/out/wibble.js", "1")])

  test "mjavascript_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.mjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.mjs", "1"), ("/out/wibble.mjs", "1")])

  test "mjavascript_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.mjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.mjs", "1"), ("/out/wibble.mjs", "1")])

  test "mjavascript_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.mjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.mjs", "1"), ("/out/wibble.mjs", "1")])

  test "cjavascript_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.cjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.cjs", "1"), ("/out/wibble.cjs", "1")])

  test "cjavascript_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.cjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.cjs", "1"), ("/out/wibble.cjs", "1")])

  test "cjavascript_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.cjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.cjs", "1"), ("/out/wibble.cjs", "1")])

  test "javascriptx_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.jsx", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.jsx", "1"), ("/out/wibble.jsx", "1")])

  test "javascriptx_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.jsx", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.jsx", "1"), ("/out/wibble.jsx", "1")])

  test "javascriptx_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.jsx", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.jsx", "1"), ("/out/wibble.jsx", "1")])

  test "typescript_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.ts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.ts", "1"), ("/out/wibble.ts", "1")])

  test "typescript_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.ts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.ts", "1"), ("/out/wibble.ts", "1")])

  test "typescript_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.ts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.ts", "1"), ("/out/wibble.ts", "1")])

  test "mtypescript_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.mts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.mts", "1"), ("/out/wibble.mts", "1")])

  test "mtypescript_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.mts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.mts", "1"), ("/out/wibble.mts", "1")])

  test "mtypescript_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.mts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.mts", "1"), ("/out/wibble.mts", "1")])

  test "ctypescript_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.cts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.cts", "1"), ("/out/wibble.cts", "1")])

  test "ctypescript_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.cts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.cts", "1"), ("/out/wibble.cts", "1")])

  test "ctypescript_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.cts", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.cts", "1"), ("/out/wibble.cts", "1")])

  test "typescriptx_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.tsx", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.tsx", "1"), ("/out/wibble.tsx", "1")])

  test "typescriptx_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.tsx", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.tsx", "1"), ("/out/wibble.tsx", "1")])

  test "typescriptx_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.tsx", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.tsx", "1"), ("/out/wibble.tsx", "1")])

  test "all_javascript_files_are_copied_from_src_subfolders":
    let fs = newInMemoryFileSystem()
    fs.write("/src/abc/def/wibble.mjs", "1")
    fs.write("/src/abc/ghi/wibble.js", "2")
    fs.write("/src/abc/jkl/wibble.cjs", "3")
    fs.write("/src/abc/jkl/wibble.jsx", "4")
    fs.write("/src/def/wobble.ts", "5")
    fs.write("/src/def/wobble.mts", "6")
    fs.write("/src/def/wobble.cts", "7")
    fs.write("/src/def/wobble.tsx", "8")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/abc/def/wibble.mjs", "1"), ("/out/abc/def/wibble.mjs", "1"), ("/src/abc/ghi/wibble.js", "2"), ("/out/abc/ghi/wibble.js", "2"), ("/src/abc/jkl/wibble.cjs", "3"), ("/out/abc/jkl/wibble.cjs", "3"), ("/src/abc/jkl/wibble.jsx", "4"), ("/out/abc/jkl/wibble.jsx", "4"), ("/src/def/wobble.ts", "5"), ("/out/def/wobble.ts", "5"), ("/src/def/wobble.mts", "6"), ("/out/def/wobble.mts", "6"), ("/src/def/wobble.cts", "7"), ("/out/def/wobble.cts", "7"), ("/src/def/wobble.tsx", "8"), ("/out/def/wobble.tsx", "8")])

  test "all_javascript_files_are_copied_from_test_subfolders":
    let fs = newInMemoryFileSystem()
    fs.write("/test/abc/def/wibble.mjs", "1")
    fs.write("/test/abc/ghi/wibble.js", "2")
    fs.write("/test/abc/jkl/wibble.cjs", "3")
    fs.write("/test/abc/jkl/wibble.jsx", "4")
    fs.write("/test/def/wobble.ts", "5")
    fs.write("/test/def/wobble.mts", "6")
    fs.write("/test/def/wobble.cts", "7")
    fs.write("/test/def/wobble.tsx", "8")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/abc/def/wibble.mjs", "1"), ("/out/abc/def/wibble.mjs", "1"), ("/test/abc/ghi/wibble.js", "2"), ("/out/abc/ghi/wibble.js", "2"), ("/test/abc/jkl/wibble.cjs", "3"), ("/out/abc/jkl/wibble.cjs", "3"), ("/test/abc/jkl/wibble.jsx", "4"), ("/out/abc/jkl/wibble.jsx", "4"), ("/test/def/wobble.ts", "5"), ("/out/def/wobble.ts", "5"), ("/test/def/wobble.mts", "6"), ("/out/def/wobble.mts", "6"), ("/test/def/wobble.cts", "7"), ("/out/def/wobble.cts", "7"), ("/test/def/wobble.tsx", "8"), ("/out/def/wobble.tsx", "8")])

  test "all_javascript_files_are_copied_from_dev_subfolders":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/abc/def/wibble.mjs", "1")
    fs.write("/dev/abc/ghi/wibble.js", "2")
    fs.write("/dev/abc/jkl/wibble.cjs", "3")
    fs.write("/dev/def/wobble.ts", "4")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/abc/def/wibble.mjs", "1"), ("/out/abc/def/wibble.mjs", "1"), ("/dev/abc/ghi/wibble.js", "2"), ("/out/abc/ghi/wibble.js", "2"), ("/dev/abc/jkl/wibble.cjs", "3"), ("/out/abc/jkl/wibble.cjs", "3"), ("/dev/def/wobble.ts", "4"), ("/out/def/wobble.ts", "4")])

  test "erlang_header_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.hrl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.hrl", "1"), ("/out/wibble.hrl", "1")])

  test "erlang_header_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.hrl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/test/wibble.hrl", "1"), ("/out/wibble.hrl", "1")])

  test "erlang_header_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.hrl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/dev/wibble.hrl", "1"), ("/out/wibble.hrl", "1")])

  test "erlang_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile == @["wibble.erl"]
    check fs.intoContents == expected(@[("/src/wibble.erl", "1"), ("/out/wibble.erl", "1")])

  test "erlang_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile == @["wibble.erl"]
    check fs.intoContents == expected(@[("/test/wibble.erl", "1"), ("/out/wibble.erl", "1")])

  test "erlang_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile == @["wibble.erl"]
    check fs.intoContents == expected(@[("/dev/wibble.erl", "1"), ("/out/wibble.erl", "1")])

  test "elixir_files_are_copied_from_src":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.ex", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check copied.anyElixir
    check copied.toCompile == @["wibble.ex"]
    check fs.intoContents == expected(@[("/src/wibble.ex", "1"), ("/out/wibble.ex", "1")])

  test "elixir_files_are_copied_from_test":
    let fs = newInMemoryFileSystem()
    fs.write("/test/wibble.ex", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check copied.anyElixir
    check copied.toCompile == @["wibble.ex"]
    check fs.intoContents == expected(@[("/test/wibble.ex", "1"), ("/out/wibble.ex", "1")])

  test "elixir_files_are_copied_from_dev":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/wibble.ex", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check copied.anyElixir
    check copied.toCompile == @["wibble.ex"]
    check fs.intoContents == expected(@[("/dev/wibble.ex", "1"), ("/out/wibble.ex", "1")])

  test "all_erlang_files_are_copied_from_src_subfolders":
    let fs = newInMemoryFileSystem()
    fs.write("/src/abc/def/wibble.erl", "1")
    fs.write("/src/abc/ghi/wibble_header.hrl", "2")
    fs.write("/src/def/wobble.ex", "3")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check copied.anyElixir
    check copied.toCompile == @["abc/def/wibble.erl", "def/wobble.ex"]
    check fs.intoContents == expected(@[("/src/abc/def/wibble.erl", "1"), ("/out/abc/def/wibble.erl", "1"), ("/src/abc/ghi/wibble_header.hrl", "2"), ("/out/abc/ghi/wibble_header.hrl", "2"), ("/src/def/wobble.ex", "3"), ("/out/def/wobble.ex", "3")])

  test "all_erlang_files_are_copied_from_test_subfolders":
    let fs = newInMemoryFileSystem()
    fs.write("/test/abc/def/wibble.erl", "1")
    fs.write("/test/abc/ghi/wibble_header.hrl", "2")
    fs.write("/test/def/wobble.ex", "3")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check copied.anyElixir
    check copied.toCompile == @["abc/def/wibble.erl", "def/wobble.ex"]
    check fs.intoContents == expected(@[("/test/abc/def/wibble.erl", "1"), ("/out/abc/def/wibble.erl", "1"), ("/test/abc/ghi/wibble_header.hrl", "2"), ("/out/abc/ghi/wibble_header.hrl", "2"), ("/test/def/wobble.ex", "3"), ("/out/def/wobble.ex", "3")])

  test "all_erlang_files_are_copied_from_dev_subfolders":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/abc/def/wibble.erl", "1")
    fs.write("/dev/abc/ghi/wibble_header.hrl", "2")
    fs.write("/dev/def/wobble.ex", "3")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check copied.anyElixir
    check copied.toCompile == @["abc/def/wibble.erl", "def/wobble.ex"]
    check fs.intoContents == expected(@[("/dev/abc/def/wibble.erl", "1"), ("/out/abc/def/wibble.erl", "1"), ("/dev/abc/ghi/wibble_header.hrl", "2"), ("/out/abc/ghi/wibble_header.hrl", "2"), ("/dev/def/wobble.ex", "3"), ("/out/def/wobble.ex", "3")])

  test "other_files_are_ignored":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.cpp", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.cpp", "1")])

  test "files_do_not_get_copied_if_there_already_is_a_new_version":
    let fs = newInMemoryFileSystem()
    let outPath = "/out/wibble.mjs"
    let src = "/src/wibble.mjs"
    fs.write(outPath, "in-out")
    fs.write(src, "in-src")
    fs.setModificationTime(outPath, fromUnix(1))
    fs.setModificationTime(src, fromUnix(0))
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.mjs", "in-src"), ("/out/wibble.mjs", "in-out")])

  test "files_get_copied_if_the_previously_copied_version_is_older":
    let fs = newInMemoryFileSystem()
    let outPath = "/out/wibble.mjs"
    let src = "/src/wibble.mjs"
    fs.write(outPath, "in-out")
    fs.write(src, "in-src")
    fs.setModificationTime(outPath, fromUnix(0))
    fs.setModificationTime(src, fromUnix(1))
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    let copied = copier.run()
    check not copied.anyElixir
    check copied.toCompile.len == 0
    check fs.intoContents == expected(@[("/src/wibble.mjs", "in-src"), ("/out/wibble.mjs", "in-src")])

  test "duplicate_native_files_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.mjs", "1")
    fs.write("/test/wibble.mjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "conflicting_erlang_modules_in_src_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/src/a/b/c/wibble.erl", "1")
    fs.write("/src/e/f/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "conflicting_erlang_modules_in_src_and_test_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/src/a/b/c/wibble.erl", "1")
    fs.write("/test/e/f/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "conflicting_erlang_modules_in_src_and_dev_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/src/a/b/c/wibble.erl", "1")
    fs.write("/dev/e/f/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "conflicting_erlang_modules_in_dev_and_test_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/dev/a/b/c/wibble.erl", "1")
    fs.write("/test/e/f/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "conflicting_gleam_and_javascript_modules_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.gleam", "1")
    fs.write("/src/wibble.mjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "differently_nested_gleam_and_javascript_modules_with_same_name_are_ok":
    let fs = newInMemoryFileSystem()
    fs.write("/src/a/b/c/wibble.gleam", "1")
    fs.write("/src/d/e/wibble.mjs", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    discard copier.run()

  test "conflicting_gleam_and_erlang_modules_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.gleam", "1")
    fs.write("/src/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "conflicting_nested_gleam_and_erlang_modules_result_in_an_error":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble/wobble.gleam", "1")
    fs.write("/src/wibble@wobble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    expect CompileFailure:
      discard copier.run()

  test "conflicting_nested_gleam_file_does_not_conflict_with_root_erlang_file":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble/wobble.gleam", "1")
    fs.write("/src/wobble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", true, initHashSet[string]())
    discard copier.run()

  test "conflicting_gleam_and_erlang_modules_produce_no_error_in_dependency":
    let fs = newInMemoryFileSystem()
    fs.write("/src/wibble.gleam", "1")
    fs.write("/src/wibble.erl", "1")
    var copier = newNativeFileCopier(fs, "/", "/out", false, initHashSet[string]())
    discard copier.run()
