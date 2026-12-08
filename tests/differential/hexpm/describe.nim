## A registry package as text, the form src/main.rs prints (see there).
import std/[algorithm, options, strutils, tables]
import gleam_in_nim/hexpm

proc hex(bytes: seq[byte]): string =
  for b in bytes: result.add b.toHex(2).toLowerAscii

proc opt(value: Option[string]): string = value.get("-")

proc describe*(package: Package): string =
  result = "package " & package.name & " " & package.repository & "\n"
  for a in package.advisories:
    result.add "advisory " & a.id & "|" & a.summary & "|" & a.htmlUrl & "|" &
      (if a.cvssRating.isSome: a.cvssRating.get.toStr else: "-") & "|" &
      (if a.cvssScore.isSome: cast[uint32](a.cvssScore.get).toHex(8).toLowerAscii else: "-") & "|" &
      a.apiUrl & "|" & a.aliases.join(",") & "\n"
  for r in package.releases:
    let retirement =
      if r.retirementStatus.isSome: r.retirementStatus.get.reason.toStr & ":" & r.retirementStatus.get.message
      else: "-"
    var advisories: seq[string]
    for a in r.securityAdvisories: advisories.add a.id
    result.add "release " & $r.version & " " & hex(r.outerChecksum) & " " & retirement &
      " [" & advisories.join(",") & "]\n"
    var names: seq[string]
    for name in r.requirements.keys: names.add name
    names.sort(proc (a, b: string): int = cmp(a, b))
    for name in names:
      let d = r.requirements[name]
      result.add "  dependency " & name & " " & $d.requirement & " " & $d.optional & " " &
        opt(d.app) & " " & opt(d.repository) & "\n"

