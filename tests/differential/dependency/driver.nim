## The Nim side of the differential test of dependency resolution (run.sh):
## reads the universes src/main.rs reads, one JSON object per line, and
## answers the same lines: `ok name=version ...` (sorted by name), or `error`
## and the JSON string of the error as `gleam` prints it.
import std/[algorithm, json, options, strutils, tables]
import gleam_in_nim/[dependency, error]

proc remote(universe: JsonNode): PackageFetcher =
  var packages: Table[string, Package]
  for name, releases in universe["packages"]:
    var package = Package(name: name, repository: "hexpm")
    for release in releases:
      var requirements: Table[string, Dependency]
      for requirement in release["requirements"]:
        requirements[requirement[0].getStr] = Dependency(
          requirement: Range.new(requirement[1].getStr).value,
          optional: requirement[2].getBool)
      var r = Release(version: Version.parse(release["version"].getStr).value,
        requirements: requirements, outerChecksum: @[1'u8, 2, 3])
      if release["retired"].getBool:
        r.retirementStatus = some(RetirementStatus(reason: rrSecurity, message: "it's bad"))
      package.releases.add r
    packages[name] = package
  result = proc (package: string): Package {.closure, raises: [PackageFetchError].} =
    if package in packages:
      try: packages[package] except KeyError: raise notFoundError(package)
    else: raise notFoundError(package)

proc anyOrder(message: string): string =
  ## The same sort as src/main.rs gives upstream's list of conflicting
  ## packages, which comes out of a hash set.
  if "The conflicting packages are:" notin message: return message
  var lines = message.split('\n')
  var first = -1
  var last = -1
  for i, line in lines:
    if line.startsWith("- "):
      if first < 0: first = i
      last = i
  lines[first .. last] = lines[first .. last].sorted
  lines.join("\n")

proc answer(universe: JsonNode): string =
  var locked: Table[string, Version]
  for name, version in universe["locked"]:
    locked[name] = Version.parse(version.getStr).value
  var requirements: seq[(string, Range)]
  for requirement in universe["requirements"]:
    requirements.add (requirement[0].getStr, Range.new(requirement[1].getStr).value)
  let resolved = resolveVersions(remote(universe), initTable[string, Package](),
    universe["root"].getStr, requirements, locked)
  if resolved.ok:
    var versions: seq[string]
    for name, version in resolved.versions:
      versions.add name & "=" & $version
    "ok " & versions.sorted.join(" ")
  else:
    "error " & $(%anyOrder(prettyDependencyErrorString(resolved.error)))

for line in stdin.lines:
  echo answer(parseJson(line))
