## port-of: language-server/src/server.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/server.rs.

## The language server itself: it reads the editor's messages, hands each
## request to the engine of the file's project (through the router), and sends
## back the answer, the diagnostics and the messages to show.
##
## - Configuring watching of the `gleam.toml` file.
## - Decoding requests.
## - Encoding responses.
## - Sending diagnostics and messages to the client.
## - Tracking the state of diagnostics and messages.
## - Performing the initialisation handshake.
##
## How this differs from the Rust:
## - The parameters of a request stay JSON until here (messages.nim), and are
##   read by the request that needs them.
## - The answers of the engine are the port's own objects (`Hover`,
##   `CompletionItem`, ...), with paths relative to the project's root; this
##   module writes them as `lsp_types` serialises them: camelCase, absent
##   fields left out, enums as their numbers.
## - An error is the raised `CompileFailure` where upstream returns `Err`.

import std/[json, options, os, sets, strutils, tables]
import ../[diagnostic, format, lsp_server, paths, src_span, url]
from ../error as crateerror import nil
import ./[engine, feedback, files, messages, progress, router]

type
  LanguageServer* = ref object
    initialiseParams*: JsonNode
    connection: Connection
    outsideOfProjectFeedback: FeedbackBookKeeper
    router: Router
    changedProjects: HashSet[string]
    io: FileSystemProxy

  LspLocation = engine.Location
  EngineResponse[T] = engine.Response[T]

  Answer = object
    ## The result of a request: its JSON, or a `ResponseError`.
    isOk: bool
    json: JsonNode
    code: int32
    message: string

func ok(json: JsonNode): Answer = Answer(isOk: true, json: json)

# -- Writing what the engine answers as `lsp_types` serialises it ---------------------

proc pathToUri*(path: string): string =
  ## `path_to_uri`: `file://` and the path, as `Url::parse` writes it.
  const keep = {'a'..'z', 'A'..'Z', '0'..'9', '-', '.', '_', '~', '/', '!', '$', '&', '\'',
                '(', ')', '*', '+', ',', ';', '=', ':', '@', '%', '[', ']', '|', '\\', '^'}
  result = "file://"
  for c in path:
    if c in keep: result.add c
    else: result.add "%" & toHex(ord(c), 2)

proc toJson(p: Position): JsonNode = %*{"line": p.line, "character": p.character}
proc toJson(r: Range): JsonNode = %*{"start": r.start.toJson, "end": r.stop.toJson}
proc toJson(e: TextEdit): JsonNode = %*{"range": e.range.toJson, "newText": e.newText}

proc toJson(edits: seq[TextEdit]): JsonNode =
  result = newJArray()
  for e in edits: result.add e.toJson

proc markdown(value: string): JsonNode = %*{"kind": "markdown", "value": value}

func absolute(engine: LanguageServerEngine, path: string): string =
  if path.isAbsolute: path else: engine.paths.root / path

proc uri(engine: LanguageServerEngine, path: string): string =
  pathToUri(engine.absolute(path))

proc toJson(engine: LanguageServerEngine, l: LspLocation): JsonNode =
  %*{"uri": engine.uri(l.path), "range": l.range.toJson}

proc toJson(h: Hover): JsonNode =
  result = newJObject()
  result["contents"] = if h.markup: markdown(h.contents) else: %h.contents
  if h.range.isSome: result["range"] = h.range.get.toJson

const completionItemKinds = [cikVariable: 6, cikConstant: 21, cikFunction: 3,
  cikEnumMember: 20, cikConstructor: 4, cikClass: 7, cikModule: 9, cikField: 5,
  cikKeyword: 14]

proc toJson(item: CompletionItem): JsonNode =
  result = %*{"label": item.label}
  if item.description.isSome:
    result["labelDetails"] = %*{"description": item.description.get}
  if item.kind.isSome: result["kind"] = %completionItemKinds[item.kind.get]
  if item.detail.isSome: result["detail"] = %item.detail.get
  if item.documentation.isSome: result["documentation"] = markdown(item.documentation.get)
  if item.sortText.isSome: result["sortText"] = %item.sortText.get
  if item.textEdit.isSome: result["textEdit"] = item.textEdit.get.toJson
  if item.additionalTextEdits.isSome:
    result["additionalTextEdits"] = item.additionalTextEdits.get.toJson

proc toJson(engine: LanguageServerEngine, changes: OrderedTable[string, seq[TextEdit]]): JsonNode =
  result = newJObject()
  for path, edits in changes: result[engine.uri(path)] = edits.toJson

proc toJson(engine: LanguageServerEngine, change: DocumentChange): JsonNode =
  case change.kind
  of dcCreateFile:
    # The one file the actions create: never over an existing one.
    %*{"kind": "create", "uri": engine.uri(change.path),
       "options": {"overwrite": false, "ignoreIfExists": true}}
  of dcRenameFile: %*{"kind": "rename", "oldUri": engine.uri(change.path),
                      "newUri": engine.uri(change.newPath)}
  of dcDeleteFile: %*{"kind": "delete", "uri": engine.uri(change.path)}

proc toJson(engine: LanguageServerEngine, action: CodeAction): JsonNode =
  result = %*{"title": action.title}
  if action.kind.isSome: result["kind"] = % $action.kind.get
  var edit = newJObject()
  if action.changes.isSome: edit["changes"] = engine.toJson(action.changes.get)
  if action.documentChanges.isSome:
    var changes = newJArray()
    for change in action.documentChanges.get: changes.add engine.toJson(change)
    edit["documentChanges"] = changes
  result["edit"] = edit
  if action.isPreferred.isSome: result["isPreferred"] = %action.isPreferred.get

proc toJson(engine: LanguageServerEngine, edit: WorkspaceEdit): JsonNode =
  %*{"changes": engine.toJson(edit.changes)}

const symbolKinds = [skClass: 5, skField: 8, skConstructor: 9, skFunction: 12,
                     skConstant: 14, skEnumMember: 22]

proc toJson(symbol: DocumentSymbol): JsonNode =
  result = %*{"name": symbol.name, "kind": symbolKinds[symbol.kind],
              "range": symbol.range.toJson, "selectionRange": symbol.selectionRange.toJson}
  if symbol.detail.isSome: result["detail"] = %symbol.detail.get
  if symbol.deprecatedTag: result["tags"] = %*[1]
  if symbol.children.isSome:
    var children = newJArray()
    for child in symbol.children.get: children.add child.toJson
    result["children"] = children

proc toJson(r: FoldingRange): JsonNode =
  result = %*{"startLine": r.startLine, "endLine": r.endLine}
  if r.kind != frNone: result["kind"] = % $r.kind

proc toJson(help: SignatureHelp): JsonNode =
  var signatures = newJArray()
  for s in help.signatures:
    var parameters = newJArray()
    for p in s.parameters: parameters.add %*{"label": [p.start, p.stop]}
    var signature = %*{"label": s.label, "parameters": parameters}
    if s.documentation.isSome: signature["documentation"] = markdown(s.documentation.get)
    signatures.add signature
  result = %*{"signatures": signatures}
  if help.activeSignature.isSome: result["activeSignature"] = %help.activeSignature.get
  if help.activeParameter.isSome: result["activeParameter"] = %help.activeParameter.get

proc listJson[T](items: seq[T], each: proc (item: T): JsonNode): JsonNode =
  result = newJArray()
  for item in items: result.add each(item)

# -- Diagnostics ------------------------------------------------------------------

proc location(uri: string, range: Range): JsonNode = %*{"uri": uri, "range": range.toJson}

proc relatedInformation(hint: Option[string], extraLabels: seq[ExtraLabel], uri: string,
                        lineNumbers: LineNumbers, range: Range): Option[JsonNode] =
  var related = newJArray()
  # The hint is included as a dedicated diagnostic _and_ the related information
  # to maximize compatibility
  if hint.isSome:
    related.add %*{"message": hint.get, "location": location(uri, range)}
  for extra in extraLabels:
    let message = extra.label.text.get("")
    let location =
      if extra.srcInfo.isSome:
        let (src, path) = extra.srcInfo.get
        location(pathToUri(path), srcSpanToLspRange(extra.label.span, initLineNumbers(src)))
      else:
        location(uri, srcSpanToLspRange(extra.label.span, lineNumbers))
    related.add %*{"location": location, "message": message}
  if related.len == 0: none(JsonNode) else: some(related)

proc diagnosticToLsp*(diagnostic: Diagnostic): seq[JsonNode] =
  let severity = case diagnostic.level
    of Level.Error: 1
    of Level.Warning: 2
  let hint = diagnostic.hint
  var text = diagnostic.title

  if diagnostic.location.isSome and diagnostic.location.get.label.text.isSome:
    let label = diagnostic.location.get.label.text.get
    text.add "\n\n"
    text.add label
    if not (label.endsWith('.') or label.endsWith('?')):
      text.add '.'

  if diagnostic.text.len > 0:
    text.add "\n\n"
    text.add diagnostic.text

  # TODO: Redesign the diagnostic type so that we can be sure there is always
  # a location. Locationless diagnostics would be handled separately.
  doAssert diagnostic.location.isSome, "Diagnostic given to LSP without location"
  let location = diagnostic.location.get
  let lineNumbers = initLineNumbers(location.src)
  let uri = pathToUri(location.path)
  let range = srcSpanToLspRange(location.label.span, lineNumbers)

  var main = %*{"range": range.toJson, "severity": severity, "message": text}
  let related = relatedInformation(hint, location.extraLabels, uri, lineNumbers, range)
  if related.isSome: main["relatedInformation"] = related.get
  result.add main

  if hint.isSome:
    var hintDiagnostic = copy(main)
    hintDiagnostic["severity"] = %4
    hintDiagnostic["message"] = %hint.get
    # Some editors require this kind of "link" to group diagnostics.
    # For example, in Zed "go to next diagnostic" would move you from
    # the warning to the hint in the same location without this.
    hintDiagnostic["relatedInformation"] = %*[{"location": location(uri, range), "message": ""}]
    result.add hintDiagnostic

# -- The server -------------------------------------------------------------------

proc send(self: LanguageServer, message: Message) =
  try:
    self.connection.sender.send message
  except CatchableError as e:
    raise crateerror.compileFailure(crateerror.Error(kind: crateerror.ekLspMessageSendFailed,
                                                     vLspMessageSendFailed: e.msg))

proc publishDiagnostics(self: LanguageServer, diagnostics: Table[string, seq[Diagnostic]]) =
  for path, list in diagnostics:
    var lsp = newJArray()
    for diagnostic in list:
      for d in diagnosticToLsp(diagnostic): lsp.add d
    # Publish the diagnostics
    let params = %*{"uri": pathToUri(path), "diagnostics": lsp}
    self.send toMessage(Notification(`method`: "textDocument/publishDiagnostics", params: params))

proc publishMessages(self: LanguageServer, messages: seq[Diagnostic]) =
  for message in messages:
    let kind = case message.level
      of Level.Error: 1
      of Level.Warning: 2
    let params = %*{"type": kind, "message": message.text}
    self.send toMessage(Notification(`method`: "window/showMessage", params: params))

proc publishFeedback(self: LanguageServer, feedback: Feedback) =
  self.publishDiagnostics(feedback.diagnostics)
  self.publishMessages(feedback.messages)

proc startWatchingGleamToml(self: LanguageServer) =
  let supportsWatchFiles =
    try: self.initialiseParams["capabilities"]["workspace"]["didChangeWatchedFiles"][
        "dynamicRegistration"].getBool(false)
    except KeyError: false

  if not supportsWatchFiles:
    return

  # Register gleam.toml as a watched file so we get a notification when
  # it changes and thus know that we need to rebuild the entire project.
  let watchConfig = %*{
    "id": "watch-gleam-toml",
    "method": "workspace/didChangeWatchedFiles",
    "registerOptions": {"watchers": [{"globPattern": "**/gleam.toml", "kind": 2}]},
  }
  self.send toMessage(Request(id: requestId(1'i32), `method`: "client/registerCapability",
                              params: %*{"registrations": [watchConfig]}))

proc fallibleRespondWithEngine(self: LanguageServer, path: string,
    handler: proc (engine: LanguageServerEngine): EngineResponse[Answer]): (Answer, Feedback) =
  var found: Option[Project]
  try:
    found = self.router.projectForPath(path)
  except crateerror.CompileFailure as e:
    return (ok(newJNull()), self.outsideOfProjectFeedback.error(e.error))
  if found.isNone:
    return (ok(newJNull()), Feedback())
  let project = found.get
  let response = handler(project.engine)
  if response.isOk:
    (response.value, project.feedback.response(response.compilation, response.warnings))
  else:
    (ok(newJNull()), project.feedback.buildWithError(response.error, response.compilation,
                                                     response.warnings))

proc respondWithEngine(self: LanguageServer, path: string,
    handler: proc (engine: LanguageServerEngine): JsonNode): (Answer, Feedback) =
  ## A request answered from what the last compile left: no new compile.
  self.fallibleRespondWithEngine(path, proc (engine: LanguageServerEngine): EngineResponse[Answer] =
    engine.respond(none(crateerror.Error), ok(handler(engine))))

proc pathErrorResponse(self: LanguageServer, path: string,
                       error: crateerror.Error): (Answer, Feedback) =
  var feedback: Feedback
  var project = none(Project)
  try: project = self.router.projectForPath(path)
  except crateerror.CompileFailure: discard
  if project.isSome: feedback = project.get.feedback.error(error)
  else: feedback = self.outsideOfProjectFeedback.error(error)
  (ok(newJNull()), feedback)

# The parameters of the requests.

proc documentPath(params: JsonNode): string =
  fileUrlToPath(params["textDocument"]["uri"].getStr)

proc position(params: JsonNode): Position =
  Position(line: params["position"]["line"].getInt,
           character: params["position"]["character"].getInt)

proc range(node: JsonNode): Range =
  Range(start: Position(line: node["start"]["line"].getInt,
                        character: node["start"]["character"].getInt),
        stop: Position(line: node["end"]["line"].getInt,
                       character: node["end"]["character"].getInt))

proc format(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  let path = params.documentPath
  var newText = ""

  var src: string
  try: src = self.io.read(path)
  except crateerror.CompileFailure as e: return self.pathErrorResponse(path, e.error)

  let formatted = pretty(newText, src)
  if not formatted.isOk:
    return self.pathErrorResponse(path, crateerror.Error(kind: crateerror.ekParse,
      vParse: crateerror.ErrorParse(path: path, src: src, error: formatted.error)))

  let lineCount = src.splitLines.len - (if src.endsWith('\n') or src.len == 0: 1 else: 0)
  let edit = TextEdit(range: Range(start: Position(line: 0, character: 0),
                                   stop: Position(line: lineCount, character: 0)),
                      newText: newText)
  (ok(%*[edit.toJson]), Feedback())

proc atCursor(self: LanguageServer, params: JsonNode,
              answer: proc (engine: LanguageServerEngine, project: LspProject, module: string,
                            position: Position): JsonNode): (Answer, Feedback) =
  ## A request about the position of the cursor in a module.
  let path = params.documentPath
  let position = params.position
  self.respondWithEngine(path, proc (engine: LanguageServerEngine): JsonNode =
    let module = engine.moduleNameForPath(path)
    if module.isNone: return newJNull()
    answer(engine, engine.project, module.get, position))

proc inModule(self: LanguageServer, params: JsonNode,
              answer: proc (engine: LanguageServerEngine, project: LspProject,
                            module: string): JsonNode): (Answer, Feedback) =
  ## A request about a whole module.
  let path = params.documentPath
  self.respondWithEngine(path, proc (engine: LanguageServerEngine): JsonNode =
    let module = engine.moduleNameForPath(path)
    if module.isNone: return newJNull()
    answer(engine, engine.project, module.get))

proc orNull(node: Option[JsonNode]): JsonNode =
  if node.isSome: node.get else: newJNull()

proc hover(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    p.hover(m, at).map(toJson).orNull)

proc gotoDefinition(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    let location = p.gotoDefinition(m, at)
    if location.isNone: newJNull() else: e.toJson(location.get))

proc gotoTypeDefinition(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    result = newJArray()
    for location in p.gotoTypeDefinition(m, at): result.add e.toJson(location))

proc completion(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  let path = params.documentPath
  var src: string
  try: src = self.io.read(path)
  except crateerror.CompileFailure as e: return self.pathErrorResponse(path, e.error)
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    let items = p.completion(m, at, src)
    if items.isNone: newJNull() else: listJson(items.get, toJson))

proc signatureHelp(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    p.signatureHelp(m, at).map(toJson).orNull)

proc codeAction(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  let range = params["range"].range
  self.inModule(params, proc (e: LanguageServerEngine, p: LspProject, m: string): JsonNode =
    let actions = p.codeActions(m, range)
    if actions.isNone: return newJNull()
    result = newJArray()
    for action in actions.get: result.add e.toJson(action))

proc documentSymbol(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.inModule(params, proc (e: LanguageServerEngine, p: LspProject, m: string): JsonNode =
    listJson(p.documentSymbol(m), toJson))

proc foldingRange(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.inModule(params, proc (e: LanguageServerEngine, p: LspProject, m: string): JsonNode =
    listJson(p.foldingRange(m), toJson))

proc prepareRename(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    p.prepareRename(m, at).map(toJson).orNull)

proc rename(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  let path = params.documentPath
  let position = params.position
  let newName = params["newName"].getStr
  self.fallibleRespondWithEngine(path, proc (engine: LanguageServerEngine): EngineResponse[Answer] =
    let module = engine.moduleNameForPath(path)
    var answer = ok(newJNull())
    if module.isSome:
      let renamed = engine.project.rename(module.get, position, newName)
      if renamed.error.isSome:
        answer = Answer(isOk: false, code: int32(ecInvalidParams), message: renamed.error.get)
      elif renamed.edit.isSome:
        answer = ok(engine.toJson(renamed.edit.get))
    engine.respond(none(crateerror.Error), answer))

proc renameFiles(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  var renames: seq[(string, string)]
  for file in params["files"]:
    renames.add (fileUrlToPath(file["oldUri"].getStr), fileUrlToPath(file["newUri"].getStr))
  if renames.len == 0:
    return (ok(newJNull()), Feedback.none)
  self.respondWithEngine(renames[0][1], proc (engine: LanguageServerEngine): JsonNode =
    var relative: seq[(string, string)]
    for (old, new) in renames:
      relative.add (relativePath(old, engine.paths.root), relativePath(new, engine.paths.root))
    let edit = engine.project.renameFiles(relative)
    if edit.changes.len == 0: newJNull() else: engine.toJson(edit))

proc findReferences(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    let locations = p.findReferences(m, at)
    if locations.isNone: return newJNull()
    result = newJArray()
    for location in locations.get: result.add e.toJson(location))

proc documentHighlight(self: LanguageServer, params: JsonNode): (Answer, Feedback) =
  self.atCursor(params, proc (e: LanguageServerEngine, p: LspProject, m: string,
                              at: Position): JsonNode =
    let ranges = p.documentHighlight(m, at)
    if ranges.isNone: return newJNull()
    result = newJArray()
    for range in ranges.get: result.add %*{"range": range.toJson})

proc handleRequest(self: LanguageServer, id: RequestId, request: LspRequest) =
  let params = request.params
  let (outcome, feedback) = case request.kind
    of rqFormat: self.format(params)
    of rqHover: self.hover(params)
    of rqGoToDefinition: self.gotoDefinition(params)
    of rqCompletion: self.completion(params)
    of rqCodeAction: self.codeAction(params)
    of rqSignatureHelp: self.signatureHelp(params)
    of rqDocumentSymbol: self.documentSymbol(params)
    of rqFoldingRange: self.foldingRange(params)
    of rqPrepareRename: self.prepareRename(params)
    of rqRename: self.rename(params)
    of rqGoToTypeDefinition: self.gotoTypeDefinition(params)
    of rqFindReferences: self.findReferences(params)
    of rqDocumentHighlight: self.documentHighlight(params)
    of rqRenameFiles: self.renameFiles(params)

  self.publishFeedback(feedback)

  let response =
    if outcome.isOk: newOk(id, outcome.json)
    else: newErr(id, outcome.code, outcome.message)
  self.send toMessage(response)

proc projectChanged(self: LanguageServer, path: string) =
  let projectPath = self.router.projectPath(path)
  if projectPath.isSome:
    self.changedProjects.incl projectPath.get

proc cacheFileInMemory(self: LanguageServer, path, text: string): Feedback =
  self.projectChanged(path)
  try: self.io.writeMemCache(path, text)
  except crateerror.CompileFailure as e: return self.outsideOfProjectFeedback.error(e.error)
  Feedback.none

proc discardInMemoryCache(self: LanguageServer, path: string): Feedback =
  self.projectChanged(path)
  try: self.io.deleteMemCache(path)
  except crateerror.CompileFailure as e: return self.outsideOfProjectFeedback.error(e.error)
  Feedback.none

proc watchedFilesChanged(self: LanguageServer, path: string): Feedback =
  self.router.deleteEngineForPath(path)
  Feedback.none

proc compilePlease(self: LanguageServer): Feedback =
  var accumulator = Feedback.none
  let projects = move self.changedProjects
  self.changedProjects = initHashSet[string]()
  for path in projects:
    let (_, feedback) = self.fallibleRespondWithEngine(path,
      proc (engine: LanguageServerEngine): EngineResponse[Answer] =
        let response = engine.compilePlease()
        EngineResponse[Answer](isOk: response.isOk, value: ok(newJNull()), error: response.error,
                         warnings: response.warnings, compilation: response.compilation))
    accumulator.appendFeedback(feedback)
  accumulator

proc sourceFileOpened(self: LanguageServer, path, text: string): Feedback =
  var feedback = self.cacheFileInMemory(path, text)
  var project = none(Project)
  try: project = self.router.projectForPath(path)
  except crateerror.CompileFailure: discard
  if project.isSome:
    feedback.appendFeedback(project.get.feedback.openFile(path))
  feedback

proc sourceFileClosed(self: LanguageServer, path: string): Feedback =
  var feedback = self.discardInMemoryCache(path)
  var project = none(Project)
  try: project = self.router.projectForPath(path)
  except crateerror.CompileFailure: discard
  if project.isSome:
    feedback.appendFeedback(project.get.feedback.closeFile(path))
  feedback

proc handleNotification(self: LanguageServer, notification: LspNotification) =
  let feedback = case notification.kind
    of nkCompilePlease: self.compilePlease()
    of nkSourceFileOpened: self.sourceFileOpened(notification.path, notification.text)
    of nkSourceFileClosed: self.sourceFileClosed(notification.path)
    of nkSourceFileSaved: self.discardInMemoryCache(notification.path)
    of nkSourceFileChangedInMemory: self.cacheFileInMemory(notification.path, notification.text)
    of nkConfigFileChanged: self.watchedFilesChanged(notification.path)
  self.publishFeedback(feedback)

proc handleMessage(self: LanguageServer, message: LspMessage) =
  case message.kind
  of lmRequest: self.handleRequest(message.id, message.request)
  of lmNotification: self.handleNotification(message.notification)

const serverCapabilities = """{
  "textDocumentSync": {"openClose": true, "change": 1, "save": {"includeText": false}},
  "hoverProvider": true,
  "completionProvider": {"triggerCharacters": ["."]},
  "signatureHelpProvider": {"triggerCharacters": ["(", ",", ":"]},
  "definitionProvider": true,
  "typeDefinitionProvider": true,
  "referencesProvider": true,
  "documentHighlightProvider": true,
  "documentSymbolProvider": true,
  "codeActionProvider": true,
  "documentFormattingProvider": true,
  "renameProvider": {"prepareProvider": true},
  "foldingRangeProvider": true,
  "workspace": {"fileOperations": {"willRename": {"filters": [
    {"scheme": "file", "pattern": {"glob": "**/*.gleam", "matches": "file"}}]}}}
}"""
  ## `lsp_types::ServerCapabilities` as the handshake sets them, serialised.

proc initialisationHandshake(connection: Connection): JsonNode =
  ## `Connection::initialize`: the capabilities go back as `{"capabilities": ...}`.
  try:
    let (id, params) = connection.initializeStart()
    connection.initializeFinish(id, %*{"capabilities": parseJson(serverCapabilities)})
    params
  except ProtocolError as e:
    raise crateerror.compileFailure(crateerror.Error(kind: crateerror.ekLspMessageReceiveFailed,
                                                     vLspMessageReceiveFailed: e.msg))

proc newLanguageServer*(connection: Connection, io: LanguageServerIO): LanguageServer =
  ## Raises `CompileFailure`.
  let initialiseParams = initialisationHandshake(connection)
  let reporter = newConnectionProgressReporter(connection, initialiseParams)
  let io = newFileSystemProxy(io)
  let router = newRouter(reporter, io)
  LanguageServer(connection: connection, initialiseParams: initialiseParams,
                 changedProjects: initHashSet[string](), router: router, io: io)

proc run*(self: LanguageServer) =
  ## Raises `CompileFailure`.
  self.startWatchingGleamToml()
  var buffer = initMessageBuffer()

  while true:
    let next = buffer.receive(self.connection)
    case next.kind
    of nxStop: break
    of nxMorePlease: discard
    of nxHandle:
      for message in next.messages:
        self.handleMessage(message)
