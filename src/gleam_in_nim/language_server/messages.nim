## port-of: language-server/src/messages.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
#
# What differs from upstream: a request keeps its parameters as JSON, where
# upstream deserialises them into their `lsp_types` struct when it reads the
# message (and panics when they do not fit). The router reads them when it
# handles the request. A notification's parameters are read here, as upstream
# does: the fields the server uses must be there with the right type, or
# `LspCastFailure` is raised (upstream panics, "cast notification"); fields it
# does not use are not checked, but every URL in them must parse (`UrlError`).

## The messages a language server reads, and the buffer that groups them.
import std/[json, options, times]
import ../[error, lsp_server, url]

type
  RequestKind* = enum
    rqFormat, rqHover, rqGoToDefinition, rqGoToTypeDefinition, rqCompletion,
    rqCodeAction, rqSignatureHelp, rqDocumentSymbol, rqFoldingRange, rqPrepareRename,
    rqRename, rqFindReferences, rqDocumentHighlight, rqRenameFiles

  LspRequest* = object
    ## `Request`: which request, and its parameters as JSON.
    kind*: RequestKind
    params*: JsonNode

  NotificationKind* = enum
    nkSourceFileChangedInMemory ## A Gleam file has been modified in memory, and the new text is provided.
    nkSourceFileOpened ## A Gleam file has been opened in the editor.
    nkSourceFileClosed ## A Gleam file has been closed in the editor.
    nkSourceFileSaved ## A gleam file has been saved to disk
    nkConfigFileChanged ## gleam.toml has changed.
    nkCompilePlease ## It's time to compile all open projects.

  LspNotification* = object
    kind*: NotificationKind
    path*: string ## all but `CompilePlease`
    text*: string ## `SourceFileChangedInMemory` and `SourceFileOpened`

  LspMessageKind* = enum
    lmRequest, lmNotification
  LspMessage* = object
    case kind*: LspMessageKind
    of lmRequest:
      id*: RequestId
      request*: LspRequest
    of lmNotification:
      notification*: LspNotification

  NextKind* = enum
    nxMorePlease, nxHandle, nxStop
  Next* = object
    case kind*: NextKind
    of nxHandle: messages*: seq[LspMessage]
    else: discard

  LspCastFailure* = object of CatchableError
    ## The parameters of a notification do not fit its type (upstream panics).

const requestMethods = {
  "textDocument/formatting": rqFormat,
  "textDocument/hover": rqHover,
  "textDocument/definition": rqGoToDefinition,
  "textDocument/completion": rqCompletion,
  "textDocument/codeAction": rqCodeAction,
  "textDocument/signatureHelp": rqSignatureHelp,
  "textDocument/documentSymbol": rqDocumentSymbol,
  "textDocument/foldingRange": rqFoldingRange,
  "textDocument/rename": rqRename,
  "textDocument/prepareRename": rqPrepareRename,
  "textDocument/typeDefinition": rqGoToTypeDefinition,
  "textDocument/references": rqFindReferences,
  "textDocument/documentHighlight": rqDocumentHighlight,
  "workspace/willRenameFiles": rqRenameFiles,
}

proc extract(request: Request): Option[LspMessage] =
  ## `Request::extract`
  for (meth, kind) in requestMethods:
    if request.`method` == meth:
      return some(LspMessage(kind: lmRequest, id: request.id,
                             request: LspRequest(kind: kind, params: request.params)))
  none(LspMessage)

# --- reading the parameters of a notification ---------------------------------

proc castFailure(meth: string): ref LspCastFailure =
  newException(LspCastFailure, "cast notification: " & meth)

proc field(node: JsonNode, name: string, kind: JsonNodeKind, meth: string): JsonNode =
  ## A field the struct requires, with its JSON kind.
  if node.isNil or node.kind != JObject or not node.hasKey(name) or node[name].kind != kind:
    raise castFailure(meth)
  node[name]

proc uriField(node: JsonNode, meth: string): string =
  ## A `uri` field: a string that parses as a URL.
  result = field(node, "uri", JString, meth).getStr
  checkParses(result)

proc checkI32(node: JsonNode, meth: string) =
  if node.getBiggestInt < int32.low or node.getBiggestInt > int32.high:
    raise castFailure(meth)

proc isU32(node: JsonNode, name: string): bool =
  node.hasKey(name) and node[name].kind == JInt and
    node[name].getBiggestInt >= 0 and node[name].getBiggestInt <= int64(uint32.high)

proc isPartialChange(change: JsonNode): bool =
  ## `TextDocumentContentChangePartial`: a range of two positions, and maybe
  ## its length.
  let range = change.getOrDefault("range")
  if range.isNil or range.kind != JObject: return false
  for side in ["start", "end"]:
    let position = range.getOrDefault(side)
    if position.isNil or position.kind != JObject or not isU32(position, "line") or
        not isU32(position, "character"):
      return false
  not change.hasKey("rangeLength") or change["rangeLength"].kind == JNull or
    isU32(change, "rangeLength")

proc path(uri: string): string =
  ## `path` in lib.rs: the path of a `file:` URL (upstream panics on any other).
  fileUrlToPath(uri)

proc extract(n: Notification): Option[LspMessage] =
  ## `Notification::extract`
  let meth = n.`method`
  template notification(k: NotificationKind, p: string, t = ""): Option[LspMessage] =
    some(LspMessage(kind: lmNotification,
                    notification: LspNotification(kind: k, path: p, text: t)))
  case meth
  of "textDocument/didOpen":
    let document = field(n.params, "textDocument", JObject, meth)
    let uri = uriField(document, meth)
    discard field(document, "languageId", JString, meth)
    checkI32(field(document, "version", JInt, meth), meth)
    let text = field(document, "text", JString, meth).getStr
    notification(nkSourceFileOpened, path(uri), text)
  of "textDocument/didChange":
    let document = field(n.params, "textDocument", JObject, meth)
    let uri = uriField(document, meth)
    checkI32(field(document, "version", JInt, meth), meth)
    let changes = field(n.params, "contentChanges", JArray, meth)
    # Each change is untagged: a partial change (a valid range) if it can be
    # one, else the whole document.
    var last: JsonNode = nil
    for change in changes:
      let text = field(change, "text", JString, meth)
      last = if isPartialChange(change): nil else: text
    if changes.len == 0 or last.isNil:
      return none(LspMessage)
    notification(nkSourceFileChangedInMemory, path(uri), last.getStr)
  of "textDocument/didSave":
    let document = field(n.params, "textDocument", JObject, meth)
    let uri = uriField(document, meth)
    if n.params.hasKey("text") and n.params["text"].kind notin {JNull, JString}:
      raise castFailure(meth)
    notification(nkSourceFileSaved, path(uri))
  of "textDocument/didClose":
    let document = field(n.params, "textDocument", JObject, meth)
    let uri = uriField(document, meth)
    notification(nkSourceFileClosed, path(uri))
  of "workspace/didChangeWatchedFiles":
    let changes = field(n.params, "changes", JArray, meth)
    var uri = ""
    for change in changes:
      uri = uriField(change, meth)
      let kind = field(change, "type", JInt, meth).getBiggestInt
      if kind notin 1 .. 3: # `FileChangeType`
        raise castFailure(meth)
    if changes.len == 0:
      return none(LspMessage)
    notification(nkConfigFileChanged, path(uri))
  else:
    none(LspMessage)

# --- the buffer ---------------------------------------------------------------

type
  MessageBuffer* = object
    ## The message buffer pulls messages from the client until one of the following
    ## happens:
    ## - A shutdown request is received.
    ## - A short pause in messages is detected, indicating the programmer has
    ##   stopped typing for a moment and would benefit from feedback.
    ## - A request type message is received, which requires an immediate response.
    messages*: seq[LspMessage]

proc initMessageBuffer*(): MessageBuffer = MessageBuffer(messages: @[])

proc receiveFailed(msg: string): ref CompileFailure =
  compileFailure(Error(kind: ekLspMessageReceiveFailed, vLspMessageReceiveFailed: msg))

proc pushCompilePleaseMessage(self: var MessageBuffer) =
  ## Add a `CompilePlease` message which will prompt the engine to compile
  ## the projects.
  self.messages.add LspMessage(kind: lmNotification,
                               notification: LspNotification(kind: nkCompilePlease))

proc takeMessages(self: var MessageBuffer): seq[LspMessage] =
  result = move self.messages
  self.messages = @[]

proc request(self: var MessageBuffer, r: Request): Next =
  let message = extract(r)
  if message.isNone:
    return Next(kind: nxMorePlease)
  # Compile the code prior to attempting to process the response, to
  # ensure that the response is based on the latest code.
  self.pushCompilePleaseMessage()
  self.messages.add message.get
  Next(kind: nxHandle, messages: self.takeMessages())

proc notification(self: var MessageBuffer, n: Notification): Next =
  # A new notification telling us that an edit has been made, or
  # something along those lines.
  let message = extract(n)
  if message.isSome:
    self.messages.add message.get
  # Ask for more messages (or a pause), at which point we'll start processing.
  Next(kind: nxMorePlease)

proc shutdown(self: var MessageBuffer, connection: Connection, request: Request): bool =
  try:
    connection.handleShutdown(request)
  except ProtocolError as error:
    raise receiveFailed(error.msg)

proc receive*(self: var MessageBuffer, conn: Connection): Next =
  ## The next step: more messages please, messages to handle, or stop.
  ## Raises `CompileFailure` with `LspMessageReceiveFailed`.
  let pause = initDuration(milliseconds = 100)
  # If the buffer is empty, wait indefinitely for the first message.
  # If the buffer is not empty, wait for a short time to see if more messages are
  # coming before processing the ones we have.
  let message =
    try:
      if self.messages.len == 0: some(conn.receiver.recv)
      else: conn.receiver.recvTimeout(pause)
    except RecvDisconnected as error:
      raise receiveFailed(error.msg)
  # If we have not received a message then it means there is a pause in the
  # messages from the client, implying the programmer has stopped typing. Process
  # the currently enqueued messages.
  if message.isNone:
    # A compile please message is added in the instance of this
    # pause of activity so that the client gets feedback on the
    # state of the code as it is now.
    self.pushCompilePleaseMessage()
    return Next(kind: nxHandle, messages: self.takeMessages())
  let m = message.get
  case m.kind
  of mkRequest:
    if self.shutdown(conn, m.vRequest): Next(kind: nxStop)
    else: self.request(m.vRequest)
  # We do not use or expect responses from the client currently.
  of mkResponse: Next(kind: nxMorePlease)
  of mkNotification: self.notification(m.vNotification)
