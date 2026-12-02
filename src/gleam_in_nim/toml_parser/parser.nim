# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate toml_parser
# 1.1.3+spec-1.1.0 (toml-rs contributors, MIT OR Apache-2.0, used here under
# Apache-2.0), the version in the lock file of the reference compiler:
#   src/parser/event.rs, src/parser/document.rs
# https://github.com/toml-rs/toml/tree/main/crates/toml_parser
#
# What differs from the crate:
# - The trait `EventReceiver` has a method per event; here it is one method,
#   `receive`, given the event's kind, on a `ref object` hierarchy, and a proc
#   per event calls it, so the parser reads like upstream. Only the
#   `open` events use the answer (false: do not descend).
# - winnow's `TokenSlice` is a `seq[Token]` and a position.
# - The `debug` feature's wrappers (`DebugEventReceiver`, `DebugErrorSink`)
#   only trace, and are not ported.

## Parse lexed tokens into events: an event stream that an
## `EventReceiver` turns into a document. The parser never stops on an
## error: it reports it and carries on, so every byte of the input is in an
## event.
import std/options
import source, decoder

type
  EventKind* = enum
    ekStdTableOpen, ekStdTableClose, ekArrayTableOpen, ekArrayTableClose,
    ekInlineTableOpen, ekInlineTableClose, ekArrayOpen, ekArrayClose,
    ekSimpleKey, ekKeySep, ekKeyValSep, ekScalar, ekValueSep,
    ekWhitespace, ekComment, ekNewline, ekError

  Event* = object
    ## An event from parsing.
    kind*: EventKind
    encoding*: Option[Encoding]
    span*: Span

  EventReceiver* = ref object of RootObj
    ## Receive events from the parser. The base receiver ignores them
    ## (upstream's `impl EventReceiver for ()`).

  EventList* = ref object of EventReceiver
    ## Upstream's `impl EventReceiver for Vec<Event>`.
    events*: seq[Event]

  ValidateWhitespace* = ref object of EventReceiver
    ## Validate whitespace, comments and newlines, then pass every event on.
    receiver: EventReceiver
    source: Source

  RecursionGuard* = ref object of EventReceiver
    ## Stop descending into arrays and inline tables past `maxDepth`.
    receiver: EventReceiver
    maxDepth: uint32
    depth: int64

func description*(kind: EventKind): string =
  case kind
  of ekStdTableOpen: "std-table open"
  of ekStdTableClose: "std-table close"
  of ekArrayTableOpen: "array-table open"
  of ekArrayTableClose: "array-table close"
  of ekInlineTableOpen: "inline-table open"
  of ekInlineTableClose: "inline-table close"
  of ekArrayOpen: "array open"
  of ekArrayClose: "array close"
  of ekSimpleKey: "key"
  of ekKeySep: "key separator"
  of ekKeyValSep: "key-value separator"
  of ekScalar: "value"
  of ekValueSep: "value separator"
  of ekWhitespace: "whitespace"
  of ekComment: "comment"
  of ekNewline: "newline"
  of ekError: "error"

func newEventUnchecked*(kind: EventKind, encoding: Option[Encoding], span: Span): Event =
  Event(kind: kind, encoding: encoding, span: span)

func get*(source: Source, event: Event): Option[Raw] =
  source.get(event.span, event.encoding)

# --- event.rs: the receivers ------------------------------------------------

method receive*(r: EventReceiver, kind: EventKind, span: Span, encoding: Option[Encoding],
                error: ErrorSink): bool {.base.} =
  true

method receive*(r: EventList, kind: EventKind, span: Span, encoding: Option[Encoding],
                error: ErrorSink): bool =
  r.events.add Event(kind: kind, encoding: encoding, span: span)
  true

func newEventList*(): EventList = EventList()

func newValidateWhitespace*(receiver: EventReceiver, source: Source): ValidateWhitespace =
  ValidateWhitespace(receiver: receiver, source: source)

method receive*(r: ValidateWhitespace, kind: EventKind, span: Span, encoding: Option[Encoding],
                error: ErrorSink): bool =
  case kind
  of ekWhitespace:
    let raw = r.source.get(span).get # "token spans are valid"
    raw.decodeWhitespace(error)
  of ekComment:
    let raw = r.source.get(span).get
    raw.decodeComment(error)
  of ekNewline:
    let raw = r.source.get(span).get
    raw.decodeNewline(error)
  else: discard
  r.receiver.receive(kind, span, encoding, error)

func newRecursionGuard*(receiver: EventReceiver, maxDepth: uint32): RecursionGuard =
  RecursionGuard(receiver: receiver, maxDepth: maxDepth, depth: 0)

func withinDepth(r: RecursionGuard): bool = r.depth <= r.maxDepth.int64

method receive*(r: RecursionGuard, kind: EventKind, span: Span, encoding: Option[Encoding],
                error: ErrorSink): bool =
  case kind
  of ekInlineTableOpen, ekArrayOpen:
    let allowed = r.receiver.receive(kind, span, encoding, error)
    r.depth += 1
    let withinDepth = r.withinDepth
    if allowed and not withinDepth:
      error(newParseError("cannot recurse further; max recursion depth met")
        .withUnexpected(span))
    allowed and withinDepth
  of ekInlineTableClose, ekArrayClose:
    r.depth -= 1
    r.receiver.receive(kind, span, encoding, error)
  else:
    r.receiver.receive(kind, span, encoding, error)

# The trait's methods, by name.
template ev(name: untyped, kind: EventKind) =
  proc name(r: EventReceiver, span: Span, error: ErrorSink) =
    discard r.receive(kind, span, none(Encoding), error)
ev(stdTableOpen, ekStdTableOpen)
ev(stdTableClose, ekStdTableClose)
ev(arrayTableOpen, ekArrayTableOpen)
ev(arrayTableClose, ekArrayTableClose)
ev(inlineTableClose, ekInlineTableClose)
ev(arrayClose, ekArrayClose)
ev(keySep, ekKeySep)
ev(keyValSep, ekKeyValSep)
ev(valueSep, ekValueSep)
ev(whitespace, ekWhitespace)
ev(comment, ekComment)
ev(newline, ekNewline)
ev(errorEvent, ekError)

proc inlineTableOpen(r: EventReceiver, span: Span, error: ErrorSink): bool =
  r.receive(ekInlineTableOpen, span, none(Encoding), error)
proc arrayOpen(r: EventReceiver, span: Span, error: ErrorSink): bool =
  r.receive(ekArrayOpen, span, none(Encoding), error)
proc simpleKey(r: EventReceiver, span: Span, encoding: Option[Encoding], error: ErrorSink) =
  discard r.receive(ekSimpleKey, span, encoding, error)
proc scalar(r: EventReceiver, span: Span, encoding: Option[Encoding], error: ErrorSink) =
  discard r.receive(ekScalar, span, encoding, error)

# --- document.rs ------------------------------------------------------------

type
  Stream = object
    ## winnow's `TokenSlice<Token>`
    tokens: seq[Token]
    pos: int

proc nextToken(s: var Stream): Option[Token] =
  if s.pos >= s.tokens.len: return none(Token)
  result = some(s.tokens[s.pos])
  inc s.pos

func first(s: Stream): Option[Token] =
  if s.pos >= s.tokens.len: none(Token) else: some(s.tokens[s.pos])

func get(s: Stream, i: int): Option[Token] =
  if s.pos + i >= s.tokens.len: none(Token) else: some(s.tokens[s.pos + i])

proc nextTokenIf(s: var Stream, kinds: set[TokenKind]): Option[Token] =
  let next = s.first
  if next.isSome and next.get.kind in kinds: s.nextToken() else: none(Token)

proc seek(s: var Stream, offset: int) =
  let newOffset = s.pos + offset
  if newOffset >= 0 and newOffset < s.tokens.len:
    s.pos = newOffset
  else:
    # upstream: a negative offset wraps to a huge `usize`, so finishes too
    s.pos = s.tokens.len

func previousSpan(s: Stream, skip: set[TokenKind]): Option[Span] =
  ## `tokens.previous_tokens().find(|t| t.kind() not in skip)`
  var i = s.pos - 1
  while i >= 0:
    if s.tokens[i].kind notin skip: return some(s.tokens[i].span)
    dec i
  none(Span)

const
  UnquotedString = "unquoted string"
  NotContent = {tkWhitespace, tkComment, tkNewline, tkEof}

func previousContentSpan(s: Stream): Span =
  ## The span of the last token before the current one that is not
  ## whitespace, a comment, a newline or the end; `0..0` when none.
  s.previousSpan(NotContent).get(Span())

proc document(tokens: var Stream, receiver: EventReceiver, error: ErrorSink)
proc eof(tokens: var Stream, receiver: EventReceiver, error: ErrorSink)
proc key(tokens: var Stream, invalidDescription: string, receiver: EventReceiver,
         error: ErrorSink): bool
proc simpleKeyRule(tokens: var Stream, invalidDescription: string, receiver: EventReceiver,
                   error: ErrorSink)
proc value(tokens: var Stream, receiver: EventReceiver, error: ErrorSink)
proc onTable(tokens: var Stream, openToken: Token, receiver: EventReceiver, error: ErrorSink)
proc onExpressionKey(tokens: var Stream, keyToken: Token, encoding: Option[Encoding],
                     receiver: EventReceiver, error: ErrorSink)
proc onExpressionDot(tokens: var Stream, dotToken: Token, receiver: EventReceiver,
                     error: ErrorSink)
proc onExpressionKeyValSep(tokens: var Stream, eqToken: Token, receiver: EventReceiver,
                           error: ErrorSink)
proc optDotKeys(tokens: var Stream, receiver: EventReceiver, error: ErrorSink): bool
proc onScalar(tokens: var Stream, scalar: Token, receiver: EventReceiver, error: ErrorSink)
proc onArrayOpen(tokens: var Stream, arrayOpen: Token, receiver: EventReceiver,
                 error: ErrorSink)
proc onInlineTableOpen(tokens: var Stream, inlineTableOpen: Token, receiver: EventReceiver,
                       error: ErrorSink)
proc optWhitespace(tokens: var Stream, receiver: EventReceiver, error: ErrorSink)
proc wsCommentNewline(tokens: var Stream, receiver: EventReceiver, error: ErrorSink)
proc onComment(tokens: var Stream, commentToken: Token, receiver: EventReceiver,
               error: ErrorSink)
proc ignoreToNewline(tokens: var Stream, receiver: EventReceiver, error: ErrorSink)
proc ignoreToValueClose(tokens: var Stream, closingKind: TokenKind, receiver: EventReceiver,
                        error: ErrorSink)
proc onMissingKey(tokens: var Stream, token: Token, invalidDescription: string,
                  receiver: EventReceiver, error: ErrorSink)
proc onMissingExpressionKey(tokens: var Stream, token: Token, receiver: EventReceiver,
                            error: ErrorSink)
proc onMissingStdTable(tokens: var Stream, token: Token, receiver: EventReceiver,
                       error: ErrorSink)

proc parseDocument*(tokens: seq[Token], receiver: EventReceiver, error: ErrorSink) =
  ## Parse lexed tokens into `EventReceiver` events.
  var tokens = Stream(tokens: tokens)
  document(tokens, receiver, error)
  eof(tokens, receiver, error)

proc parseKey*(tokens: seq[Token], receiver: EventReceiver, error: ErrorSink) =
  ## Parse lexed tokens into a key.
  var tokens = Stream(tokens: tokens)
  discard key(tokens, "invalid key", receiver, error)
  eof(tokens, receiver, error)

proc parseSimpleKey*(tokens: seq[Token], receiver: EventReceiver, error: ErrorSink) =
  ## Parse lexed tokens into a simple key.
  var tokens = Stream(tokens: tokens)
  simpleKeyRule(tokens, "invalid key", receiver, error)
  eof(tokens, receiver, error)

proc parseValue*(tokens: seq[Token], receiver: EventReceiver, error: ErrorSink) =
  ## Parse lexed tokens into a value.
  var tokens = Stream(tokens: tokens)
  value(tokens, receiver, error)
  eof(tokens, receiver, error)

proc document(tokens: var Stream, receiver: EventReceiver, error: ErrorSink) =
  while true:
    let next = tokens.nextToken()
    if next.isNone: break
    let currentToken = next.get
    case currentToken.kind
    of tkLeftSquareBracket: onTable(tokens, currentToken, receiver, error)
    of tkRightSquareBracket: onMissingStdTable(tokens, currentToken, receiver, error)
    of tkLiteralString, tkBasicString, tkMlLiteralString, tkMlBasicString, tkAtom:
      onExpressionKey(tokens, currentToken, currentToken.kind.encoding, receiver, error)
    of tkEquals:
      let fakeKey = currentToken.span.before
      receiver.simpleKey(fakeKey, none(Encoding), error)
      onExpressionKeyValSep(tokens, currentToken, receiver, error)
    of tkDot:
      onExpressionDot(tokens, currentToken, receiver, error)
    of tkComma, tkRightCurlyBracket, tkLeftCurlyBracket:
      onMissingExpressionKey(tokens, currentToken, receiver, error)
    of tkWhitespace: receiver.whitespace(currentToken.span, error)
    of tkNewline: receiver.newline(currentToken.span, error)
    of tkComment: onComment(tokens, currentToken, receiver, error)
    of tkEof: break

proc onTable(tokens: var Stream, openToken: Token, receiver: EventReceiver, error: ErrorSink) =
  ## ```bnf
  ## std-table = std-table-open key *( table-key-sep key) std-table-close
  ## array-table = array-table-open key *( table-key-sep key) array-table-close
  ## ```
  let secondOpenToken = tokens.nextTokenIf({tkLeftSquareBracket})
  let isArrayTable = secondOpenToken.isSome
  if isArrayTable:
    receiver.arrayTableOpen(openToken.span.append(secondOpenToken.get.span), error)
  else:
    receiver.stdTableOpen(openToken.span, error)

  optWhitespace(tokens, receiver, error)

  let validKey = key(tokens, "invalid table", receiver, error)

  optWhitespace(tokens, receiver, error)

  var success = false
  let closeToken = tokens.nextTokenIf({tkRightSquareBracket})
  if closeToken.isSome:
    let closeToken = closeToken.get
    if isArrayTable:
      let secondCloseToken = tokens.nextTokenIf({tkRightSquareBracket})
      if secondCloseToken.isSome:
        receiver.arrayTableClose(closeToken.span.append(secondCloseToken.get.span), error)
        success = true
      else:
        let context = openToken.span.append(closeToken.span)
        error(newParseError("unclosed array table")
          .withContext(context)
          .withExpected([literal("]")])
          .withUnexpected(closeToken.span.after))
    else:
      receiver.stdTableClose(closeToken.span, error)
      success = true
  elif validKey:
    let lastKeySpan = tokens.previousSpan({tkWhitespace}).get(openToken.span)
    let context = openToken.span.append(lastKeySpan)
    if isArrayTable:
      error(newParseError("unclosed array table")
        .withContext(context)
        .withExpected([literal("]]")])
        .withUnexpected(lastKeySpan.after))
    else:
      error(newParseError("unclosed table")
        .withContext(context)
        .withExpected([literal("]")])
        .withUnexpected(lastKeySpan.after))

  if success:
    wsCommentNewline(tokens, receiver, error)
  else:
    ignoreToNewline(tokens, receiver, error)

proc key(tokens: var Stream, invalidDescription: string, receiver: EventReceiver,
         error: ErrorSink): bool =
  ## ```bnf
  ## key = simple-key / dotted-key
  ## dotted-key = simple-key 1*( dot-sep simple-key )
  ## ```
  while true:
    let next = tokens.nextToken()
    if next.isNone: break
    let currentToken = next.get
    case currentToken.kind
    of tkRightSquareBracket, tkComment, tkEquals, tkComma, tkLeftSquareBracket,
       tkLeftCurlyBracket, tkRightCurlyBracket, tkNewline, tkEof:
      receiver.simpleKey(currentToken.span.before, none(Encoding), error)
      seek(tokens, -1)
      return false
    of tkWhitespace:
      receiver.whitespace(currentToken.span, error)
      continue
    of tkDot:
      receiver.simpleKey(currentToken.span.before, none(Encoding), error)
      receiver.keySep(currentToken.span, error)
      continue
    of tkLiteralString, tkBasicString, tkMlLiteralString, tkMlBasicString, tkAtom:
      receiver.simpleKey(currentToken.span, currentToken.kind.encoding, error)
      return optDotKeys(tokens, receiver, error)

  let previousSpan = tokens.previousContentSpan
  error(newParseError(invalidDescription)
    .withContext(previousSpan)
    .withExpected([description("key")])
    .withUnexpected(previousSpan.after))
  false

proc onExpressionKey(tokens: var Stream, keyToken: Token, encoding: Option[Encoding],
                     receiver: EventReceiver, error: ErrorSink) =
  ## Start a key from the first key in a dotted-key.
  receiver.simpleKey(keyToken.span, encoding, error)
  discard optDotKeys(tokens, receiver, error)

  optWhitespace(tokens, receiver, error)

  let eqToken = tokens.nextTokenIf({tkEquals})
  if eqToken.isNone:
    let peekToken = tokens.first
    if peekToken.isSome:
      let span = peekToken.get.span.before
      error(newParseError("key with no value")
        .withContext(span)
        .withExpected([literal("=")])
        .withUnexpected(span))
    ignoreToNewline(tokens, receiver, error)
    return
  onExpressionKeyValSep(tokens, eqToken.get, receiver, error)

proc onExpressionDot(tokens: var Stream, dotToken: Token, receiver: EventReceiver,
                     error: ErrorSink) =
  receiver.simpleKey(dotToken.span.before, none(Encoding), error)
  seek(tokens, -1)
  discard optDotKeys(tokens, receiver, error)

  optWhitespace(tokens, receiver, error)

  let eqToken = tokens.nextTokenIf({tkEquals})
  if eqToken.isNone:
    let peekToken = tokens.first
    if peekToken.isSome:
      let span = peekToken.get.span.before
      error(newParseError("missing value for key")
        .withContext(span)
        .withExpected([literal("=")])
        .withUnexpected(span))
    ignoreToNewline(tokens, receiver, error)
    return
  onExpressionKeyValSep(tokens, eqToken.get, receiver, error)

proc onExpressionKeyValSep(tokens: var Stream, eqToken: Token, receiver: EventReceiver,
                           error: ErrorSink) =
  receiver.keyValSep(eqToken.span, error)

  optWhitespace(tokens, receiver, error)

  value(tokens, receiver, error)

  wsCommentNewline(tokens, receiver, error)

proc simpleKeyRule(tokens: var Stream, invalidDescription: string, receiver: EventReceiver,
                   error: ErrorSink) =
  ## Upstream's `simple_key`:
  ## ```bnf
  ## simple-key = quoted-key / unquoted-key
  ## quoted-key = basic-string / literal-string
  ## ```
  let next = tokens.nextToken()
  if next.isNone:
    let previousSpan = tokens.previousContentSpan
    error(newParseError(invalidDescription)
      .withContext(previousSpan)
      .withExpected([description("key")])
      .withUnexpected(previousSpan.after))
    return
  let currentToken = next.get

  let expectedKeys = [
    description(enLiteralString.description),
    description(enBasicString.description),
    description(UnquotedString)]

  case currentToken.kind
  of tkDot, tkRightSquareBracket, tkComment, tkEquals, tkComma, tkLeftSquareBracket,
     tkLeftCurlyBracket, tkRightCurlyBracket, tkNewline, tkEof, tkWhitespace:
    onMissingKey(tokens, currentToken, invalidDescription, receiver, error)
    return
  of tkLiteralString, tkBasicString, tkAtom: discard
  of tkMlLiteralString, tkMlBasicString:
    error(newParseError(invalidDescription)
      .withContext(currentToken.span)
      .withExpected(expectedKeys)
      .withUnexpected(currentToken.span))
  receiver.simpleKey(currentToken.span, currentToken.kind.encoding, error)

proc optDotKeys(tokens: var Stream, receiver: EventReceiver, error: ErrorSink): bool =
  ## Start a dotted-key:
  ## ```bnf
  ## dotted-key = simple-key 1*( dot-sep simple-key )
  ## ```
  optWhitespace(tokens, receiver, error)

  var success = true
  block dot:
    while true:
      let dotToken = tokens.nextTokenIf({tkDot})
      if dotToken.isNone: break dot
      receiver.keySep(dotToken.get.span, error)

      var gotKey = false
      while true:
        let next = tokens.nextToken()
        if next.isNone: break
        let currentToken = next.get
        case currentToken.kind
        of tkEquals, tkComma, tkLeftSquareBracket, tkRightSquareBracket, tkLeftCurlyBracket,
           tkRightCurlyBracket, tkComment, tkNewline, tkEof:
          receiver.simpleKey(currentToken.span.before, none(Encoding), error)
          seek(tokens, -1)

          success = false
          break dot
        of tkWhitespace:
          receiver.whitespace(currentToken.span, error)
          continue
        of tkDot:
          receiver.simpleKey(currentToken.span.before, none(Encoding), error)
          receiver.keySep(currentToken.span, error)
          continue
        of tkLiteralString, tkBasicString, tkMlLiteralString, tkMlBasicString, tkAtom:
          receiver.simpleKey(currentToken.span, currentToken.kind.encoding, error)
          optWhitespace(tokens, receiver, error)
          gotKey = true
          break # continue 'dot
      if not gotKey:
        receiver.simpleKey(dotToken.get.span.after, none(Encoding), error)

  success

proc value(tokens: var Stream, receiver: EventReceiver, error: ErrorSink) =
  ## ```bnf
  ## val = string / boolean / array / inline-table / date-time / float / integer
  ## ```
  var currentToken: Token
  while true:
    let next = tokens.nextToken()
    if next.isNone:
      let previousSpan = tokens.previousContentSpan
      error(newParseError("missing value")
        .withContext(previousSpan)
        .withExpected([description("value")])
        .withUnexpected(previousSpan.after))
      return
    currentToken = next.get
    if currentToken.kind != tkEquals:
      break
    error(newParseError("extra `=`")
      .withContext(currentToken.span)
      .withExpected([])
      .withUnexpected(currentToken.span))
    receiver.errorEvent(currentToken.span, error)

  case currentToken.kind
  of tkComment, tkComma, tkNewline, tkEof, tkWhitespace:
    receiver.scalar(currentToken.span.before, none(Encoding), error)
    seek(tokens, -1)
  of tkEquals: doAssert false, "unreachable"
  of tkLeftCurlyBracket:
    onInlineTableOpen(tokens, currentToken, receiver, error)
  of tkRightCurlyBracket:
    error(newParseError("missing inline table opening")
      .withContext(currentToken.span)
      .withExpected([literal("{")])
      .withUnexpected(currentToken.span.before))

    discard receiver.inlineTableOpen(currentToken.span.before, error)
    receiver.inlineTableClose(currentToken.span, error)
  of tkLeftSquareBracket:
    onArrayOpen(tokens, currentToken, receiver, error)
  of tkRightSquareBracket:
    error(newParseError("missing array opening")
      .withContext(currentToken.span)
      .withExpected([literal("[")])
      .withUnexpected(currentToken.span.before))

    discard receiver.arrayOpen(currentToken.span.before, error)
    receiver.arrayClose(currentToken.span, error)
  of tkLiteralString, tkBasicString, tkMlLiteralString, tkMlBasicString, tkDot, tkAtom:
    onScalar(tokens, currentToken, receiver, error)

proc onScalar(tokens: var Stream, scalar: Token, receiver: EventReceiver, error: ErrorSink) =
  var span = scalar.span
  var encoding = none(Encoding)
  case scalar.kind
  of tkComment, tkComma, tkNewline, tkEof, tkWhitespace, tkEquals, tkLeftCurlyBracket,
     tkRightCurlyBracket, tkLeftSquareBracket, tkRightSquareBracket:
    doAssert false, "unreachable"
  of tkLiteralString, tkBasicString, tkMlLiteralString, tkMlBasicString:
    encoding = scalar.kind.encoding
  of tkDot, tkAtom:
    while true:
      let next = tokens.first
      if next.isNone: break
      let nextToken = next.get
      case nextToken.kind
      of tkComment, tkComma, tkNewline, tkEof, tkEquals, tkLeftCurlyBracket,
         tkRightCurlyBracket, tkLeftSquareBracket, tkRightSquareBracket, tkLiteralString,
         tkBasicString, tkMlLiteralString, tkMlBasicString:
        break
      of tkWhitespace:
        let second = tokens.get(1)
        if second.isSome and second.get.kind == tkAtom:
          span = span.append(second.get.span)
          tokens.pos += 2
          continue
        break
      of tkDot, tkAtom:
        span = span.append(nextToken.span)
        discard tokens.nextToken()
  receiver.scalar(span, encoding, error)

proc missingComma(tokens: var Stream, state: bool, arrayOpen, currentToken: Token,
                  receiver: EventReceiver, error: ErrorSink) =
  ## The check that four branches of `on_array_open` share.
  if state:
    error(newParseError("missing comma between array elements")
      .withContext(arrayOpen.span)
      .withExpected([literal(",")])
      .withUnexpected(currentToken.span.before))
    receiver.valueSep(currentToken.span.before, error)

proc onArrayOpen(tokens: var Stream, arrayOpen: Token, receiver: EventReceiver,
                 error: ErrorSink) =
  ## ```bnf
  ## array = array-open [ array-values ] ws-comment-newline array-close
  ## ```
  if not receiver.arrayOpen(arrayOpen.span, error):
    ignoreToValueClose(tokens, tkRightSquareBracket, receiver, error)
    return

  var needsComma = false # upstream's `State`: NeedsValue (false) or NeedsComma
  while true:
    let next = tokens.nextToken()
    if next.isNone: break
    let currentToken = next.get
    case currentToken.kind
    of tkComment:
      onComment(tokens, currentToken, receiver, error)
    of tkWhitespace:
      receiver.whitespace(currentToken.span, error)
    of tkNewline:
      receiver.newline(currentToken.span, error)
    of tkEof:
      break
    of tkComma:
      if not needsComma:
        error(newParseError("extra comma in array")
          .withContext(arrayOpen.span)
          .withExpected([description("value")])
          .withUnexpected(currentToken.span))
        receiver.errorEvent(currentToken.span, error)
      else:
        receiver.valueSep(currentToken.span, error)
        needsComma = false
    of tkEquals:
      error(newParseError("unexpected `=` in array")
        .withContext(arrayOpen.span)
        .withExpected([description("value"), literal("]")])
        .withUnexpected(currentToken.span))
      receiver.errorEvent(currentToken.span, error)
    of tkLeftCurlyBracket:
      missingComma(tokens, needsComma, arrayOpen, currentToken, receiver, error)
      onInlineTableOpen(tokens, currentToken, receiver, error)
      needsComma = true
    of tkRightCurlyBracket:
      missingComma(tokens, needsComma, arrayOpen, currentToken, receiver, error)
      error(newParseError("missing inline table opening")
        .withContext(currentToken.span)
        .withExpected([literal("{")])
        .withUnexpected(currentToken.span.before))

      discard receiver.inlineTableOpen(currentToken.span.before, error)
      receiver.inlineTableClose(currentToken.span, error)

      needsComma = true
    of tkLeftSquareBracket:
      missingComma(tokens, needsComma, arrayOpen, currentToken, receiver, error)
      onArrayOpen(tokens, currentToken, receiver, error)
      needsComma = true
    of tkRightSquareBracket:
      receiver.arrayClose(currentToken.span, error)
      return
    of tkLiteralString, tkBasicString, tkMlLiteralString, tkMlBasicString, tkDot, tkAtom:
      missingComma(tokens, needsComma, arrayOpen, currentToken, receiver, error)
      onScalar(tokens, currentToken, receiver, error)
      needsComma = true

  let previousSpan = tokens.previousContentSpan
  error(newParseError("unclosed array")
    .withContext(arrayOpen.span)
    .withExpected([literal("]")])
    .withUnexpected(previousSpan.after))
  receiver.arrayClose(previousSpan.after, error)

type InlineState = enum
  isNeedsKey, isNeedsEquals, isNeedsValue, isNeedsComma

func expected(state: InlineState): seq[Expected] =
  case state
  of isNeedsKey: @[description("key")]
  of isNeedsEquals: @[literal("=")]
  of isNeedsValue: @[description("value")]
  of isNeedsComma: @[literal(",")]

proc onInlineTableOpen(tokens: var Stream, inlineTableOpen: Token, receiver: EventReceiver,
                       error: ErrorSink) =
  ## ```bnf
  ## inline-table = inline-table-open [ inline-table-keyvals ] inline-table-close
  ## inline-table-keyvals = keyval [ inline-table-sep inline-table-keyvals ]
  ## ```
  if not receiver.inlineTableOpen(inlineTableOpen.span, error):
    ignoreToValueClose(tokens, tkRightCurlyBracket, receiver, error)
    return

  var state = isNeedsKey
  while true:
    let next = tokens.nextToken()
    if next.isNone: break
    let currentToken = next.get
    case currentToken.kind
    of tkComment:
      onComment(tokens, currentToken, receiver, error)
    of tkWhitespace:
      receiver.whitespace(currentToken.span, error)
    of tkNewline:
      receiver.newline(currentToken.span, error)
    of tkEof:
      break
    of tkComma:
      case state
      of isNeedsKey, isNeedsEquals, isNeedsValue:
        error(newParseError("extra comma in inline table")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        receiver.errorEvent(currentToken.span, error)
      of isNeedsComma:
        receiver.valueSep(currentToken.span, error)
        state = isNeedsKey
    of tkEquals:
      case state
      of isNeedsKey:
        receiver.simpleKey(currentToken.span.before, none(Encoding), error)
        receiver.keyValSep(currentToken.span, error)
        state = isNeedsValue
      of isNeedsEquals:
        receiver.keyValSep(currentToken.span, error)
        state = isNeedsValue
      of isNeedsValue, isNeedsComma:
        error(newParseError("extra assignment between key-value pairs")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        receiver.errorEvent(currentToken.span, error)
    of tkLeftCurlyBracket:
      case state
      of isNeedsKey, isNeedsComma:
        error(newParseError("missing key for inline table element")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        receiver.errorEvent(currentToken.span, error)
        ignoreToValueClose(tokens, tkRightCurlyBracket, receiver, error)
      of isNeedsEquals:
        error(newParseError("missing assignment between key-value pairs")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        onInlineTableOpen(tokens, currentToken, receiver, error)
        state = isNeedsComma
      of isNeedsValue:
        onInlineTableOpen(tokens, currentToken, receiver, error)
        state = isNeedsComma
    of tkRightCurlyBracket:
      case state
      of isNeedsKey, isNeedsComma: discard
      of isNeedsEquals:
        receiver.keyValSep(currentToken.span.before, error)
        receiver.scalar(currentToken.span.before, some(enLiteralString), error)
      of isNeedsValue:
        receiver.scalar(currentToken.span.before, some(enLiteralString), error)
      receiver.inlineTableClose(currentToken.span, error)
      return
    of tkLeftSquareBracket:
      case state
      of isNeedsKey, isNeedsComma:
        error(newParseError("missing key for inline table element")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        receiver.errorEvent(currentToken.span, error)
        ignoreToValueClose(tokens, tkRightSquareBracket, receiver, error)
      of isNeedsEquals:
        error(newParseError("missing assignment between key-value pairs")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        onArrayOpen(tokens, currentToken, receiver, error)
        state = isNeedsComma
      of isNeedsValue:
        onArrayOpen(tokens, currentToken, receiver, error)
        state = isNeedsComma
    of tkRightSquareBracket:
      case state
      of isNeedsKey, isNeedsEquals, isNeedsComma:
        error(newParseError("invalid inline table element")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        receiver.errorEvent(currentToken.span, error)
      of isNeedsValue:
        error(newParseError("missing array opening")
          .withContext(currentToken.span)
          .withExpected([literal("[")])
          .withUnexpected(currentToken.span.before))
        discard receiver.arrayOpen(currentToken.span.before, error)
        receiver.arrayClose(currentToken.span, error)
        state = isNeedsComma
    of tkLiteralString, tkBasicString, tkMlLiteralString, tkMlBasicString, tkDot, tkAtom:
      case state
      of isNeedsKey, isNeedsComma:
        if state == isNeedsComma:
          error(newParseError("missing comma between key-value pairs")
            .withContext(inlineTableOpen.span)
            .withExpected(state.expected)
            .withUnexpected(currentToken.span.before))
        if currentToken.kind == tkDot:
          receiver.simpleKey(currentToken.span.before, currentToken.kind.encoding, error)
          seek(tokens, -1)
        else:
          receiver.simpleKey(currentToken.span, currentToken.kind.encoding, error)
        discard optDotKeys(tokens, receiver, error)
        state = isNeedsEquals
      of isNeedsEquals:
        error(newParseError("missing assignment between key-value pairs")
          .withContext(inlineTableOpen.span)
          .withExpected(state.expected)
          .withUnexpected(currentToken.span.before))
        onScalar(tokens, currentToken, receiver, error)
        state = isNeedsComma
      of isNeedsValue:
        onScalar(tokens, currentToken, receiver, error)
        state = isNeedsComma

  let previousSpan = tokens.previousContentSpan
  case state
  of isNeedsKey, isNeedsComma: discard
  of isNeedsEquals:
    receiver.keyValSep(previousSpan.after, error)
    receiver.scalar(previousSpan.after, some(enLiteralString), error)
  of isNeedsValue:
    receiver.scalar(previousSpan.after, some(enLiteralString), error)
  error(newParseError("unclosed inline table")
    .withContext(inlineTableOpen.span)
    .withExpected([literal("}")])
    .withUnexpected(previousSpan.after))
  receiver.inlineTableClose(previousSpan.after, error)

proc optWhitespace(tokens: var Stream, receiver: EventReceiver, error: ErrorSink) =
  let wsToken = tokens.nextTokenIf({tkWhitespace})
  if wsToken.isSome:
    receiver.whitespace(wsToken.get.span, error)

proc wsCommentNewline(tokens: var Stream, receiver: EventReceiver, error: ErrorSink) =
  ## ```bnf
  ## ws-comment-newline = *( wschar / [ comment ] newline )
  ## ```
  var first = none(Span)
  while true:
    let next = tokens.nextToken()
    if next.isNone: break
    let currentToken = next.get
    if first.isNone: first = some(currentToken.span)
    case currentToken.kind
    of tkDot, tkEquals, tkComma, tkLeftSquareBracket, tkRightSquareBracket,
       tkLeftCurlyBracket, tkRightCurlyBracket, tkLiteralString, tkBasicString,
       tkMlLiteralString, tkMlBasicString, tkAtom:
      let context = first.get.append(currentToken.span)
      error(newParseError("unexpected key or value")
        .withContext(context)
        .withExpected([literal("\n"), literal("#")])
        .withUnexpected(currentToken.span.before))

      receiver.errorEvent(currentToken.span, error)
      ignoreToNewline(tokens, receiver, error)
      break
    of tkComment:
      onComment(tokens, currentToken, receiver, error)
      break
    of tkWhitespace:
      receiver.whitespace(currentToken.span, error)
      continue
    of tkNewline:
      receiver.newline(currentToken.span, error)
      break
    of tkEof:
      break

proc onComment(tokens: var Stream, commentToken: Token, receiver: EventReceiver,
               error: ErrorSink) =
  ## Start `comment newline`
  receiver.comment(commentToken.span, error)

  let next = tokens.nextToken()
  if next.isNone: return
  let currentToken = next.get
  case currentToken.kind
  of tkDot, tkEquals, tkComma, tkLeftSquareBracket, tkRightSquareBracket,
     tkLeftCurlyBracket, tkRightCurlyBracket, tkWhitespace, tkComment, tkLiteralString,
     tkBasicString, tkMlLiteralString, tkMlBasicString, tkAtom:
    let context = commentToken.span.append(currentToken.span)
    error(newParseError("unexpected content between comment and newline")
      .withContext(context)
      .withExpected([literal("\n")])
      .withUnexpected(currentToken.span.before))

    receiver.errorEvent(currentToken.span, error)
    ignoreToNewline(tokens, receiver, error)
  of tkNewline:
    receiver.newline(currentToken.span, error)
  of tkEof: discard

proc eof(tokens: var Stream, receiver: EventReceiver, error: ErrorSink) =
  let next = tokens.nextToken()
  if next.isNone: return
  let currentToken = next.get

  case currentToken.kind
  of tkEof: discard
  of tkDot, tkEquals, tkComma, tkLeftSquareBracket, tkRightSquareBracket,
     tkLeftCurlyBracket, tkRightCurlyBracket, tkLiteralString, tkBasicString,
     tkMlLiteralString, tkMlBasicString, tkAtom, tkComment, tkWhitespace, tkNewline:
    error(newParseError("unexpected content")
      .withContext(currentToken.span)
      .withExpected([])
      .withUnexpected(currentToken.span.before))

    receiver.errorEvent(currentToken.span, error)
    while true:
      let next = tokens.nextToken()
      if next.isNone: break
      if next.get.kind == tkEof: continue
      receiver.errorEvent(next.get.span, error)

proc ignoreToNewline(tokens: var Stream, receiver: EventReceiver, error: ErrorSink) =
  while true:
    let next = tokens.nextToken()
    if next.isNone: break
    let currentToken = next.get
    case currentToken.kind
    of tkDot, tkEquals, tkComma, tkLeftSquareBracket, tkRightSquareBracket,
       tkLeftCurlyBracket, tkRightCurlyBracket, tkLiteralString, tkBasicString,
       tkMlLiteralString, tkMlBasicString, tkAtom:
      receiver.errorEvent(currentToken.span, error)
    of tkComment:
      onComment(tokens, currentToken, receiver, error)
      break
    of tkWhitespace:
      receiver.whitespace(currentToken.span, error)
    of tkNewline:
      receiver.newline(currentToken.span, error)
      break
    of tkEof:
      break

proc ignoreToValueClose(tokens: var Stream, closingKind: TokenKind, receiver: EventReceiver,
                        error: ErrorSink) =
  var arrayCount = 0
  var inlineTableCount = 0
  while true:
    let next = tokens.nextToken()
    if next.isNone: break
    let currentToken = next.get
    case currentToken.kind
    of tkDot, tkEquals, tkComma, tkLiteralString, tkBasicString, tkMlLiteralString,
       tkMlBasicString, tkAtom:
      receiver.errorEvent(currentToken.span, error)
    of tkComment:
      onComment(tokens, currentToken, receiver, error)
    of tkWhitespace:
      receiver.whitespace(currentToken.span, error)
    of tkNewline:
      receiver.newline(currentToken.span, error)
    of tkLeftSquareBracket:
      receiver.errorEvent(currentToken.span, error)
      arrayCount += 1
    of tkRightSquareBracket:
      if arrayCount == 0 and currentToken.kind == closingKind:
        receiver.arrayClose(currentToken.span, error)
        break
      else:
        receiver.errorEvent(currentToken.span, error)
        arrayCount = max(arrayCount - 1, 0)
    of tkLeftCurlyBracket:
      receiver.errorEvent(currentToken.span, error)
      inlineTableCount += 1
    of tkRightCurlyBracket:
      if inlineTableCount == 0 and currentToken.kind == closingKind:
        receiver.inlineTableClose(currentToken.span, error)
        break
      else:
        receiver.errorEvent(currentToken.span, error)
        inlineTableCount = max(inlineTableCount - 1, 0)
    of tkEof:
      break

proc onMissingKey(tokens: var Stream, token: Token, invalidDescription: string,
                  receiver: EventReceiver, error: ErrorSink) =
  error(newParseError(invalidDescription)
    .withContext(token.span)
    .withExpected([description("key")])
    .withUnexpected(token.span.before))

  if token.kind == tkEof:
    discard
  elif token.kind == tkNewline:
    receiver.newline(token.span, error)
  elif token.kind == tkComment:
    onComment(tokens, token, receiver, error)
  else:
    receiver.errorEvent(token.span, error)

proc onMissingExpressionKey(tokens: var Stream, token: Token, receiver: EventReceiver,
                            error: ErrorSink) =
  error(newParseError("invalid key-value pair")
    .withContext(token.span)
    .withExpected([description("key")])
    .withUnexpected(token.span.before))

  receiver.errorEvent(token.span, error)
  ignoreToNewline(tokens, receiver, error)

proc onMissingStdTable(tokens: var Stream, token: Token, receiver: EventReceiver,
                       error: ErrorSink) =
  error(newParseError("missing table open")
    .withContext(token.span)
    .withExpected([literal("[")])
    .withUnexpected(token.span.before))

  receiver.errorEvent(token.span, error)
  ignoreToNewline(tokens, receiver, error)
