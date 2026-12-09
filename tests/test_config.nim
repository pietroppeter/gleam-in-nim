## port-of: compiler-core/src/config.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
#
# The tests of compiler-core/src/config.rs (Gleam v1.19.2) that read gleam.toml, translated;
# their snapshots are upstream's, copied unchanged to tests/golden/config/snapshots/. The
# `locked_*` tests are in tests/test_manifest_writing.nim, with `locked`.
# Then the reference's answers for every document of
# tests/golden/config/config_cases.txt (tests/differential/config/run.sh).
import std/[json, options, os, strutils, unittest]
import ../src/gleam_in_nim/[config, error, globset, rust_debug, toml]
import ../src/gleam_in_nim/config/read
import ../src/gleam_in_nim/hexpm/version
import ../tools/snapshots
import differential/config/driver

const golden = currentSourcePath().parentDir / "golden" / "config"

proc snapshot(name: string): string =
  ## Insta compares without the trailing newlines.
  parseSnap(readFile(golden / "snapshots" / "gleam_core__config__" & name & ".snap")).section("").strip(leading = false)

proc deserialiseError(input: string): string =
  ## `deserialise_config("gleam.toml", input).expect_err(..).pretty_string()`
  try:
    discard deserialiseConfig("gleam.toml", input)
    checkpoint "no error"
    fail()
  except CompileFailure as failure:
    result = failure.error.prettyString.strip(leading = false)

proc errorOf(input: string): string =
  let r = parsePackageConfig(input)
  check not r.isOk
  if r.isOk: "" else: strip($r.error, leading = false)

proc config(input: string): PackageConfig =
  let r = parsePackageConfig(input)
  check r.isOk
  if r.isOk: r.value else: defaultPackageConfig()

proc docsPage(field: string): string =
  "\nname = \"one_two\"\n\n[documentation]\npages = [" & field & "]\n"

suite "config: upstream's tests":
  test "deny_extra_deps_properties":
    let e = deserialiseError("\nname = \"wibble\"\nversion = \"1.0.0\"\n\n[dependencies]\n" &
      "aide_generator = { git = \"git@github.com:crowdhailer/aide.git\", ref = \"f559c5bc\", extra = \"idk what this is\" }\n")
    check e == snapshot("deny_extra_deps_properties")
  test "invalid_dependency_name":
    let e = deserialiseError("\nname = \"wibble\"\nversion = \"1.0.0\"\n\n[dependencies]\nHello = \"> 1.0.0\"\n")
    check e == snapshot("invalid_dependency_name")
  test "invalid_dev_dependency_name":
    let e = deserialiseError("\nname = \"wibble\"\nversion = \"1.0.0\"\n\n[dev_dependencies]\n\"yes.\" = \"> 1.0.0\"\n")
    check e == snapshot("invalid_dev_dependency_name")

  test "default_internal_modules":
    var c = defaultPackageConfig()
    c.name = "my_package"
    c.internalModules = none(seq[Glob])
    check c.isInternalModule("my_package/internal")
    check c.isInternalModule("my_package/internal/wibble")
    check c.isInternalModule("my_package/internal/wibble/wobble")
    check not c.isInternalModule("my_package/internallll")
    check not c.isInternalModule("my_package/other")
    check not c.isInternalModule("my_package/other/wibble")
    check not c.isInternalModule("other/internal")
  test "no_internal_modules":
    var c = defaultPackageConfig()
    c.name = "my_package"
    c.internalModules = some(newSeq[Glob]())
    for m in ["my_package/internal", "my_package/internal/wibble", "my_package/internal/wibble/wobble",
              "my_package/internallll", "my_package/other", "my_package/other/wibble", "other/internal"]:
      check not c.isInternalModule(m)

  proc hiding(globs: varargs[string]): PackageConfig =
    result = defaultPackageConfig()
    var gs: seq[Glob]
    for g in globs: gs.add newGlob(g).value
    result.internalModules = some(gs)

  test "hidden_a_directory_from_docs":
    let c = hiding("package/internal/*")
    check not c.isInternalModule("package/internal")
    check c.isInternalModule("package/internal/module")
  test "hidden_two_directories_from_docs":
    let c = hiding("package/internal1/*", "package/internal2/*")
    check not c.isInternalModule("package/internal1")
    check c.isInternalModule("package/internal1/module")
    check not c.isInternalModule("package/internal2")
    check c.isInternalModule("package/internal2/module")
  test "hidden_a_directory_and_a_file_from_docs":
    let c = hiding("package/internal1/*", "package/module")
    check not c.isInternalModule("package/internal1")
    check c.isInternalModule("package/internal1/module")
    check c.isInternalModule("package/module")
    check not c.isInternalModule("package/module/inner")
  test "hidden_a_file_in_all_directories_from_docs":
    let c = hiding("package/*/module1")
    check c.isInternalModule("package/internal1/module1")
    check c.isInternalModule("package/internal2/module1")
    check not c.isInternalModule("package/internal2/module2")
    check not c.isInternalModule("package/module")

  test "name_with_dash":
    check errorOf("\nname = \"one-two\"\n") == snapshot("name_with_dash")
  test "name_with_number_start":
    check errorOf("\nname = \"1\"\n") == snapshot("name_with_number_start")
  test "docs_dot_dot_string_path":
    check errorOf(docsPage("""{ title = "My Page", path = "../secrets.txt", source = "./path/to/my-page.md" }""")) ==
      snapshot("docs_dot_dot_string_path")
  test "docs_prefix_dot_dot_string_path":
    check errorOf(docsPage("""{ title = "My Page", path = "something/../../secrets.txt", source = "./path/to/my-page.md" }""")) ==
      snapshot("docs_prefix_dot_dot_string_path")
  test "docs_dot_dot_path_buf":
    check errorOf(docsPage("""{ title = "My Page", path = "stuff.html", source = "../secrets.txt" }""")) ==
      snapshot("docs_dot_dot_path_buf")
  test "docs_prefix_dot_dot_path_buf":
    check errorOf(docsPage("""{ title = "My Page", path = "stuff.html", source = "something/../../secrets.txt" }""")) ==
      snapshot("docs_prefix_dot_dot_path_buf")
  test "docs_absolute_source":
    check errorOf(docsPage("""{ title = "My Page", path = "stuff.html", source = "/etc/passwd" }""")) ==
      snapshot("docs_absolute_source")

  proc exported(input: string): string =
    "--- GLEAM.TOML\n" & input & "\n\n--- EXPORTED JSON\n\n" & pretty(config(input).toJson)

  test "package_config_to_json":
    let input = "\nname = \"my_project\"\nversion = \"1.0.0\"\nlicences = [\"Apache-2.0\", \"MIT\"]\n" &
      "description = \"Pretty complex config\"\ntarget = \"erlang\"\n" &
      "repository = { type = \"github\", user = \"example\", repo = \"my_dep\" }\n" &
      "links = [{ title = \"Home page\", href = \"https://example.com\" }]\n" &
      "internal_modules = [\"my_app/internal\"]\ngleam = \">= 0.30.0\"\n\n[dependencies]\n" &
      "gleam_stdlib = \">= 0.18.0 and < 2.0.0\"\nmy_other_project = { path = \"../my_other_project\" }\n\n" &
      "[dev_dependencies]\ngleeunit = \">= 1.0.0 and < 2.0.0\"\n\n[documentation]\n" &
      "pages = [{ title = \"My Page\", path = \"my-page.html\", source = \"./path/to/my-page.md\" }]\n\n" &
      "[erlang]\napplication_start_module = \"my_app/application\"\nextra_applications = [\"inets\", \"ssl\"]\n\n" &
      "[javascript]\ntypescript_declarations = true\nsource_maps = true\nruntime = \"node\"\n\n" &
      "[javascript.deno]\nallow_all = false\nallow_ffi = true\nallow_env = [\"DATABASE_URL\"]\n" &
      "allow_net = [\"example.com:443\"]\nallow_read = [\"./database.sqlite\"]\n"
    check exported(input) == snapshot("package_config_to_json")
  test "barebones_package_config_to_json":
    check exported("\nname = \"my_project\"\nversion = \"1.0.0\"\n") ==
      snapshot("barebones_package_config_to_json")

  test "dev_deps_field_name":
    let hyphen = config("\nname = \"wibble\"\nversion = \"1.0.0\"\n\n[dev-dependencies]\nwibble = \">= 1.0.0 and < 2.0.0\"\n")
    let canonical = config("\nname = \"wibble\"\nversion = \"1.0.0\"\n\n[dev_dependencies]\nwibble = \">= 1.0.0 and < 2.0.0\"\n")
    check serdeJson(hyphen.toJson) == serdeJson(canonical.toJson)
  test "valid_licence_ref":
    let c = config("\nname = \"my_project\"\nversion = \"1.0.0\"\nlicences = [\"LicenseRef-my.valid-licence4\"]\n")
    check c.licences.len == 1 and c.licences[0].licence == "LicenseRef-my.valid-licence4"
  test "invalid_licence_ref":
    check errorOf("\nname = \"my_project\"\nversion = \"1.0.0\"\nlicences = [\"LicenseRef-my_invalid_licence\"]\n") ==
      snapshot("invalid_licence_ref")
  test "licence_typo":
    check errorOf("\nname = \"my_project\"\nversion = \"1.0.0\"\nlicences = [\"MIIT\"]\n") ==
      snapshot("licence_typo")

suite "config: the port's own":
  test "the compiler's version against the package's gleam range":
    check config("name = \"a\"\ngleam = \">= 1.0.0\"\n").checkGleamCompatibility.isNone
    let e = config("name = \"a\"\ngleam = \">= 2.0.0\"\n").checkGleamCompatibility
    check e.isSome and e.get.package == "a" and e.get.gleamVersion == CompilerVersion
  test "a tag, with the repository's prefix":
    let c = config("name = \"a\"\nrepository = { type = \"github\", user = \"u\", repo = \"r\", tag-prefix = \"a-\" }\n")
    check c.tagForVersion(Version.parse("1.2.3").value) == "a-v1.2.3"

suite "config: the reference's answers":
  test "every committed document reads to the reference's value or error":
    let cases = readFile(golden / "config_cases.txt").splitLines
    let expected = readFile(golden / "config_expected.txt").splitLines
    check cases.len == expected.len
    var failed = 0
    for i in 0 ..< cases.len:
      if cases[i].len == 0: continue
      if answerHex("config", cases[i]) != expected[i]:
        inc failed
        if failed <= 3: checkpoint "case " & $(i + 1) & ": " & parseHexStr(cases[i]).escape
    check failed == 0
