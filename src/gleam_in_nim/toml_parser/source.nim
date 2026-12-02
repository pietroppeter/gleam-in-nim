# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate toml_parser
# 1.1.3+spec-1.1.0 (toml-rs contributors, MIT OR Apache-2.0, used here under
# Apache-2.0), the version in the lock file of the reference compiler:
#   src/error.rs, src/source.rs, src/lexer/token.rs, src/decoder/mod.rs (types)
# https://github.com/toml-rs/toml/tree/main/crates/toml_parser
#
# What differs from the crate (decision 0015):
# - The types of four Rust files are here, in one module, because the crate's
#   files refer to each other; the functions are in lexer.nim, decoder.nim
#   and parser.nim.
# - A `&str` that borrows the input is a `string` (a copy) in `Raw`; inside a
#   decoder a sub-slice is a pair of indices into the raw text.
# - `ErrorSink` is a closure. The crate also implements it for `()`,
#   `Option<ParseError>` and `Vec<ParseError>`: `ignoreErrors`, `firstError`
#   and `collectErrors` here.
# - `StringBuilder` is a `var string`. The toml crate decodes into a
#   `Cow<str>`, whose pushes never fail, so the crate's "could not allocate
#   for string" errors cannot happen and are not ported.
# - The `unsafe` and `debug` features are not ported.

## TOML lexer and parser: the types shared by the lexer, the decoders and the
## parser.
import std/options

type
  Span* = object
    ## Location within the `Source`
    start*, `end`*: int

  ExpectedKind* = enum
    exLiteral, exDescription
  Expected* = object
    ## Describes the expected value: a literal, or a description of one.
    case kind*: ExpectedKind
    of exLiteral: vLiteral*: string
    of exDescription: vDescription*: string

  ParseError* = object
    ## An error reported while lexing, parsing or decoding TOML.
    context*: Option[Span]
    description*: string
    expected*: Option[seq[Expected]]
    unexpected*: Option[Span]

  ErrorSink* = proc (error: ParseError)
    ## Where the lexer, the decoders and the parser report errors.

  Encoding* = enum
    ## Quoting style of a string, as written in the source.
    enMlLiteralString = 1, enMlBasicString = 2,
    enBasicString = '"'.int, enLiteralString = '\''.int

  TokenKind* = enum
    ## The kinds of the lexed tokens. Upstream the values are the bytes
    ## that start them, which sets the derived order.
    tkMlLiteralString = 1, tkMlBasicString = 2, tkAtom = 3, tkEof = 4,
    tkWhitespace = '\t'.int, tkNewline = '\n'.int,
    tkBasicString = '"'.int, tkComment = '#'.int, tkLiteralString = '\''.int,
    tkComma = ','.int, tkDot = '.'.int, tkEquals = '='.int,
    tkLeftSquareBracket = '['.int, tkRightSquareBracket = ']'.int,
    tkLeftCurlyBracket = '{'.int, tkRightCurlyBracket = '}'.int

  Token* = object
    ## An unvalidated TOML token.
    kind*: TokenKind
    span*: Span

  Source* = object
    ## The TOML document as text.
    input*: string

  Raw* = object
    ## A slice of `Source`, with how it is quoted.
    raw*: string
    encoding*: Option[Encoding]
    span*: Span

# --- error.rs ---------------------------------------------------------------

func literal*(s: string): Expected = Expected(kind: exLiteral, vLiteral: s)
func description*(s: string): Expected = Expected(kind: exDescription, vDescription: s)

func newParseError*(description: string): ParseError =
  ParseError(description: description)

func withContext*(e: ParseError, context: Span): ParseError =
  result = e
  result.context = some(context)

func withExpected*(e: ParseError, expected: openArray[Expected]): ParseError =
  result = e
  result.expected = some(@expected)

func withUnexpected*(e: ParseError, unexpected: Span): ParseError =
  result = e
  result.unexpected = some(unexpected)

func rebaseSpans*(e: ParseError, offset: int): ParseError =
  result = e
  if result.context.isSome:
    let c = result.context.get
    result.context = some(Span(start: c.start + offset, `end`: c.`end` + offset))
  if result.unexpected.isSome:
    let u = result.unexpected.get
    result.unexpected = some(Span(start: u.start + offset, `end`: u.`end` + offset))

proc ignoreErrors*(): ErrorSink =
  ## The crate's `impl ErrorSink for ()`.
  result = proc (error: ParseError) = discard

proc firstError*(slot: ref Option[ParseError]): ErrorSink =
  ## The crate's `impl ErrorSink for Option<ParseError>`: keeps the first.
  result = proc (error: ParseError) =
    if slot[].isNone: slot[] = some(error)

proc collectErrors*(errors: ref seq[ParseError]): ErrorSink =
  ## The crate's `impl ErrorSink for Vec<ParseError>`.
  result = proc (error: ParseError) = errors[].add error

proc rebased*(sink: ErrorSink, offset: int): ErrorSink =
  ## The closure `|err| error.report_error(err.rebase_spans(offset))` that
  ## the decoders of `Raw` wrap around the caller's sink.
  result = proc (error: ParseError) = sink(error.rebaseSpans(offset))

# --- source.rs: Span --------------------------------------------------------

func newSpan*(start, `end`: int): Span = Span(start: start, `end`: `end`)
func isEmpty*(s: Span): bool = s.`end` <= s.start
func len*(s: Span): int = s.`end` - s.start
func before*(s: Span): Span = newSpan(s.start, s.start)
func after*(s: Span): Span = newSpan(s.`end`, s.`end`)
func append*(s, after: Span): Span = newSpan(s.start, after.`end`)
func `+`*(s: Span, offset: int): Span = newSpan(s.start + offset, s.`end` + offset)
func `$`*(s: Span): string =
  ## The `Debug` of a span is that of the range `start..end`.
  $s.start & ".." & $s.`end`

# --- lexer/token.rs ---------------------------------------------------------

func description*(kind: TokenKind): string =
  case kind
  of tkDot: "`.`"
  of tkEquals: "`=`"
  of tkComma: "`,`"
  of tkLeftSquareBracket: "`[`"
  of tkRightSquareBracket: "`]`"
  of tkLeftCurlyBracket: "`{`"
  of tkRightCurlyBracket: "`}`"
  of tkWhitespace: "whitespace"
  of tkComment: "comment"
  of tkNewline: "newline"
  of tkLiteralString: "literal string"
  of tkBasicString: "basic string"
  of tkMlLiteralString: "multi-line literal string"
  of tkMlBasicString: "multi-line basic string"
  of tkAtom: "token"
  of tkEof: "end-of-input"

func encoding*(kind: TokenKind): Option[Encoding] =
  case kind
  of tkLiteralString: some(enLiteralString)
  of tkBasicString: some(enBasicString)
  of tkMlLiteralString: some(enMlLiteralString)
  of tkMlBasicString: some(enMlBasicString)
  of tkAtom, tkLeftSquareBracket, tkRightSquareBracket, tkDot, tkEquals, tkComma,
     tkRightCurlyBracket, tkLeftCurlyBracket, tkWhitespace, tkNewline, tkComment, tkEof:
    none(Encoding)

# --- decoder/mod.rs: Encoding -----------------------------------------------

func description*(e: Encoding): string =
  case e
  of enLiteralString: tkLiteralString.description
  of enBasicString: tkBasicString.description
  of enMlLiteralString: tkMlLiteralString.description
  of enMlBasicString: tkMlBasicString.description

# --- source.rs: Source and Raw ----------------------------------------------

func newSource*(input: string): Source = Source(input: input)

func newRawUnchecked*(raw: string, encoding: Option[Encoding], span: Span): Raw =
  Raw(raw: raw, encoding: encoding, span: span)

func get*(source: Source, span: Span, encoding = none(Encoding)): Option[Raw] =
  ## `Source::get` of a span (no encoding), a token or an event (their
  ## encoding): `None` when the span is not inside the input.
  if span.start < 0 or span.`end` > source.input.len or span.start > span.`end`:
    return none(Raw)
  some(newRawUnchecked(source.input[span.start ..< span.`end`], encoding, span))

func get*(source: Source, token: Token): Option[Raw] =
  source.get(token.span, token.kind.encoding)

func asStr*(raw: Raw): lent string = raw.raw
func len*(raw: Raw): int = raw.raw.len
func isEmpty*(raw: Raw): bool = raw.raw.len == 0
