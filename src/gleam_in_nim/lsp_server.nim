# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: The rust-analyzer developers
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate lsp-server
# 0.10.0 (MIT OR Apache-2.0, used here under Apache-2.0), the version in the
# lock file of the reference compiler: src/msg.rs (messages and how they are
# framed on the wire), src/lib.rs (`Connection`, the handshake and
# `handle_shutdown`), src/stdio.rs (the transport over standard input and
# output) and src/error.rs.
# https://github.com/rust-lang/rust-analyzer/tree/master/lib/lsp-server
#
# What differs from the crate: a channel is an object with `send`, `recv` and
# `recvTimeout` methods, with two kinds: in memory (`Connection.memory`, for
# tests, one thread) and threads over two streams (`Connection.stdio`). The
# JSON values are std/json nodes; they are written as serde_json writes a
# `Value` (keys sorted), and a float in one raises, as no message the server
# writes holds one. The texts of errors are shorter: they do not print the
# message (its `Debug`), nor serde's error.

## The messages of the Language Server Protocol, on the wire and in channels.
import std/[algorithm, deques, json, monotimes, options, os, streams, strutils, times, unicode]

type
  RequestIdKind* = enum
    ## `IdRepr`: a request id is an `i32` or a string.
    riInt, riString
  RequestId* = object
    case kind*: RequestIdKind
    of riInt: vInt*: int32
    of riString: vString*: string

  Request* = object
    id*: RequestId
    `method`*: string
    params*: JsonNode ## JSON `null` when absent

  ResponseError* = object
    code*: int32
    message*: string
    data*: Option[JsonNode]

  Response* = object
    id*: RequestId
    case isOk*: bool
    of true: result*: JsonNode
    of false: error*: ResponseError

  Notification* = object
    `method`*: string
    params*: JsonNode

  MessageKind* = enum
    mkRequest, mkResponse, mkNotification
  Message* = object
    case kind*: MessageKind
    of mkRequest: vRequest*: Request
    of mkResponse: vResponse*: Response
    of mkNotification: vNotification*: Notification

  ErrorCode* = enum
    ## The codes of JSON-RPC and of the protocol.
    ecRequestFailed = -32803, ecServerCancelled = -32802, ecContentModified = -32801,
    ecRequestCanceled = -32800, ecParseError = -32700, ecInternalError = -32603,
    ecInvalidParams = -32602, ecMethodNotFound = -32601, ecInvalidRequest = -32600,
    ecServerErrorStart = -32099, ecServerNotInitialized = -32002,
    ecUnknownErrorCode = -32001, ecServerErrorEnd = -32000

  ProtocolError* = object of CatchableError
    ## `ProtocolError`: its message, and whether the channel is disconnected.
    channelIsDisconnected*: bool

  InvalidData* = object of IOError
    ## `io::ErrorKind::InvalidData`: the input is not a framed LSP message.

  RecvDisconnected* = object of CatchableError
    ## A channel with no sender left.

proc requestId*(id: int32): RequestId = RequestId(kind: riInt, vInt: id)
proc requestId*(id: string): RequestId = RequestId(kind: riString, vString: id)

proc `==`*(a, b: RequestId): bool =
  a.kind == b.kind and (if a.kind == riInt: a.vInt == b.vInt else: a.vString == b.vString)

proc `$`*(id: RequestId): string =
  ## `Display`: a string id is quoted, so `92` and `"92"` differ.
  case id.kind
  of riInt: $id.vInt
  of riString: escapeJson(id.vString)

proc toMessage*(r: Request): Message = Message(kind: mkRequest, vRequest: r)
proc toMessage*(r: Response): Message = Message(kind: mkResponse, vResponse: r)
proc toMessage*(n: Notification): Message = Message(kind: mkNotification, vNotification: n)

proc newOk*(id: RequestId, value: JsonNode): Response =
  Response(id: id, isOk: true, result: value)

proc newErr*(id: RequestId, code: int32, message: string): Response =
  Response(id: id, isOk: false, error: ResponseError(code: code, message: message))

proc isShutdown*(r: Request): bool = r.`method` == "shutdown"
proc isInitialize*(r: Request): bool = r.`method` == "initialize"
proc isExit*(n: Notification): bool = n.`method` == "exit"
proc isInitialized*(n: Notification): bool = n.`method` == "initialized"

# --- JSON, as serde reads and writes these types ------------------------------

proc invalidData(msg: string): ref InvalidData = newException(InvalidData, msg)

proc readId(node: JsonNode): Option[RequestId] =
  ## `IdRepr` is untagged: an integer that fits an `i32`, or a string.
  if node.isNil: return none(RequestId)
  case node.kind
  of JInt:
    let n = node.getBiggestInt
    if n >= int32.low and n <= int32.high: some(requestId(int32(n)))
    else: none(RequestId)
  of JString: some(requestId(node.getStr))
  else: none(RequestId)

proc params(node: JsonNode): JsonNode =
  ## `#[serde(default)]`: absent params are `null`.
  if node.hasKey("params"): node["params"] else: newJNull()

proc messageFromJson*(node: JsonNode): Message =
  ## `Message` is untagged: a request, else a response, else a notification.
  if node.kind != JObject:
    raise invalidData("malformed LSP payload")
  let id = readId(node.getOrDefault("id"))
  let meth = node.getOrDefault("method")
  let hasMethod = not meth.isNil and meth.kind == JString
  if id.isSome and hasMethod:
    return toMessage(Request(id: id.get, `method`: meth.getStr, params: params(node)))
  if id.isSome:
    let hasResult = node.hasKey("result")
    let hasError = node.hasKey("error")
    if hasResult != hasError:
      if hasResult:
        return toMessage(newOk(id.get, node["result"]))
      let e = node["error"]
      let code = e.getOrDefault("code")
      let message = e.getOrDefault("message")
      if e.kind == JObject and not code.isNil and code.kind == JInt and
          code.getBiggestInt >= int32.low and code.getBiggestInt <= int32.high and
          not message.isNil and message.kind == JString:
        let data = e.getOrDefault("data")
        return toMessage(Response(id: id.get, isOk: false, error: ResponseError(
          code: int32(code.getBiggestInt), message: message.getStr,
          data: (if data.isNil or data.kind == JNull: none(JsonNode) else: some(data)))))
  if hasMethod:
    return toMessage(Notification(`method`: meth.getStr, params: params(node)))
  raise invalidData("malformed LSP payload")

func serdeString(s: string, into: var string) =
  const hex = "0123456789abcdef"
  into.add '"'
  for c in s:
    case c
    of '"': into.add "\\\""
    of '\\': into.add "\\\\"
    of '\b': into.add "\\b"
    of '\f': into.add "\\f"
    of '\n': into.add "\\n"
    of '\r': into.add "\\r"
    of '\t': into.add "\\t"
    of '\x00' .. '\x07', '\x0B', '\x0E' .. '\x1F':
      into.add "\\u00"
      into.add hex[ord(c) shr 4]
      into.add hex[ord(c) and 15]
    else: into.add c
  into.add '"'

proc serdeValue*(node: JsonNode, into: var string) =
  ## A `serde_json::Value` as `to_string` writes it: compact, the keys of an
  ## object sorted (a `BTreeMap`).
  case node.kind
  of JNull: into.add "null"
  of JBool: into.add $node.getBool
  of JInt: into.add $node.getBiggestInt
  of JFloat: raiseAssert "no message the server writes holds a float"
  of JString: serdeString(node.getStr, into)
  of JArray:
    into.add '['
    for i, item in node.elems:
      if i > 0: into.add ','
      serdeValue(item, into)
    into.add ']'
  of JObject:
    var keys: seq[string]
    for key in node.keys: keys.add key
    keys.sort(system.cmp[string])
    into.add '{'
    for i, key in keys:
      if i > 0: into.add ','
      serdeString(key, into)
      into.add ':'
      serdeValue(node[key], into)
    into.add '}'

proc serdeValue*(node: JsonNode): string = serdeValue(node, result)

proc writeId(id: RequestId, into: var string) =
  case id.kind
  of riInt: into.add $id.vInt
  of riString: serdeString(id.vString, into)

proc toText*(m: Message, jsonrpc = true): string =
  ## The JSON text `Message::write` frames: `jsonrpc` first, then the fields of
  ## the message in their order. Without `jsonrpc`, `serde_json::to_string`
  ## of the message.
  result = if jsonrpc: "{\"jsonrpc\":\"2.0\"," else: "{"
  case m.kind
  of mkRequest:
    result.add "\"id\":"
    writeId(m.vRequest.id, result)
    result.add ",\"method\":"
    serdeString(m.vRequest.`method`, result)
    if m.vRequest.params.kind != JNull:
      result.add ",\"params\":"
      serdeValue(m.vRequest.params, result)
  of mkResponse:
    result.add "\"id\":"
    writeId(m.vResponse.id, result)
    if m.vResponse.isOk:
      result.add ",\"result\":"
      serdeValue(m.vResponse.result, result)
    else:
      let e = m.vResponse.error
      result.add ",\"error\":{\"code\":" & $e.code & ",\"message\":"
      serdeString(e.message, result)
      if e.data.isSome:
        result.add ",\"data\":"
        serdeValue(e.data.get, result)
      result.add '}'
  of mkNotification:
    result.add "\"method\":"
    serdeString(m.vNotification.`method`, result)
    if m.vNotification.params.kind != JNull:
      result.add ",\"params\":"
      serdeValue(m.vNotification.params, result)
  result.add '}'

# --- framing -----------------------------------------------------------------

proc readLineCrLf(input: Stream, line: var string): bool =
  ## `BufRead::read_line`: up to and with a `\n`; false at the end.
  line.setLen 0
  while not input.atEnd:
    let c = input.readChar
    line.add c
    if c == '\n': return true
  line.len > 0

proc readMsgText*(input: Stream): Option[string] =
  ## `read_msg_text`: the headers, then `Content-Length` bytes.
  var size = none(int)
  var buf: string
  while true:
    if not readLineCrLf(input, buf):
      return none(string)
    if not buf.endsWith("\r\n"):
      raise invalidData("malformed header: " & escapeJson(buf))
    let line = buf[0 ..< buf.len - 2]
    if line.len == 0:
      break
    let colon = line.find(": ")
    if colon < 0:
      raise invalidData("malformed header: " & escapeJson(line))
    let name = line[0 ..< colon]
    let value = line[colon + 2 .. ^1]
    if cmpIgnoreCase(name, "Content-Length") == 0:
      if value.len == 0 or not value.allCharsInSet(Digits):
        raise invalidData("invalid digit found in string")
      try:
        size = some(parseInt(value))
      except ValueError:
        raise invalidData("number too large to fit in target type")
  if size.isNone:
    raise invalidData("no Content-Length")
  var text = newString(size.get)
  if size.get > 0 and input.readData(text[0].addr, size.get) != size.get:
    raise newException(IOError, "failed to fill whole buffer")
  if validateUtf8(text) >= 0:
    raise invalidData("invalid utf-8 sequence")
  some(text)

proc read*(input: Stream): Option[Message] =
  ## `Message::read`: the next message, or none at the end of the input.
  let text = readMsgText(input)
  if text.isNone: return none(Message)
  let node =
    try: parseJson(text.get)
    except JsonParsingError: raise invalidData("malformed LSP payload: " & escapeJson(text.get))
  some(messageFromJson(node))

proc write*(m: Message, output: Stream) =
  ## `Message::write`: the text with its `Content-Length` header.
  let text = toText(m)
  output.write "Content-Length: " & $text.len & "\r\n\r\n"
  output.write text
  output.flush()

# --- channels ----------------------------------------------------------------

type
  Sender* = ref object of RootObj
  Receiver* = ref object of RootObj

method send*(s: Sender, m: Message) {.base.} = raiseAssert "abstract"
method recv*(r: Receiver): Message {.base.} =
  ## Waits for the next message; `RecvDisconnected` when none can come.
  raiseAssert "abstract"
method recvTimeout*(r: Receiver, timeout: Duration): Option[Message] {.base.} =
  ## Waits at most `timeout`; none when it passes. `RecvDisconnected` when no
  ## message can come.
  raiseAssert "abstract"

type
  Queue* = ref object
    ## A channel in memory, for one thread.
    messages*: Deque[Message]
  MemorySender = ref object of Sender
    queue: Queue
  MemoryReceiver = ref object of Receiver
    queue: Queue

method send*(s: MemorySender, m: Message) = s.queue.messages.addLast m

method recv*(r: MemoryReceiver): Message =
  # One thread: an empty queue would wait for ever.
  if r.queue.messages.len == 0:
    raise newException(RecvDisconnected, "receiving on an empty and disconnected channel")
  r.queue.messages.popFirst

method recvTimeout*(r: MemoryReceiver, timeout: Duration): Option[Message] =
  # One thread: nothing comes while it waits.
  if r.queue.messages.len == 0: none(Message) else: some(r.queue.messages.popFirst)

type
  Connection* = object
    ## A pair of channels of LSP messages.
    sender*: Sender
    receiver*: Receiver

proc memory*(_: typedesc[Connection]): (Connection, Connection) =
  ## Two connected connections, for tests.
  let one = Queue(messages: initDeque[Message]())
  let two = Queue(messages: initDeque[Message]())
  (Connection(sender: MemorySender(queue: one), receiver: MemoryReceiver(queue: two)),
   Connection(sender: MemorySender(queue: two), receiver: MemoryReceiver(queue: one)))

proc memoryQueues*(c: Connection): tuple[incoming, outgoing: Queue] =
  ## The queues of a connection made by `memory`, for a test to fill and read.
  (MemoryReceiver(c.receiver).queue, MemorySender(c.sender).queue)

# --- over standard input and output -------------------------------------------

type
  Wire = object
    ## Text of messages between threads: a `Message` holds refs.
    text: string
    closed: bool
  ThreadSender = ref object of Sender
    channel: ptr Channel[Wire]
  ThreadReceiver = ref object of Receiver
    channel: ptr Channel[Wire]
    disconnected: bool
  IoThreads* = ref object
    reader: Thread[ptr Channel[Wire]]
    writer: Thread[ptr Channel[Wire]]
    incoming, outgoing: ptr Channel[Wire]

proc decode(r: ThreadReceiver, wire: Wire): Message =
  if wire.closed:
    r.disconnected = true
    raise newException(RecvDisconnected, "receiving on an empty and disconnected channel")
  messageFromJson(parseJson(wire.text))

method send*(s: ThreadSender, m: Message) = s.channel[].send Wire(text: toText(m))

method recv*(r: ThreadReceiver): Message =
  if r.disconnected:
    raise newException(RecvDisconnected, "receiving on an empty and disconnected channel")
  r.decode(r.channel[].recv)

method recvTimeout*(r: ThreadReceiver, timeout: Duration): Option[Message] =
  if r.disconnected:
    raise newException(RecvDisconnected, "receiving on an empty and disconnected channel")
  let deadline = getMonoTime() + timeout
  while true:
    let (ok, wire) = r.channel[].tryRecv
    if ok: return some(r.decode(wire))
    if getMonoTime() >= deadline: return none(Message)
    sleep 1

proc readerLoop(channel: ptr Channel[Wire]) {.thread.} =
  let input = newFileStream(stdin)
  try:
    while true:
      let text = readMsgText(input)
      if text.isNone: break
      let message = messageFromJson(parseJson(text.get))
      channel[].send Wire(text: text.get)
      if message.kind == mkNotification and message.vNotification.isExit:
        break
  except CatchableError as error:
    stderr.writeLine "language server: " & error.msg
  channel[].send Wire(closed: true)

proc writerLoop(channel: ptr Channel[Wire]) {.thread.} =
  while true:
    let wire = channel[].recv
    if wire.closed: break
    stdout.write "Content-Length: " & $wire.text.len & "\r\n\r\n"
    stdout.write wire.text
    stdout.flushFile()

proc stdio*(_: typedesc[Connection]): (Connection, IoThreads) =
  ## A connection over standard input and output, for a real server.
  var threads = IoThreads(
    incoming: cast[ptr Channel[Wire]](allocShared0(sizeof(Channel[Wire]))),
    outgoing: cast[ptr Channel[Wire]](allocShared0(sizeof(Channel[Wire]))))
  threads.incoming[].open()
  threads.outgoing[].open()
  createThread(threads.reader, readerLoop, threads.incoming)
  createThread(threads.writer, writerLoop, threads.outgoing)
  (Connection(sender: ThreadSender(channel: threads.outgoing),
              receiver: ThreadReceiver(channel: threads.incoming)), threads)

proc join*(threads: IoThreads) =
  ## Waits for the reader, then lets the writer finish what it was given.
  joinThread(threads.reader)
  threads.outgoing[].send Wire(closed: true)
  joinThread(threads.writer)
  threads.incoming[].close()
  threads.outgoing[].close()
  deallocShared(threads.incoming)
  deallocShared(threads.outgoing)

# --- the handshake and the shutdown --------------------------------------------

proc protocolError(msg: string, disconnected = false): ref ProtocolError =
  result = newException(ProtocolError, msg)
  result.channelIsDisconnected = disconnected

proc initializeStart*(c: Connection): (RequestId, JsonNode) =
  ## Waits for the `initialize` request; answers any other request with
  ## `ServerNotInitialized` and skips notifications other than `exit`.
  while true:
    let message =
      try:
        c.receiver.recvTimeout(initDuration(seconds = 1))
      except RecvDisconnected:
        raise protocolError("disconnected channel", disconnected = true)
    if message.isNone: continue
    let m = message.get
    case m.kind
    of mkRequest:
      if m.vRequest.isInitialize:
        return (m.vRequest.id, m.vRequest.params)
      c.sender.send toMessage(newErr(m.vRequest.id, int32(ecServerNotInitialized),
        "expected initialize request, got " & m.vRequest.`method`))
    of mkNotification:
      if not m.vNotification.isExit: continue
      raise protocolError("expected initialize request, got exit")
    of mkResponse:
      raise protocolError("expected initialize request, got a response")

proc initializeFinish*(c: Connection, id: RequestId, initializeResult: JsonNode) =
  ## Answers `initialize` and waits for the `initialized` notification.
  c.sender.send toMessage(newOk(id, initializeResult))
  let m =
    try: c.receiver.recv
    except RecvDisconnected: raise protocolError("disconnected channel", disconnected = true)
  if not (m.kind == mkNotification and m.vNotification.isInitialized):
    raise protocolError("expected initialized notification")

proc handleShutdown*(c: Connection, request: Request): bool =
  ## Whether `request` is `shutdown`; then answers it and waits up to 30
  ## seconds for `exit`.
  if not request.isShutdown:
    return false
  c.sender.send toMessage(newOk(request.id, newJNull()))
  let message =
    try:
      c.receiver.recvTimeout(initDuration(seconds = 30))
    except RecvDisconnected:
      raise protocolError("channel disconnected waiting for exit notification")
  if message.isNone:
    raise protocolError("timed out waiting for exit notification")
  let m = message.get
  if not (m.kind == mkNotification and m.vNotification.isExit):
    raise protocolError("unexpected message during shutdown")
  true
