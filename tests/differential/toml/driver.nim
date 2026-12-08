## The Nim half of the differential test of TOML: answers each document the way the Rust driver
## (src/main.rs) does, one line per document, so the two can be compared line by line.
## `tests/test_toml.nim` uses `answer` on the committed cases; run.sh fuzz runs this file on
## fresh ones:  driver CASES EXPECTED
import std/[options, strutils, unicode]
when isMainModule: import std/os
import ../../../src/gleam_in_nim/toml_parser
import ../../../src/gleam_in_nim/toml as tomlde

proc esc(s: string): string =
  for c in s:
    case c
    of '\\': result.add "\\\\"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '|': result.add "\\p"
    else: result.add c

proc span(s: Span): string = $s.start & "-" & $s.`end`

proc optSpan(s: Option[Span]): string =
  if s.isSome: span(s.get) else: "-"

proc error(e: ParseError): string =
  var expected = "-"
  if e.expected.isSome:
    var parts: seq[string]
    for x in e.expected.get:
      case x.kind
      of exLiteral: parts.add "L:" & esc(x.vLiteral)
      of exDescription: parts.add "D:" & esc(x.vDescription)
    expected = parts.join(",")
  esc(e.description) & "|" & optSpan(e.context) & "|[" & expected & "]|" & optSpan(e.unexpected)

proc scalarKind(k: ScalarKind): string =
  case k.kind
  of skString: "string"
  of skBoolean: "bool:" & $k.vBoolean
  of skDateTime: "datetime"
  of skFloat: "float"
  of skInteger: "int:" & $k.vInteger.value

proc name(k: TokenKind): string = ($k)[2 .. ^1]
proc name(k: EventKind): string = ($k)[2 .. ^1]
proc name(e: Encoding): string = ($e)[2 .. ^1]

proc answer*(input: string): string =
  ## What the Rust driver prints for one document.
  let source = newSource(input)
  let tokens = source.tokens
  var toks: seq[string]
  for t in tokens: toks.add name(t.kind) & ":" & span(t.span)

  let errors = new seq[ParseError]
  let sink = collectErrors(errors)
  let events = newEventList()
  parseDocument(tokens, newRecursionGuard(newValidateWhitespace(events, source), 80), sink)
  var evs: seq[string]
  for e in events.events:
    let enc = if e.encoding.isSome: name(e.encoding.get) else: "-"
    evs.add name(e.kind) & ":" & enc & ":" & span(e.span)

  var decoded: seq[string]
  for e in events.events:
    let raw = source.get(e).get # "event spans are valid"
    case e.kind
    of ekSimpleKey:
      var output = ""
      raw.decodeKey(output, sink)
      decoded.add "k:" & esc(output)
    of ekScalar:
      var output = ""
      let kind = raw.decodeScalar(output, sink)
      decoded.add scalarKind(kind) & ":" & esc(output)
    else: discard
  var errs: seq[string]
  for e in errors[]: errs.add error(e)
  "T " & toks.join(" ") & "\tE " & evs.join(" ") & "\tD " & decoded.join("|") & "\tX " & errs.join(" ")

proc deTable(t: DeTable): string
proc deValue(v: DeValue): string =
  case v.kind
  of dvString: "s:" & esc(v.vString)
  of dvInteger: "i" & $v.vInteger.radix & ":" & esc(v.vInteger.inner)
  of dvFloat: "f:" & esc(v.vFloat.inner)
  of dvBoolean: "b:" & $v.vBoolean
  of dvDatetime: "d:" & $v.vDatetime
  of dvArray:
    var items: seq[string]
    for x in v.vArray.items: items.add deValue(x.value) & "@" & span(x.span)
    "[" & items.join(", ") & "]"
  of dvTable: deTable(v.vTable)

proc deTable(t: DeTable): string =
  var items: seq[string]
  for k, x in t:
    items.add esc(k.value) & "@" & span(k.span) & "=" & deValue(x.value) & "@" & span(x.span)
  "{" & items.join(", ") & "}"

proc answerDe*(input: string): string =
  ## What the Rust driver prints for one document in its `de` mode: the crate toml.
  let (table, errors) = parseRecoverable(input)
  var errs: seq[string]
  for e in errors: errs.add esc($e)
  var first = none(tomlde.Error)
  discard tomlde.parse(input, first)
  let firstText = if first.isSome: esc($first.get) else: "ok"
  "V " & deTable(table.value.vTable) & "@" & span(table.span) & "\tE " & errs.join(" | ") &
    "\tF " & firstText

proc answerHex*(line: string, de = false): string =
  let text = parseHexStr(line.strip)
  if text.validateUtf8 >= 0: "not utf-8"
  elif de: answerDe(text)
  else: answer(text)

when isMainModule:
  let de = paramCount() >= 3 and paramStr(3) == "de"
  let cases = readFile(paramStr(1)).splitLines
  let expected = readFile(paramStr(2)).splitLines
  var failed = 0
  var shown = 0
  for i, line in cases:
    if line.len == 0 and i == cases.high: break
    let got = answerHex(line, de)
    if got != expected[i]:
      inc failed
      if shown < 5:
        inc shown
        echo "ERROR toml case ", i + 1, ": ", parseHexStr(line).escape
        echo "  rust: ", expected[i]
        echo "  nim:  ", got
  echo "toml: ", cases.len - 1 - failed, " of ", cases.len - 1, " documents agree with the Rust (", failed, " differ)"
  if failed > 0: quit 1
