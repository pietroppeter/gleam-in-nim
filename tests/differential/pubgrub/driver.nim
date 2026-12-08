## The Nim half of the differential test of pubgrub: reads the universes of
## generate.nim from stdin and prints what src/main.rs prints for the crate.

import std/[strutils, options, tables, sets, algorithm]
import gleam_in_nim/version_ranges
import gleam_in_nim/pubgrub/solver
import gleam_in_nim/pubgrub/provider

type
  R = Ranges[uint32]
  Provider = object
    ## The crate's OfflineDependencyProvider, with some versions unavailable.
    offline: OfflineDependencyProvider[string, uint32]
    unavailable: HashSet[(string, uint32)]

proc prioritize(self: Provider, p: string, r: R, s: PackageResolutionStatistics): OfflinePriority =
  self.offline.prioritize(p, r, s)

proc chooseVersion(self: Provider, p: string, r: R): Option[uint32] =
  self.offline.chooseVersion(p, r)

proc getDependencies(self: Provider, p: string, v: uint32): Dependencies[string, uint32, string] =
  if (p, v) in self.unavailable:
    return unavailable[string, uint32, string](p & "@" & $v & " is retired")
  self.offline.getDependencies(p, v)

proc bound(text: string): Bound[uint32] =
  case text[0]
  of 'u': unbounded[uint32]()
  of 'i': included(uint32(parseInt(text[1 .. ^1])))
  of 'e': excluded(uint32(parseInt(text[1 .. ^1])))
  else: raiseAssert "bad bound " & text

proc range(text: string): R =
  result = empty[uint32]()
  if text == "0": return
  for segment in text.split('|'):
    let parts = segment.split('-', 1)
    result = result.union(fromRangeBounds(bound(parts[0]), bound(parts[1])))

proc tree(t: DerivationTree[string, uint32, string], depth: int, output: var string) =
  let indent = "  ".repeat(depth)
  case t.kind
  of dtExternal:
    let kind = case t.vExternal.kind
      of exNotRoot: "not_root"
      of exNoVersions: "no_versions"
      of exFromDependencyOf: "from_dependency_of"
      of exCustom: "custom"
    output.add indent & kind & ": " & $t.vExternal & "\n"
  of dtDerived:
    var terms: seq[string]
    for p, term in t.vDerived.terms:
      terms.add p & " " & $term
    let shared = if t.vDerived.sharedId.isSome: "Some(" & $t.vDerived.sharedId.get & ")" else: "None"
    output.add indent & "derived " & shared & ": " & terms.join("; ") & "\n"
    tree(t.vDerived.cause1[], depth + 1, output)
    tree(t.vDerived.cause2[], depth + 1, output)

proc main() =
  var provider: Provider
  var root: (string, uint32)
  var output = ""
  for line in stdin.lines:
    let words = line.split(' ')
    case words[0]
    of "root":
      root = (words[1], uint32(parseInt(words[2])))
    of "end":
      let res = resolve[string, uint32, string, OfflinePriority, Provider](provider, root[0], root[1])
      if res.ok:
        var parts: seq[string]
        for (p, v) in res.solution:
          parts.add p & "=" & $v
        output.add "ok " & parts.join(" ") & "\n"
      else:
        case res.error.kind
        of peNoSolution:
          var t = res.error.vNoSolution
          output.add "no solution\n"
          tree(t, 1, output)
          var packages: seq[string]
          for p in t.packages: packages.add p
          packages.sort()
          output.add "packages " & packages.join(" ") & "\n"
          t.collapseNoVersions()
          output.add "collapsed\n"
          tree(t, 1, output)
        else:
          output.add "error\n"
      output.add "--\n"
      provider = Provider()
    elif words[^1] == "!":
      provider.offline.addDependencies(words[0], uint32(parseInt(words[1])), newSeq[(string, R)]())
      provider.unavailable.incl((words[0], uint32(parseInt(words[1]))))
    else:
      var deps: seq[(string, R)]
      for word in words[2 .. ^1]:
        let parts = word.split('=', 1)
        deps.add((parts[0], range(parts[1])))
      provider.offline.addDependencies(words[0], uint32(parseInt(words[1])), deps)
  stdout.write output

main()
