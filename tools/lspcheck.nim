## Replays upstream's language server tests (hover, go to definition and type
## definition, references, document highlight, signature help, rename and
## completion) against the port, and compares the answers with upstream's
## snapshots.
##
##   nim r tools/lspcheck.nim join CASES.jsonl   # add each case's snapshot (needs reference/gleam)
##   nim r tools/lspcheck.nim check [FILTER]     # replay tests/golden/lsp/cases.jsonl
##
## The cases come from upstream's own tests: `tests/differential/lsp/capture.sh`
## runs them with a recorder that writes, for every test, the modules of its
## project and the cursor. Here the project is compiled by a stand-in for the
## package compiler (one package after the other, modules in import order), the
## engine answers, and the answer is printed the way upstream's tests print it.

import std/[algorithm, json, options, os, sequtils, sets, strutils, tables, unicode]
import gleam_in_nim/[analyse, ast, build, parse, rust_debug, src_span, uid]
import gleam_in_nim/parse/extra
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error, prelude, module_interface]
import gleam_in_nim/language_server/engine

const
  root = currentSourcePath().parentDir.parentDir
  casesFile* = root / "tests" / "golden" / "lsp" / "cases.jsonl"
  rootPackage = "app"

type
  Source = object
    name, code, path, package: string
    origin: Origin
    module: UntypedModule
    extra: ModuleExtra

  Case* = object
    test*: string
    kind*: string ## hover, definition, type_definition, or another test file
    position*: Position
    src*: string
    data*: JsonNode
    expected*: Option[string]

const inlineExpected = {
  # Tests that assert their answer in Rust instead of a snapshot
  # (tests/definition.rs): the location of `my_fn`, line 0, characters 0 to 14.
  "tests::definition::goto_definition_external_module_function_calls_with_multiple_compiles":
    "build/packages/hex/src/example_module.gleam 0:0-0:14",
  "tests::definition::goto_definition_path_module_function_calls_with_multiple_compiles":
    "dep/src/example_module.gleam 0:0-0:14",
}.toTable

proc locationText(l: Location): string =
  l.path & " " & $l.range.start.line & ":" & $l.range.start.character & "-" &
    $l.range.stop.line & ":" & $l.range.stop.character

# -- The stand-in project --------------------------------------------------------

proc modulePairs(node: JsonNode): seq[(string, string)] =
  for p in node: result.add (p[0].getStr, p[1].getStr)

proc sources(c: Case): seq[Source] =
  ## Every module of the test's project, dependencies first, as upstream's
  ## `TestProject::build_engine` writes them.
  proc add(list: var seq[Source], modules: seq[(string, string)], package, dir: string,
           origin = orSrc) =
    for (name, code) in modules:
      list.add Source(name: name, code: code, package: package, origin: origin,
                      path: dir & "/" & name & ".gleam")
  let d = c.data
  result.add d["hex"].modulePairs, "hex", "build/packages/hex/src"
  result.add d["dev_hex"].modulePairs, "dev_hex", "build/packages/dev_hex/src"
  result.add d["indirect_hex"].modulePairs, "indirect_hex", "build/packages/indirect_hex/src"
  for p in d["packages"]:
    let package = p[0].getStr
    result.add p[1].modulePairs, package, "build/packages/" & package & "/src"
  result.add d["dep"].modulePairs, "dep", "dep/src"
  result.add d["modules"].modulePairs, rootPackage, "src"
  result.add @[(rootPackage, c.src)], rootPackage, "src"
  result.add d["test_modules"].modulePairs, rootPackage, "test", orTest
  result.add d["dev"].modulePairs, rootPackage, "dev", orDev

proc hexDeps(c: Case): HashSet[string] =
  ## Upstream reads them from the manifest: `hex`, and every package added
  ## with `add_package_module`.
  result.incl "hex"
  for p in c.data["packages"]: result.incl p[0].getStr

proc compileProject*(c: Case, errors: var seq[string]): LspProject =
  var sources = c.sources
  var kept: seq[Source]
  for s in sources.mitems:
    var warnings: ParserWarnings
    let parsed = parseModule(s.code, warnings)
    if not parsed.isOk:
      errors.add s.name & ": syntax error"
      continue
    s.module = parsed.value.module
    s.module.name = s.name
    s.extra = parsed.value.extra
    kept.add s
  sources = kept

  # Packages in the order above, modules of a package in import order.
  var byName = initTable[string, int]()
  for i, s in sources: byName[s.name] = i
  var state = newSeq[int](sources.len)
  var order: seq[int]
  proc visit(i: int) =
    if state[i] != 0: return
    state[i] = 1
    for (dep, _) in sources[i].module.dependencies(tgErlang):
      if dep in byName: visit(byName[dep])
    state[i] = 2
    order.add i
  for i in 0 ..< sources.len: visit(i)

  let ids = newUniqueIdGenerator()
  result.importableModules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  result.hexDeps = c.hexDeps
  # Upstream's `build_engine` puts in the config the packages of the
  # manifest (`hex`, and each added package), `dep`, and `dev_hex` as a dev
  # dependency.
  result.packageName = rootPackage
  result.dependencies = c.hexDeps
  result.dependencies.incl "dep"
  result.devDependencies.incl "dev_hex"
  let sink: WarningSink = proc (warning: Warning) = discard
  for i in order:
    let s = sources[i]
    let lineNumbers = initLineNumbers(s.code)
    try:
      let outcome = ModuleAnalyzerConstructor(
        target: tgErlang, ids: ids, origin: s.origin,
        importableModules: result.importableModules,
        warnings: sink, targetSupport: tsEnforced,
        packageConfig: AnalysedPackage(name: s.package),
      ).inferModule(s.module, lineNumbers, s.path)
      var typed: Option[TypedModule]
      case outcome.kind
      of ocOk: typed = some(outcome.vOk)
      of ocPartialFailure:
        errors.add s.name & ": " & $outcome.errors[0].kind
        result.errors[s.name] = outcome.errors
        typed = some(outcome.partial)
      of ocTotalFailure:
        errors.add s.name & ": " & $outcome.vTotalFailure[0].kind
      if typed.isSome:
        # Upstream `Module::attach_doc_and_module_comments` (build.rs, with the
        # package compiler): the module comments become the documentation.
        # Doc comments of definitions are already in place from the parser.
        var ast = typed.get
        ast.documentation = s.extra.moduleComments.mapIt(initComment(it, s.code).content)
        ast.typeInfo.documentation = ast.documentation
        typed = some(ast)
        result.importableModules[s.name] = typed.get.typeInfo
        result.modules[s.name] = LspModule(name: s.name, code: s.code, path: s.path, package: s.package,
          origin: s.origin, ast: typed.get, lineNumbers: lineNumbers,
          extra: s.extra)
    except AssertionDefect as defect:
      errors.add s.name & ": unported: " & defect.msg.splitLines[0]

# -- Printing the answers as upstream's tests do ----------------------------------


proc rustLines(code: string): seq[string] =
  ## Rust's `str::lines`: no last empty line, and a `\r` before `\n` dropped.
  result = code.split('\n')
  if result.len > 0 and result[^1] == "": discard result.pop
  for line in result.mitems:
    if line.endsWith('\r'): line.setLen(line.len - 1)

proc showHover*(code: string, range: Range, position: Position): string =
  ## Upstream `tests::hover::show_hover`. Columns count characters here, as
  ## upstream's does.
  for lineNumber, line in code.rustLines:
    var underline = ""
    var underlineEmpty = true
    var column = 0
    for _ in line.runes:
      let current = Position(line: lineNumber, character: column)
      if current == position:
        underlineEmpty = false
        underline.add "↑"
      elif range.start <= current and current < range.stop:
        underlineEmpty = false
        underline.add "▔"
      else:
        underline.add ' '
      inc column
    result.add line
    if not underlineEmpty:
      result.add '\n'
      result.add underline
    result.add '\n'

proc showRanges*(code: string, position: Option[Position], ranges: seq[Range]): string =
  ## Upstream `show_references` and `show_highlights` (one function, twice).
  for lineNumber, line in code.rustLines:
    var underline = ""
    var underlineEmpty = true
    var column = 0
    for _ in line.runes:
      let current = Position(line: lineNumber, character: column)
      var inRange = false
      for range in ranges:
        if range.start <= current and current < range.stop: inRange = true
      if position.isSome and current == position.get:
        underlineEmpty = false
        underline.add "↑"
      elif inRange:
        underlineEmpty = false
        underline.add "▔"
      else:
        underline.add ' '
      inc column
    result.add line
    if not underlineEmpty:
      result.add '\n'
      result.add underline
    result.add '\n'

proc moduleNameFromPath(path: string): string =
  ## Upstream `TestProject::module_name_from_url`: the segments after `src`.
  let parts = path.split('/')
  let at = parts.find("src")
  if at < 0: return ""
  parts[at + 1 .. ^1].join("/").replace(".gleam", "")

proc srcFromPath(c: Case, path: string): Option[string] =
  ## Upstream `TestProject::src_from_module_url`: the module named by the part
  ## of the path after `src`.
  let parts = path.split('/')
  let at = parts.find("src")
  if at < 0: return
  let name = parts[at + 1 .. ^1].join("/").replace(".gleam", "")
  if name == rootPackage: return some(c.src)
  for key in ["modules", "dep", "test_modules", "hex", "dev_hex", "indirect_hex"]:
    for (n, code) in c.data[key].modulePairs:
      if n == name: return some(code)

proc jumpLocationsToString(c: Case, locations: seq[Location]): string =
  let src = showHover(c.src, Range(start: c.position, stop: c.position), c.position)
  var destinations: seq[string]
  for location in locations:
    let code = c.srcFromPath(location.path)
    if code.isNone: return "a module to jump to: " & location.path
    destinations.add "----- Jumped to `" & location.path & "`\n" &
      showHover(code.get, location.range, location.range.start)
  "----- Jumping from `src/app.gleam`\n" & src & "\n" & destinations.join("\n\n")

proc prettySignatureHelp(help: SignatureHelp): string =
  ## Upstream `tests::signature_help::pretty_signature_help`.
  let signature = help.signatures[help.activeSignature.get]
  let documentation =
    if signature.documentation.isSome:
      "Documentation:\nMarkupContent(\n    MarkupContent {\n        kind: Markdown,\n" &
        "        value: " & debugRepr(signature.documentation.get) & ",\n    },\n)"
    else: "No documentation"
  var label = signature.label
  if help.activeParameter.isSome and help.activeParameter.get < signature.parameters.len:
    let p = signature.parameters[help.activeParameter.get]
    label = label & "\n" & " ".repeat(p.start) & "▔".repeat(p.stop - p.start)
  label & "\n\n" & documentation

proc applyCodeEdit(src: string, change: seq[TextEdit]): string =
  ## Upstream `tests::apply_code_edit`: the edits sorted by their start, then
  ## applied one by one with a running offset.
  result = src
  let lineNumbers = initLineNumbers(src)
  var offset = 0
  let sorted = change.sortedByIt((it.range.start.line, it.range.start.character))
  for edit in sorted:
    let start = lineNumbers.byteIndex(edit.range.start) - offset
    let stop = lineNumbers.byteIndex(edit.range.stop) - offset
    offset += stop - start
    offset -= edit.newText.len
    result = result[0 ..< start] & edit.newText & result[stop .. ^1]

proc applyWorkspaceEdit(c: Case, edit: WorkspaceEdit): Table[string, string] =
  ## Upstream `tests::rename::apply_code_edit`: each module's code, edited.
  for path, change in edit.changes:
    let code = c.srcFromPath(path)
    if code.isNone: continue
    result[moduleNameFromPath(path)] = applyCodeEdit(code.get, change)

proc displayRename(c: Case, modules: Table[string, string],
                   renamed: Table[string, string], range: Option[Range]): string =
  ## Upstream `tests::rename::display_result`.
  result = "----- BEFORE RENAME\n"
  for (name, src) in c.data["modules"].modulePairs:
    result.add "-- " & name & ".gleam\n" & src & "\n\n"
  let before = if range.isSome: showHover(c.src, range.get, range.get.start) else: c.src
  result.add "-- app.gleam\n" & before & "\n\n----- AFTER RENAME\n"
  for (name, src) in c.data["modules"].modulePairs:
    result.add "-- " & renamed.getOrDefault(name, name) & ".gleam\n"
    result.add modules.getOrDefault(name, src) & "\n\n"
  result.add "-- app.gleam\n" & modules.getOrDefault(rootPackage, c.src)

proc showComplete(code: string, position: Position): string =
  ## Upstream `tests::completion::show_complete`.
  for lineNumber, line in code.rustLines:
    if lineNumber == position.line:
      let at = min(position.character, line.len)
      result.add line[0 ..< at] & "|" & line[at .. ^1]
    else:
      result.add line
    result.add '\n'

proc formatCompletionResults(completions: seq[CompletionItem]): string =
  ## Upstream `tests::completion::format_completion_results`.
  proc edit(buffer: var string, e: TextEdit) =
    buffer.add "\n    [" & $e.range.start.line & ":" & $e.range.start.character & "-" &
      $e.range.stop.line & ":" & $e.range.stop.character & "]: " & debugRepr(e.newText)
  for item in completions:
    result.add item.label
    if item.kind.isSome: result.add "\n  kind:   " & $item.kind.get
    if item.detail.isSome: result.add "\n  detail: " & item.detail.get
    if item.sortText.isSome: result.add "\n  sort:   " & item.sortText.get
    if item.description.isSome: result.add "\n  desc:   " & item.description.get
    if item.documentation.isSome: result.add "\n  docs:   " & debugRepr(item.documentation.get)
    if item.textEdit.isSome:
      result.add "\n  edits:"
      result.edit item.textEdit.get
    if item.additionalTextEdits.isSome:
      for e in item.additionalTextEdits.get: result.edit e
    result.add '\n'

proc debugCompletions(completions: seq[CompletionItem]): string =
  ## Rust's pretty `Debug` of a `Vec<CompletionItem>` (`assert_debug_snapshot!`),
  ## for the items import completion makes: a label, a kind and a text edit.
  proc opt(value: Option[string], indent: string): string =
    if value.isNone: "None" else: "Some(\n" & indent & "    " & debugRepr(value.get) & ",\n" & indent & ")"
  proc position(p: Position, indent: string): string =
    "Position {\n" & indent & "    line: " & $p.line & ",\n" & indent & "    character: " &
      $p.character & ",\n" & indent & "}"
  if completions.len == 0: return "[]"
  result = "[\n"
  for item in completions:
    let i = "        "
    result.add "    CompletionItem {\n"
    result.add i & "label: " & debugRepr(item.label) & ",\n"
    result.add i & "label_details: None,\n"
    result.add i & "kind: " & (if item.kind.isSome: "Some(\n" & i & "    " & $item.kind.get & ",\n" & i & ")" else: "None") & ",\n"
    result.add i & "tags: None,\n"
    result.add i & "detail: " & opt(item.detail, i) & ",\n"
    result.add i & "documentation: None,\n"
    result.add i & "deprecated: None,\n"
    result.add i & "preselect: None,\n"
    result.add i & "sort_text: " & opt(item.sortText, i) & ",\n"
    result.add i & "filter_text: None,\n"
    result.add i & "insert_text: None,\n"
    result.add i & "insert_text_format: None,\n"
    result.add i & "insert_text_mode: None,\n"
    if item.textEdit.isSome:
      let e = item.textEdit.get
      let j = i & "            "
      result.add i & "text_edit: Some(\n" & i & "    TextEdit(\n" & i & "        TextEdit {\n"
      result.add j & "range: Range {\n"
      result.add j & "    start: " & position(e.range.start, j & "    ") & ",\n"
      result.add j & "    end: " & position(e.range.stop, j & "    ") & ",\n"
      result.add j & "},\n"
      result.add j & "new_text: " & debugRepr(e.newText) & ",\n"
      result.add i & "        },\n" & i & "    ),\n" & i & "),\n"
    else:
      result.add i & "text_edit: None,\n"
    result.add i & "text_edit_text: None,\n"
    result.add i & "additional_text_edits: None,\n"
    result.add i & "commit_characters: None,\n"
    result.add i & "command: None,\n"
    result.add i & "data: None,\n"
    result.add "    },\n"
  result.add "]"

proc completionAnswer(c: Case, project: LspProject): Option[string] =
  ## Upstream's `assert_completion!`, `assert_completion_with_prefix!` and
  ## `assert_apply_completion!`.
  let extra = c.data{"extra"}
  var src = c.src
  var shownAt = c.position
  let module = c.data{"module"}.getStr(rootPackage)
  var completions = project.completion(module, c.position, c.src).get(@[])
  completions = completions.sortedByIt(it.label)
  if extra != nil and extra.hasKey("prefix"):
    # `completion_with_prefix` compiled the code after a prefix and a
    # function to type in.
    let prefix = extra["prefix"].getStr & "fn typing_in_here() {\n  0\n}\n "
    src = c.src[prefix.len .. ^1]
    completions = completions.filterIt(it.label != "typing_in_here")
    # `assert_completion!` without a position (an empty prefix) shows the
    # cursor at the start; `assert_completion_with_prefix!` where it typed.
    if extra["prefix"].getStr.len == 0: shownAt = Position(line: 0, character: 0)
  if extra != nil and extra.hasKey("apply"):
    let value = extra["apply"].getStr
    var edits: seq[TextEdit]
    var found = false
    for item in completions:
      if item.label == value:
        found = true
        if item.textEdit.isSome: edits.add item.textEdit.get
        break
    if not found: return some("no completion with value `" & value & "`")
    return some(showComplete(src, shownAt) & "\n\n----- After applying completion -----\n" &
      applyCodeEdit(src, edits))
  # Two tests snapshot the items as Rust debugs them.
  if c.expected.isSome and c.expected.get.startsWith("["):
    return some(debugCompletions(completions))
  # A test without a snapshot asserts that there are no completions.
  if c.expected.isNone and completions.len == 0: return
  some(showComplete(src, shownAt) & "\n\n----- Completion content -----\n" &
    formatCompletionResults(completions))

proc srcFromOriginAndModuleName(c: Case, origin, name: string): Option[string] =
  ## Upstream `TestProject::src_from_origin_and_module_name`.
  let key = case origin
    of "test": "test_modules"
    of "dev": "dev"
    else: "modules"
  if origin == "src" and name == rootPackage: return some(c.src)
  for (n, code) in c.data[key].modulePairs:
    if n == name: return some(code)

proc actionAnswer(c: Case, project: LspProject): Option[string] =
  ## Upstream's `assert_code_action!` and `assert_no_code_actions!`.
  let extra = c.data["extra"]
  let r = parseJson(extra["range"].getStr)
  let range = Range(start: Position(line: r[0].getInt, character: r[1].getInt),
                    stop: Position(line: r[2].getInt, character: r[3].getInt))
  var titles: seq[string]
  for t in parseJson(extra["titles"].getStr): titles.add t.getStr
  let module = c.data{"module"}.getStr(rootPackage)
  let origin = c.data{"origin"}.getStr("src")
  var actions: seq[CodeAction]
  for action in project.codeActions(module, range).get(@[]):
    if action.title in titles: actions.add action
  # A test without a snapshot asserts that there are no such actions.
  if actions.len == 0: return
  let src = c.srcFromOriginAndModuleName(origin, module)
  if src.isNone: return some("no module " & module)
  # The changes of the last action with the title, applied.
  var changed: seq[(string, string)]
  if actions[^1].changes.isSome:
    for path, change in actions[^1].changes.get:
      let code = c.srcFromPath(path)
      if code.isNone: return some("no src for " & path)
      changed.add (path, applyCodeEdit(code.get, change))
  proc formatCode(path, code: string): string =
    "// --- Edits applied to module '" & moduleNameFromPath(path) & "'\n" & code
  var updated = ""
  if changed.len == 1:
    updated = if moduleNameFromPath(changed[0][0]) == rootPackage: changed[0][1]
              else: formatCode(changed[0][0], changed[0][1])
  else:
    changed.sort(proc (a, b: (string, string)): int = cmp(a[0], b[0]))
    updated = changed.mapIt(formatCode(it[0], it[1])).join("\n")
  var fileOperations: seq[string]
  for action in actions:
    if action.documentChanges.isSome:
      for op in action.documentChanges.get:
        case op.kind
        of dcCreateFile: fileOperations.add "- Create /" & op.path
        of dcRenameFile: fileOperations.add "- Rename /" & op.path & " to /" & op.newPath
        of dcDeleteFile: fileOperations.add "- Delete /" & op.path
  result = some("----- BEFORE ACTION\n" & showHover(src.get, range, range.stop) &
                "\n\n----- AFTER ACTION\n" & updated)
  if fileOperations.len > 0:
    result = some(result.get & "\n----- FILE OPERATIONS -----\n" & fileOperations.join("\n"))


proc debugRange(r: Range, indent: string): string =
  ## A `Range` as `{:#?}` prints it, at the given indentation.
  let i = indent
  "Range {\n" & i & "    start: Position {\n" & i & "        line: " & $r.start.line & ",\n" &
    i & "        character: " & $r.start.character & ",\n" & i & "    },\n" &
    i & "    end: Position {\n" & i & "        line: " & $r.stop.line & ",\n" &
    i & "        character: " & $r.stop.character & ",\n" & i & "    },\n" & i & "}"

proc debugSymbols(symbols: seq[DocumentSymbol], indent: string): string =
  ## `{:#?}` of a `Vec<DocumentSymbol>`.
  result = "[\n"
  for s in symbols:
    let i = indent & "    "
    let j = i & "    "
    result.add i & "DocumentSymbol {\n"
    result.add j & "name: " & rustString(s.name) & ",\n"
    result.add j & "detail: " & (if s.detail.isSome: "Some(\n" & j & "    " &
      rustString(s.detail.get) & ",\n" & j & ")" else: "None") & ",\n"
    result.add j & "kind: " & $s.kind & ",\n"
    result.add j & "tags: " & (if s.deprecatedTag: "Some(\n" & j & "    [\n" & j &
      "        Deprecated,\n" & j & "    ],\n" & j & ")" else: "None") & ",\n"
    result.add j & "deprecated: None,\n"
    result.add j & "range: " & debugRange(s.range, j) & ",\n"
    result.add j & "selection_range: " & debugRange(s.selectionRange, j) & ",\n"
    result.add j & "children: " & (if s.children.isSome: "Some(\n" & j & "    " &
      debugSymbols(s.children.get, j & "    ") & ",\n" & j & ")" else: "None") & ",\n"
    result.add i & "},\n"
  result.add indent & "]"

proc foldingAnswer(c: Case, project: LspProject): Option[string] =
  ## Upstream `tests::folding_range::pretty_folding_output`.
  let ranges = project.foldingRange(rootPackage)
  # A test without a snapshot asserts that there are no ranges.
  if ranges.len == 0 and c.expected.isNone: return
  let code = c.src
  var output = "----- Code -----\n" & code & "\n\n----- Ranges -----\n"
  if ranges.len == 0: return some(output & "(none)\n")
  for index, r in ranges:
    output.add $(index + 1) & ". lines " & $r.startLine & ".." & $r.endLine & " kind: " &
      $r.kind & "\n"
  for index, r in ranges:
    var folded: seq[string]
    for n, line in code.rustLines:
      if n < r.startLine or n > r.endLine: folded.add line
      elif n == r.startLine: folded.add line & " ..."
    output.add "\n----- Fold " & $(index + 1) & " (lines " & $r.startLine & ".." & $r.endLine &
      ") -----\n" & folded.join("\n") & "\n"
  some(output)

proc answer*(c: Case, project: LspProject): Option[string] =
  ## What upstream's test would put in its snapshot, or none when it finds
  ## nothing (a test that asserts there is no answer).
  case c.kind
  of "hover":
    let hover = project.hover(rootPackage, c.position)
    if hover.isNone or hover.get.range.isNone: return
    some(showHover(c.src, hover.get.range.get, c.position) & "\n\n" &
         "----- Hover content (markdown) -----\n" & hover.get.contents)
  of "definition":
    let location = project.gotoDefinition(rootPackage, c.position)
    if location.isNone: return
    if c.test in inlineExpected: return some(locationText(location.get))
    some(jumpLocationsToString(c, @[location.get]))
  of "type_definition":
    let locations = project.gotoTypeDefinition(rootPackage, c.position)
    some("Jumping to type definition\n\n" & jumpLocationsToString(c, locations))
  of "reference":
    let locations = project.findReferences(rootPackage, c.position)
    if locations.isNone: return
    var byModule = initTable[string, seq[Range]]()
    for location in locations.get:
      byModule.mgetOrPut(moduleNameFromPath(location.path), @[]).add location.range
    var output = ""
    for (name, src) in c.data["modules"].modulePairs:
      output.add "-- " & name & ".gleam\n"
      output.add showRanges(src, none(Position), byModule.getOrDefault(name))
      output.add "\n\n"
    output.add "-- app.gleam\n"
    output.add showRanges(c.src, some(c.position), byModule.getOrDefault(rootPackage))
    some(output)
  of "document_highlight":
    let highlights = project.documentHighlight(rootPackage, c.position)
    if highlights.isNone: return
    var output = ""
    for (name, src) in c.data["modules"].modulePairs:
      output.add "-- " & name & ".gleam\n"
      output.add showRanges(src, none(Position), @[])
      output.add "\n\n"
    output.add "-- app.gleam\n"
    output.add showRanges(c.src, some(c.position), highlights.get)
    some(output)
  of "signature_help":
    let help = project.signatureHelp(rootPackage, c.position)
    if help.isNone: return
    some(showHover(c.src, Range(start: Position(line: 1, character: 1),
                                stop: Position(line: 0, character: 0)), c.position) &
         "\n\n----- Signature help -----\n" & prettySignatureHelp(help.get))
  of "rename":
    let extra = c.data{"extra"}
    if extra != nil and extra.hasKey("renames"):
      var renames: seq[(string, string)]
      var renamed = initTable[string, string]()
      let pairs = if extra["renames"].kind == JString: parseJson(extra["renames"].getStr)
                  else: extra["renames"]
      for pair in pairs:
        renames.add (pair[0].getStr, pair[1].getStr)
        renamed[pair[0].getStr] = pair[1].getStr
      let edit = project.renameFiles(renames)
      return some(displayRename(c, c.applyWorkspaceEdit(edit), renamed, none(Range)))
    let range = project.prepareRename(rootPackage, c.position)
    if range.isNone: return
    let outcome = project.rename(rootPackage, c.position, extra["new_name"].getStr)
    if outcome.error.isSome: return some("Error response message:\n\n" & outcome.error.get)
    if outcome.edit.isNone: return
    some(displayRename(c, c.applyWorkspaceEdit(outcome.edit.get),
                       initTable[string, string](), range))
  of "completion":
    completionAnswer(c, project)
  of "action":
    actionAnswer(c, project)
  of "folding_range":
    foldingAnswer(c, project)
  of "document_symbols":
    some(debugSymbols(project.documentSymbol(rootPackage), ""))
  else: none(string)

# -- Cases ---------------------------------------------------------------------------

proc normal(text: string): string =
  ## insta trims the ends of a snapshot.
  text.strip(leading = false)

proc readCase*(line: string): Case =
  let d = parseJson(line)
  result.test = d["test"].getStr
  result.position = Position(line: d["line"].getInt, character: d["character"].getInt)
  result.src = d["src"].getStr
  result.data = d
  result.kind = result.test.split("::")[1]
  if d.hasKey("expected") and d["expected"].kind == JString:
    result.expected = some(d["expected"].getStr)
    if result.kind == "definition" and result.expected.get.startsWith("Jumping to type"):
      result.kind = "type_definition"
  elif result.test in inlineExpected:
    result.expected = some(inlineExpected[result.test])

proc readCases*(path = casesFile): seq[Case] =
  for line in lines(path):
    if line.len > 0: result.add readCase(line)

proc snapshotBody(path: string): Option[string] =
  if not fileExists(path): return
  let text = readFile(path)
  # The front matter is between the first two `---` lines.
  let first = text.find("---\n")
  let second = text.find("\n---\n", first + 3)
  some(text[second + 5 .. ^1].normal)

const checkedKinds* = ["hover", "definition", "type_definition", "reference",
                       "document_highlight", "signature_help", "rename", "completion", "action",
                       "folding_range", "document_symbols"]

const portedActions* = [
  # The code actions ported so far, by the start of their title (the
  # roadmap step lsp-code-actions goes family by family).
  "Remove unused imports", "Use `", "Replace with `", "Remove opaque from private type",
  "Assign unused Result value to `_`", "Use label shorthand syntax",
  "Remove all `echo`s from this module", "Discard unused variable", "Add extra parentheses",
  "Convert to documentation comment", "Convert to regular comment", "Convert to `0",
  "Convert to `-", "Convert to `1", "Convert to `2", "Convert to `3", "Convert to `4",
  "Convert to `5", "Convert to `6", "Convert to `7", "Convert to `8", "Convert to `9",
  "Convert to case", "Add missing patterns", "Collapse nested case",
  "Merge case branches", "Remove unreachable clauses", "Remove redundant tuples",
  "Pattern match on",
  "Convert from `use`", "Convert to `use`",
  "Expand function capture", "Interpolate string", "Convert to pipe",
  "Convert to function call", "Inline variable", "Wrap in block", "Remove block",
  "Wrap in anonymous function", "Remove anonymous function wrapper",
  "Extract variable", "Extract constant",
  "Extract function",
  "Add type annotation", "Annotate all top level definitions", "Fill labels",
  "Fill unused fields", "Remove redundant record update", "Add omitted labels",
  "Add missing type parameter", "Replace `_` with type",
  "Generate function", "Generate `", "Generate type",
  "Generate dynamic decoder", "Generate to-JSON function",
  "Rename to ", "Import `", "Did you mean `", "Unqualify ", "Qualify ", "Create "]

proc isChecked*(c: Case): bool =
  ## Whether the port answers this case: its feature is ported, and for a code
  ## action, every action it asks for.
  if c.kind notin checkedKinds: return false
  if c.kind != "action": return true
  for title in parseJson(c.data["extra"]["titles"].getStr):
    var ported = false
    for prefix in portedActions:
      if title.getStr.startsWith(prefix): ported = true
    if not ported: return false
  true

proc run*(c: Case): tuple[got, want: string, errors: seq[string]] =
  ## The port's answer for one case, and upstream's.
  let project = compileProject(c, result.errors)
  let got = answer(c, project)
  result.got = if got.isSome: got.get.normal else: "(none)"
  result.want = if c.expected.isSome: c.expected.get else: "(none)"

when isMainModule:
  let args = commandLineParams()
  if args.len >= 2 and args[0] == "join":
    let refDir = getEnv("GLEAM_REF", root / "reference" / "gleam")
    let snaps = refDir / "language-server" / "src" / "tests" / "snapshots"
    # A test may build its project more than once (rename asks twice): the
    # same case twice is kept once. Lines with `extra` hold the arguments of
    # a test's request, and go into its case.
    var order: seq[string]
    var cases = initTable[string, seq[JsonNode]]()
    var extras = initTable[string, JsonNode]()
    var seen = initHashSet[string]()
    for line in lines(args[1]):
      if line.len == 0: continue
      let d = parseJson(line)
      let test = d["test"].getStr
      if d.hasKey("extra"):
        if test notin extras: extras[test] = newJObject()
        for k, v in d["extra"]: extras[test][k] = v
        continue
      if line in seen: continue
      seen.incl line
      if test notin cases:
        order.add test
        cases[test] = @[]
      cases[test].add d
    var output = ""
    for test in order:
      let parts = test.split("::")
      var body = snapshotBody(snaps / ("gleam_language_server__" & parts.join("__") & ".snap"))
      if body.isNone and parts[^1].startsWith("test_"):
        # insta names a snapshot after its test without the `test_` prefix.
        var short = parts
        short[^1] = short[^1]["test_".len .. ^1]
        body = snapshotBody(snaps / ("gleam_language_server__" & short.join("__") & ".snap"))
      for d in cases[test]:
        if test in extras: d["extra"] = extras[test]
        d["expected"] = if body.isSome: %body.get else: newJNull()
        output.add $d & "\n"
    writeFile(casesFile, output)
    echo "wrote ", casesFile
  elif args.len >= 1 and args[0] == "check":
    let filter = if args.len > 1: args[1] else: ""
    var identical, different, skipped = 0
    for c in readCases():
      if not c.isChecked or filter notin c.test:
        inc skipped
        continue
      let (gotText, wantText, errors) = run(c)
      if gotText == wantText:
        inc identical
      else:
        inc different
        echo "ERROR ", c.test, if errors.len > 0: " [" & errors.join("; ") & "]" else: ""
        if filter.len > 0:
          echo "--- want\n", wantText, "\n--- got\n", gotText
    echo "identical ", identical, ", different ", different, " (", skipped, " other tests)"
  else:
    quit "usage: lspcheck join CASES.jsonl | check [FILTER]"
