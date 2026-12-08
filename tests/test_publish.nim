## port-part-of: compiler-cli/src/publish.rs
## (its tests: `release_metadata_as_erlang`, `prevent_publish_*`, `exported_project_files_test`, `add_to_tar_*`, `find_*git_repo_root*`)
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
#
# Upstream's tests of publish.rs. The whole tarball is compared with the
# reference's by tools/hextarballcheck.nim.
import std/[algorithm, options, os, sequtils, strutils, tables, unittest]
import ../src/gleam_in_nim/[config, error, http_uri, paths, requirement, tar, tar_builder]
import ../src/gleam_in_nim/hexpm/version
import ../src/gleam_in_nim/cli/[fs, publish]

proc uri(s: string): Uri = parseUri(s).value

template inTempDir(body: untyped) =
  let tmp {.inject.} = getTempDir() / "gleam_in_nim_publish_" & $getCurrentProcessId()
  removeDir(tmp)
  createDir(tmp)
  try:
    body
  finally:
    removeDir(tmp)

suite "publish":
  test "release_metadata_as_erlang":
    let meta = ReleaseMetadata(
      name: "myapp",
      version: Version.parse("1.2.3").value,
      description: "description goes here 🌈",
      sourceFiles: @["gleam.toml", "src/thingy.gleam", "src/whatever.gleam"],
      generatedFiles: @[("src/myapp.app", ""), ("src/thingy.erl", ""), ("src/whatever.erl", "")],
      licenses: @[SpdxLicense(licence: "MIT"), SpdxLicense(licence: "MPL-2.0")],
      links: @[("homepage", uri("https://gleam.run")),
               ("github", uri("https://github.com/lpil/myapp"))],
      requirements: @[
        ReleaseRequirement(name: "wibble", otpApp: "wibble", requirement: "~> 1.2.3 or >= 5.0.0"),
        ReleaseRequirement(name: "wobble", otpApp: "wobble", requirement: "~> 1.2"),
        ReleaseRequirement(name: "weeble_erl", otpApp: "weeble", requirement: "~> 1.2")],
      buildTools: @["gleam", "rebar3"])
    check meta.asErlang == """{<<"name">>, <<"myapp"/utf8>>}.
{<<"app">>, <<"myapp"/utf8>>}.
{<<"version">>, <<"1.2.3"/utf8>>}.
{<<"description">>, <<"description goes here 🌈"/utf8>>}.
{<<"licenses">>, [<<"MIT"/utf8>>, <<"MPL-2.0"/utf8>>]}.
{<<"build_tools">>, [<<"gleam"/utf8>>, <<"rebar3"/utf8>>]}.
{<<"links">>, [
  {<<"homepage"/utf8>>, <<"https://gleam.run/"/utf8>>},
  {<<"github"/utf8>>, <<"https://github.com/lpil/myapp"/utf8>>}
]}.
{<<"requirements">>, [
  {<<"wibble"/utf8>>, [
  {<<"app">>, <<"wibble"/utf8>>},
    {<<"optional">>, false},
    {<<"requirement">>, <<"~> 1.2.3 or >= 5.0.0"/utf8>>}
  ]},
  {<<"wobble"/utf8>>, [
  {<<"app">>, <<"wobble"/utf8>>},
    {<<"optional">>, false},
    {<<"requirement">>, <<"~> 1.2"/utf8>>}
  ]},
  {<<"weeble_erl"/utf8>>, [
  {<<"app">>, <<"weeble"/utf8>>},
    {<<"optional">>, false},
    {<<"requirement">>, <<"~> 1.2"/utf8>>}
  ]}
]}.
{<<"files">>, [
  <<"gleam.toml"/utf8>>,
  <<"src/myapp.app"/utf8>>,
  <<"src/thingy.erl"/utf8>>,
  <<"src/thingy.gleam"/utf8>>,
  <<"src/whatever.erl"/utf8>>,
  <<"src/whatever.gleam"/utf8>>
]}.
"""

  proc refusedDependency(requirement: Requirement): Option[string] =
    var config = defaultPackageConfig()
    config.dependencies["provided"] = requirement
    try:
      discard metadataConfig(config, initTable[string, string](), @[], @[])
    except CompileFailure as e:
      if e.error.kind == ekPublishNonHexDependencies:
        return some(e.error.vPublishNonHexDependencies)
    none(string)

  test "prevent_publish_local_dependency":
    check refusedDependency(Requirement(kind: rkPath,
      vPath: RequirementPath(path: "./path/to/package"))) == some("provided")

  test "prevent_publish_git_dependency":
    check refusedDependency(Requirement(kind: rkGit,
      vGit: RequirementGit(git: "https://github.com/gleam-lang/gleam.git", `ref`: "da6e917"))) ==
      some("provided")

  test "exported_project_files_test":
    inTempDir:
      let path = tmp / "my_project"
      let exported = @["LICENCE", "LICENCE.md", "LICENCE.txt", "LICENSE", "LICENSE.md",
        "LICENSE.txt", "NOTICE", "NOTICE.md", "NOTICE.txt", "README", "README.md", "README.txt",
        "gleam.toml", "priv/ignored", "priv/wibble", "priv/wobble.js",
        "src/.hidden/hidden_ffi.erl", "src/.hidden/hidden_ffi.mjs", "src/.hidden_ffi.erl",
        "src/.hidden_ffi.mjs", "src/exported.gleam", "src/exported_ffi.erl",
        "src/exported_ffi.ex", "src/exported_ffi.hrl", "src/exported_ffi.js",
        "src/exported_ffi.mjs", "src/exported_ffi.ts", "src/ignored.gleam",
        "src/ignored_ffi.erl", "src/ignored_ffi.mjs", "src/nested/exported.gleam",
        "src/nested/exported_ffi.erl", "src/nested/exported_ffi.ex",
        "src/nested/exported_ffi.hrl", "src/nested/exported_ffi.js",
        "src/nested/exported_ffi.mjs", "src/nested/exported_ffi.ts",
        "src/nested/ignored.gleam", "src/nested/ignored_ffi.erl", "src/nested/ignored_ffi.mjs"]
      var unexported = @[".git/", ".github/workflows/test.yml", ".gitignore", "build/",
        "ignored.txt", "src/.hidden/hidden.gleam", "src/.hidden.gleam", "src/also-ignored.gleam",
        "unrelated-file.txt"]
      for dir in ["test", "dev"]:
        for file in ["exported_test_ffi.erl", "exported_test_ffi.ex", "exported_test_ffi.hrl",
                     "exported_test_ffi.js", "exported_test_ffi.mjs", "exported_test_ffi.ts",
                     "ignored_test.gleam", "ignored_test_ffi.erl", "ignored_test_ffi.mjs"]:
          unexported.add dir & "/" & file
          unexported.add dir & "/nested/" & file
        unexported.add dir & "/nested/exported_test.gleam"
        unexported.add dir & "/nested/ignored.gleam"
      unexported.add "test/exported_test.gleam"
      for file in exported & unexported:
        if file.endsWith('/'):
          createDir(path / file)
          continue
        createDir(parentDir(path / file))
        writeFile(path / file, if file == ".gitignore": "ignored*\nsrc/also-ignored.gleam" else: "")
      check projectFiles(path).sorted == exported.mapIt(path / it)

  test "add_to_tar_symlink_rejection_test":
    inTempDir:
      let root = expandFilename(tmp) / "package"
      createDir(root)
      let paths = newProjectPaths(root)
      var output: seq[byte]
      let tarball = newBuilder(proc (data: openArray[byte]) = output.add data)
      let outside = expandFilename(tmp) / "outside.txt"
      writeFile(outside, "Hello")
      var refused = ""
      try:
        tarball.addToTarFromFileSystem(paths, outside)
      except CompileFailure as e:
        if e.error.kind == ekTarPathOutsideOfProjectRoot:
          refused = e.error.vTarPathOutsideOfProjectRoot
      check refused == outside

  test "add_to_tar_accepts_file_inside_project_test":
    inTempDir:
      let root = tmp / "package"
      createDir(root / "src")
      let paths = newProjectPaths(root)
      let source = root / "src" / "package.gleam"
      writeFile(source, "pub fn main() { 1 }")
      var output: seq[byte]
      var tarball = newBuilder(proc (data: openArray[byte]) = output.add data)
      tarball.addToTarFromFileSystem(paths, source)
      tarball.finish()
      var entries: seq[(string, string)]
      let archive = newArchive(output)
      while true:
        let entry = archive.next
        if entry.isNone: break
        let bytes = entry.get.readAll
        entries.add (entry.get.path, cast[string](bytes))
      check entries == @[("src/package.gleam", "pub fn main() { 1 }")]

  test "find_git_repo_root_at_same_level":
    inTempDir:
      let path = tmp / "my_project"
      createDir(path / ".git")
      check getGitRepositoryRoot(path).get.endsWith("my_project")

  test "find_missing_git_repo_root_at_same_level":
    inTempDir:
      check getGitRepositoryRoot(tmp / "my_project").isNone

  test "find_git_repo_root_at_lower_level":
    inTempDir:
      let path = tmp / "my_project"
      createDir(path / ".git")
      let current = path / "subdirectory" / "another_subdirectory"
      createDir(current)
      check getGitRepositoryRoot(current).get.endsWith("my_project")

  test "find_missing_git_repo_root_at_lower_level":
    inTempDir:
      let current = tmp / "my_project" / "subdirectory" / "another_subdirectory"
      createDir(current)
      check getGitRepositoryRoot(current).isNone
