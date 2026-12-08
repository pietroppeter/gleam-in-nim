## locatecases: sources for the check of `findNode` (tools/locatecheck.sh).
##
##   nim r tools/locatecases.nim lsp              the code of upstream's language
##                                               server tests, one escaped module per line
##   nim r tools/locatecases.nim mutate SEED FILE...
##                                               each module of FILE, four times, a
##                                               little broken (a few bytes deleted,
##                                               doubled or copied from elsewhere)
##
## The language server tests keep their code in `let code = "...";` (or `src`,
## `source`), a plain or a raw string; that is what `lsp` reads, from
## language-server/src/tests/*.rs of the reference checkout. Modules come out in
## the order of the files, without repeats, escaped as lexdump.nim escapes.
import std/[algorithm, os, random, sets, strutils]
import common, lexdump

proc escapeBytes(s: string): string =
  for c in s:
    if ord(c) < 0x20 or c == '\\' or ord(c) >= 0x7f: result.add "\\x" & toHex(ord(c), 2)
    else: result.add c

proc rustString(s: string, start: int): (string, int) =
  ## The string literal that starts at `start` (just after `"`, or after `r#"`
  ## when `raw` hashes were seen), and the index after it.
  var i = start
  var body = ""
  while s[i] != '"':
    if s[i] == '\\':
      let n = s[i + 1]
      case n
      of 'n': body.add '\n'; i += 2
      of '"': body.add '"'; i += 2
      of '\\': body.add '\\'; i += 2
      of '\n':
        # A backslash at the end of a line skips the newline and the indentation.
        i += 2
        while s[i] in {' ', '\t'}: inc i
      else: body.add n; i += 2
    else:
      body.add s[i]
      inc i
  (body, i + 1)

proc lspSources(): seq[string] =
  let dir = refDirFrom("") / "language-server" / "src" / "tests"
  var files: seq[string]
  for path in walkFiles(dir / "*.rs"): files.add path
  files.sort()
  var seen = initHashSet[string]()
  for path in files:
    let s = readFile(path)
    var i = 0
    while true:
      var found = -1
      var nameEnd = 0
      for name in ["let code", "let src", "let source"]:
        let at = s.find(name, i)
        if at >= 0 and (found < 0 or at < found):
          found = at
          nameEnd = at + name.len
      if found < 0: break
      var j = nameEnd
      while s[j] == ' ': inc j
      if s[j] != '=':
        i = nameEnd
        continue
      inc j
      while s[j] == ' ': inc j
      var body = ""
      if s[j] == 'r':
        var k = j + 1
        var hashes = ""
        while s[k] == '#':
          hashes.add '#'
          inc k
        if s[k] != '"':
          i = k
          continue
        let stop = s.find("\"" & hashes, k + 1)
        body = s[k + 1 ..< stop]
        i = stop + 1
      elif s[j] == '"':
        let (text, after) = rustString(s, j + 1)
        body = text
        i = after
      else:
        i = j
        continue
      if body notin seen:
        seen.incl body
        result.add body

proc mutate(seed: int, files: seq[string]): seq[string] =
  var r = initRand(seed)
  for file in files:
    for line in lines(file):
      let s = unescapeBytes(line)
      if s.len < 4: continue
      for _ in 0 ..< 4:
        let i = r.rand(s.len - 1)
        let n = r.rand(1 .. 8)
        case r.rand(2)
        of 0: result.add s[0 ..< i] & s[min(i + n, s.len) .. ^1]
        of 1: result.add s[0 ..< i] & s[i ..< min(i + n, s.len)] & s[i .. ^1]
        else:
          let j = r.rand(s.len - 1)
          result.add s[0 ..< i] & s[j ..< min(j + n, s.len)] & s[i .. ^1]

when isMainModule:
  let args = commandLineParams()
  if args.len == 1 and args[0] == "lsp":
    for source in lspSources(): echo escapeBytes(source)
  elif args.len >= 3 and args[0] == "mutate":
    for source in mutate(parseInt(args[1]), args[2 .. ^1]): echo escapeBytes(source)
  else:
    quit "usage: locatecases lsp | mutate SEED FILE..."
