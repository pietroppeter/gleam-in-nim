## port-of: compiler-wasm/src/tests.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
#
# The tests of the compiler in the browser (Gleam v1.19.2), translated one by
# one. Upstream runs them with `wasm-bindgen-test`; here they run on the C
# backend with the other tests, and on the JavaScript backend with
# `nim js -d:nodejs -r tests/test_wasm.nim` (CI runs both).
import std/[options, strutils, unittest]
import ../src/gleam_in_nim/[format, wasm]

suite "compiler in the browser":
  setup:
    # Upstream keeps the projects in a thread local and runs each test in a
    # thread of its own, so every test starts with no project.
    deleteProject(0)

  test "format_source":
    let source = "// Keep this comment\npub fn main(){1}"
    var expected = ""
    check pretty(expected, source).isOk # with the CLI formatter API

    check expected == "// Keep this comment\npub fn main() {\n  1\n}\n"
    let formatted = formatSource(source)
    check formatted.isOk and formatted.value == expected

  test "format_source_invalid_source":
    check not formatSource("pub fn main(").isOk

  test "reset_filesystem":
    resetFilesystem(0)
    check readFileBytes(0, "hello") == none(seq[byte])
    writeFileBytes(0, "hello", [1'u8, 2, 3])
    check readFileBytes(0, "hello") == some(@[1'u8, 2, 3])
    resetFilesystem(0)
    check readFileBytes(0, "hello") == none(seq[byte])

  test "write_module":
    resetFilesystem(0)
    check readFileBytes(0, "/src/some/module.gleam") == none(seq[byte])
    writeModule(0, "some/module", "const x = 1")
    check readFileBytes(0, "/src/some/module.gleam") ==
      some(@[99'u8, 111, 110, 115, 116, 32, 120, 32, 61, 32, 49])
    resetFilesystem(0)
    check readFileBytes(0, "/src/some/module.gleam") == none(seq[byte])

  test "compile_package_bad_target":
    resetFilesystem(0)
    check not compilePackage(0, "ruby").isOk

  test "compile_package_empty":
    resetFilesystem(0)
    check compilePackage(0, "javascript").isOk

  test "compile_package_js":
    resetFilesystem(0)
    writeModule(0, "one/two", "pub const x = 1")
    writeModule(0, "up/down", "import one/two pub fn go() { two.x }")
    check compilePackage(0, "javascript").isOk

    check readCompiledJavascript(0, "one/two") == some("export const x = 1;\n")

    check readCompiledJavascript(0, "up/down") == some("""import * as $two from "../one/two.mjs";

export function go() {
  return $two.x;
}
""")

    # And now an error!
    writeModule(0, "up/down", "import one/two/three")
    check not compilePackage(0, "javascript").isOk

    # Let's fix that.
    writeModule(0, "up/down", "pub const y = 1")
    check compilePackage(0, "javascript").isOk
    check readCompiledJavascript(0, "up/down") == some("export const y = 1;\n")

  test "compile_package_js_unsupported_feature":
    resetFilesystem(0)
    writeModule(0, "one", """
fn wibble() { <<0:16-native>> }
pub fn main() { wibble() }
""")

    let result = compilePackage(0, "javascript")
    check not result.isOk
    check "The JavaScript target does not support" in result.error

  test "warnings":
    resetFilesystem(0)
    writeModule(0, "one", "const x = 1")
    check popWarning(0).isNone

    check compilePackage(0, "javascript").isOk
    check popWarning(0).isSome
    check popWarning(0).isNone
