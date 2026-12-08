## port-of: compiler-core/src/docs/tests.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/docs/tests.rs.

## The tests of the documentation generator, replayed: the Rust test file and
## its 47 snapshots are copied unchanged in tests/golden/docs/, and the inputs
## are read from the Rust source (`assert_documentation!` calls through
## tools/harvest.nim, the `let` statements of the other tests as their string
## literals), so nothing is retyped. The handful of tests that assert with
## `contains` and build a `Repository` by hand are written out here.

import std/[algorithm, options, os, sets, strutils, tables, times, unittest]
import ../src/gleam_in_nim/[analyse, ast, build, config, docs, error, http_uri, io, paths,
                            parse, uid, warning]
import ../src/gleam_in_nim/build/[module, package_compiler, package_loader, telemetry]
import ../src/gleam_in_nim/hexpm/version
import ../src/gleam_in_nim/io/memory
import ../src/gleam_in_nim/parse/extra
import ../src/gleam_in_nim/typ/[module_interface, prelude]
import ../src/gleam_in_nim/typ/error as typeerror
import ../src/gleam_in_nim/typ
import ../tools/harvest

const
  golden = currentSourcePath().parentDir / "golden" / "docs"
  testsRs = staticRead("golden/docs/tests.rs")

proc snapshot(name: string): string =
  ## The body of an insta snapshot, after its front matter; insta compares
  ## without the trailing newlines.
  let text = readFile(golden / "gleam_core__docs__tests__" & name & ".snap")
  let lines = text.split('\n')
  doAssert lines[0] == "---"
  var i = 1
  while lines[i] != "---": inc i
  lines[i + 1 .. ^1].join("\n").strip(leading = false)

# --- compile and compile_with_markdown_pages ------------------------------------

proc compileWithMarkdownPages(config: PackageConfig, modules: seq[(string, string)],
                              markdownPages: seq[(string, string)],
                              hexPublish = none(DocContext)): string =
  let fs = newInMemoryFileSystem()
  for (name, src) in modules:
    fs.write("src/" & name, src)

  # We're saving the pages under a different `InMemoryFileSystem` for these
  # tests so we don't have to juggle with borrows and lifetimes.
  let pagesFs = newInMemoryFileSystem()
  for (title, src) in markdownPages:
    pagesFs.write(title & ".md", src)

  let ids = newUniqueIdGenerator()
  let typeManifests = newTable[string, ModuleInterface]()
  let definedModules = newTable[string, DefinedModuleOrigin]()
  let warnings = newWarningEmitter(newVectorWarningEmitterIO())
  let target = TargetCodegenConfiguration(kind: tcErlang, appFile: none(ErlangAppCodegenConfiguration),
                                          output: eoBinary)
  let root = ""
  let build = io.joinPath(root, "build")
  let lib = io.joinPath(root, "lib")
  let paths = newProjectPaths(root)
  var compiler = newPackageCompiler(config, mdDev, root, build, lib, target, ids, fs)
  compiler.writeEntrypoint = false
  compiler.writeMetadata = false
  let outcome = compiler.compile(warnings, typeManifests, definedModules, newStaleTracker(),
                                 new HashSet[string], nullTelemetry())
  doAssert outcome.kind == ocOk, "the package should compile"
  var modules = outcome.vOk.modules
  for module in modules.mitems:
    module.attachDocAndModuleComments()

  var docsPages: seq[DocsPage]
  for (title, _) in markdownPages:
    docsPages.add DocsPage(title: title, path: title & ".html", source: title & ".md")

  var files = generateHtml(paths, DocumentationConfig(
    packageConfig: config,
    dependencies: initTable[string, Dependency](),
    analysed: modules,
    docsPages: docsPages,
    renderingTimestamp: fromUnix(0),
    context: hexPublish.get(dcHexPublish)), pagesFs)
  files.sort(proc (a, b: OutputFile): int = cmp(a.path, b.path))
  for file in files:
    if not file.path.endsWith(".html"): continue
    result.add "//// " & file.path & "\n\n" &
      file.content.vText.replace(CompilerVersion, "GLEAM_VERSION_HERE") & "\n\n"

proc compile(config: PackageConfig, modules: seq[(string, string)]): string =
  compileWithMarkdownPages(config, modules, @[])

proc testProjectConfig(): PackageConfig =
  result = defaultPackageConfig()
  result.name = "test_project_name"

proc inputsOf(test: string): (seq[(string, string)], seq[(string, string)]) =
  ## The modules (`name.gleam`, source) and the Markdown pages (title, source)
  ## of a test that calls `compile` or `compile_with_markdown_pages`: the
  ## string literals of its body, after the name of the package.
  let literals = stringLiterals(rustFunctionBody(testsRs, test))
  doAssert literals[0] == "test_project_name"
  var i = 1
  while i + 1 < literals.len:
    if literals[i].endsWith(".gleam"): result[0].add (literals[i], literals[i + 1])
    else: result[1].add (literals[i], literals[i + 1])
    i += 2

# --- compile_documentation --------------------------------------------------------

proc analyse(name, src, package: string, ids: UniqueIdGenerator,
             modules: ImportableModules, directDependencies: HashSet[string],
             targetSupport: TargetSupport): TypedModule =
  var parserWarnings: ParserWarnings
  let parsed = parseModule(src, parserWarnings)
  doAssert parsed.isOk, "syntax error"
  var ast = parsed.value.module
  ast.name = name
  let outcome = ModuleAnalyzerConstructor(
    target: tgErlang,
    ids: ids,
    origin: orSrc,
    importableModules: modules,
    warnings: proc (warning: typeerror.Warning) = discard,
    directDependencies: directDependencies,
    devDependencies: toHashSet(["dev_dependency"]),
    targetSupport: targetSupport,
    packageConfig: AnalysedPackage(name: package),
  ).inferModule(ast, initLineNumbers(src), "")
  doAssert outcome.kind == ocOk, "should successfully infer"
  outcome.vOk

proc compileModule(moduleName, src: string, deps: seq[(string, string, string)]): TypedModule =
  ## `type_::tests::compile_module`
  let ids = newUniqueIdGenerator()
  var modules: ImportableModules = newTable[string, ModuleInterface]()
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  var directDependencies = initHashSet[string]()
  for (package, name, moduleSrc) in deps:
    let module = analyse(name, moduleSrc, package, ids, modules, initHashSet[string](),
                         tsNotEnforced)
    modules[name] = module.typeInfo
    if package != "non-dependency-package":
      directDependencies.incl package
  analyse(moduleName, src, "thepackage", ids, modules, directDependencies, tsEnforced)

proc compileDocumentation(moduleName, moduleSrc: string,
                          modules: seq[(string, string, string)],
                          dependencyKind: DependencyKind, options: PrintOptions): string =
  let module = compileModule(moduleName, moduleSrc, modules)

  var config = defaultPackageConfig()
  config.name = "thepackage"
  let paths = newProjectPaths("/")
  let buildModule = BuildModule(name: "main", code: moduleSrc, inputPath: "/", origin: orSrc,
                                ast: module)

  let sourceLinks = newSourceLinker(paths, config, buildModule)

  var dependencies = initTable[string, Dependency]()
  for (package, _, _) in modules:
    dependencies[package] = Dependency(version: Version.parse("1.0.0").value,
                                       kind: dependencyKind)

  let printer = newDocsPrinter(module.typeInfo.package, module.name, module.names,
                               dependencies)
  printer.setOptions(options)

  let types = printer.typeDefinitions(sourceLinks, module.definitions)
  let values = printer.valueDefinitions(sourceLinks, module.definitions)

  var output = "---- SOURCE CODE\n"
  for (_, name, src) in modules:
    output.add "-- " & name & ".gleam\n" & src & "\n\n"
  output.add "-- " & moduleName & ".gleam\n" & moduleSrc

  if types.len > 0:
    output.add "\n\n---- TYPES"
  for typ in types:
    output.add "\n\n--- " & typ.name
    if typ.documentation.len > 0:
      output.add "\n" & typ.documentation
    output.add "\n<pre><code>" & typ.definition & "</code></pre>"
    if typ.constructors.len > 0:
      output.add "\n\n-- CONSTRUCTORS"
    for constructor in typ.constructors:
      output.add "\n\n"
      if constructor.documentation.len > 0:
        output.add constructor.documentation & "\n"
      output.add "<pre><code>" & constructor.definition & "</code></pre>"

  if values.len > 0:
    output.add "\n\n---- VALUES"
  for value in values:
    output.add "\n\n--- " & value.name
    if value.documentation.len > 0:
      output.add "\n" & value.documentation
    output.add "\n<pre><code>" & value.definition & "</code></pre>"
  output

const
  ONLY_LINKS = PrintOptions(printHighlighting: false, printHtml: true)
  NONE = PrintOptions(printHighlighting: false, printHtml: false)

proc tupleArgs(code: string): seq[string] =
  ## The strings of a Rust tuple such as `("gleam/dict", "pub type Dict(a, b)")`.
  stringLiterals(code)

proc replayDocumentation(c: Case): string =
  ## The arms of `assert_documentation!`.
  var args = c.args
  var options = allPrintOptions()
  if args[^1].kind == akCode and args[^1].text in ["ONLY_LINKS", "NONE"]:
    options = if args[^1].text == "ONLY_LINKS": ONLY_LINKS else: NONE
    args.setLen(args.len - 1)
  var kind = dkHex
  var deps: seq[(string, string, string)]
  var strings: seq[string]
  for arg in args:
    if arg.kind == akString:
      strings.add arg.text
      continue
    var code = arg.text
    if code.startsWith("git:"):
      kind = dkGit
      code = code[4 .. ^1]
    elif code.startsWith("path:"):
      kind = dkPath
      code = code[5 .. ^1]
    let parts = tupleArgs(code)
    if parts.len == 3: deps.add (parts[0], parts[1], parts[2])
    else: deps.add ("thepackage", parts[0], parts[1])
  # The source of the module, and before it its name when it is not `main`.
  let moduleName = if strings.len == 2: strings[0] else: "main"
  compileDocumentation(moduleName, strings[^1], deps, kind, options)

# --- generate_search_data ---------------------------------------------------------

proc generateSearchData(moduleName, moduleSrc: string): string =
  let module = compileModule(moduleName, moduleSrc, @[])
  var config = defaultPackageConfig()
  config.name = "thepackage"
  let paths = newProjectPaths("/")
  let buildModule = BuildModule(name: "main", code: moduleSrc, inputPath: "/", origin: orSrc,
                                ast: module)
  let sourceLinks = newSourceLinker(paths, config, buildModule)
  let printer = newDocsPrinter(module.typeInfo.package, module.name, module.names,
                               initTable[string, Dependency]())
  var searchItems: seq[SearchItem]
  let types = printer.typeDefinitions(sourceLinks, module.definitions)
  let values = printer.valueDefinitions(sourceLinks, module.definitions)
  searchItems.add searchItemForModule(buildModule)
  for typ in types: searchItems.add searchItemForType(moduleName, typ)
  for value in values: searchItems.add searchItemForValue(moduleName, value)

  result = "------ SOURCE CODE\n" & moduleSrc & "\n------------------------------------\n\n"
  for item in searchItems:
    let typ = case item.typ
      of sitValue: "Value"
      of sitModule: "Module"
      of sitPage: "Page"
      of sitType: "Type"
    result.add "TITLE:         " & item.title & "\nPARENT TITLE:  " & item.parentTitle &
      "\nTYPE:          " & typ & "\nREFERENCE:     " & item.reference & "\nCONTENT:\n" &
      item.content & "\n------------------------------------\n"

proc sampleSearchData(): SearchData =
  ## `create_sample_search_data`: four items, four strings each.
  let literals = stringLiterals(rustFunctionBody(testsRs, "create_sample_search_data"))
  let kinds = [sitModule, sitType, sitValue, sitValue]
  doAssert literals.len == 16
  for i, kind in kinds:
    result.items.add SearchItem(typ: kind, parentTitle: literals[4 * i],
      title: literals[4 * i + 1], content: literals[4 * i + 2],
      reference: literals[4 * i + 3])

func isReplayable(c: Case): bool =
  ## A call of `assert_documentation!` in a test, not inside its own definition.
  if c.macroName != "assert_documentation": return false
  for arg in c.args:
    if '$' in arg.text: return false
  true

# --- the tests --------------------------------------------------------------------

proc same(actual, expected: string): bool =
  result = actual.strip(leading = false) == expected
  if not result:
    let a = actual.strip(leading = false).splitLines
    let b = expected.splitLines
    for i in 0 ..< max(a.len, b.len):
      let x = if i < a.len: a[i] else: "<none>"
      let y = if i < b.len: b[i] else: "<none>"
      if x != y:
        echo "  first difference at line ", i + 1, "\n  port:      ", x, "\n  reference: ", y
        break

suite "docs: upstream's snapshots":
  for c in harvestSource(testsRs, "compiler-core/src/docs/tests.rs"):
    if not c.isReplayable: continue
    let c = c
    test c.test:
      check same(replayDocumentation(c), snapshot(c.test))

  for name in ["hello_docs", "ignored_argument_is_called_arg", "tables",
               "long_function_wrapping", "internal_definitions_are_not_included",
               "discarded_arguments_are_not_shown",
               "docs_of_a_type_constructor_are_not_used_by_the_following_function",
               "markdown_code_from_function_comment_is_trimmed",
               "markdown_code_from_module_comment_is_trimmed",
               "markdown_code_from_standalone_pages_is_not_trimmed",
               "canonical_link", "no_hex_publish"]:
    let name = name
    test name:
      let (modules, pages) = inputsOf(name)
      let context =
        if "DocContext::Build" in rustFunctionBody(testsRs, name): some(dcBuild)
        else: none(DocContext)
      check same(compileWithMarkdownPages(testProjectConfig(), modules, pages, context),
                 snapshot(name))

  for name in ["search_item_for_custom_type", "search_item_for_type_alias",
               "search_item_for_function", "search_item_for_constant"]:
    let name = name
    test name:
      let literals = stringLiterals(rustFunctionBody(testsRs, name))
      check same(generateSearchData(literals[0], literals[1]), snapshot(name))

  test "output_of_search_data_json":
    check same(sampleSearchData().toJson, snapshot("output_of_search_data_json"))

suite "docs: upstream's other tests":
  test "ensure_search_data_matches_exdocs_search_data_model_specification":
    let json = sampleSearchData().toJson
    for key in ["\"items\":", "\"proglang\":", "\"type\":", "\"parentTitle\":", "\"title\":",
                "\"doc\":", "\"ref\":"]:
      check key in json

  for name in ["doc_for_commented_definitions_is_not_included_in_next_constant",
               "doc_for_commented_definitions_is_not_included_in_next_type",
               "doc_for_commented_definitions_is_not_included_in_next_function",
               "doc_for_commented_definitions_is_not_included_in_next_type_alias"]:
    let name = name
    test name:
      let (modules, _) = inputsOf(name)
      check "Not included!" notin compile(testProjectConfig(), modules)

  proc hosted(kind: RepositoryKind, user, repo: string, path = none(string),
              tagPrefix = none(string), host = ""): Repository =
    var fields = RepositoryHosted(user: user, repo: repo, path: path, tagPrefix: tagPrefix)
    if host.len > 0: fields.host = parseUri(host).value
    case kind
    of rpGitHub: Repository(kind: rpGitHub, vHosted: fields)
    of rpForgejo: Repository(kind: rpForgejo, vHosted: fields)
    else: raiseAssert "not used by the tests"

  proc withRepository(repository: Repository): PackageConfig =
    result = testProjectConfig()
    result.repository = some(repository)

  test "source_link_for_github_repository":
    let config = withRepository(hosted(rpGitHub, "wibble", "wobble"))
    check "https://github.com/wibble/wobble/blob/v0.1.0/src/app.gleam#L1" in
      compile(config, @[("app.gleam", "pub type Wibble = Int")])

  test "source_link_for_github_repository_with_path_and_tag_prefix":
    let config = withRepository(hosted(rpGitHub, "wibble", "wobble",
                                       some("path/to/package"), some("subdir-")))
    check "https://github.com/wibble/wobble/blob/subdir-v0.1.0/path/to/package/src/app.gleam#L1" in
      compile(config, @[("app.gleam", "pub type Wibble = Int")])

  test "gitea_repository_url_has_no_double_slash":
    let repo = hosted(rpForgejo, "person", "forgejo_bug", host = "https://code.example.org/")
    check repo.url == "https://code.example.org/person/forgejo_bug"

  test "forgejo_single_line_definition":
    let config = withRepository(hosted(rpForgejo, "wibble", "wobble",
                                       host = "https://code.example.org/"))
    check "https://code.example.org/wibble/wobble/src/tag/v0.1.0/src/app.gleam#L1" in
      compile(config, @[("app.gleam", "pub type Wibble = Int")])

  test "forgejo_multiple_line_definition":
    let config = withRepository(hosted(rpForgejo, "wibble", "wobble",
                                       host = "https://code.example.org/"))
    check "https://code.example.org/wibble/wobble/src/tag/v0.1.0/src/app.gleam#L1-L3" in
      compile(config, @[("app.gleam", "pub type Wibble \n\n= Int")])

  test "page_unnest_test":
    # Pages
    check pageUnnest("wibble.html") == "."
    check pageUnnest("/wibble.html") == "."
    check pageUnnest("/wibble/woo.html") == ".."
    check pageUnnest("/wibble/wobble/woo.html") == "../.."
    # Modules
    check pageUnnest("string") == "."
    check pageUnnest("gleam/string") == ".."
    check pageUnnest("gleam/string/inspect") == "../.."

  test "every snapshot is replayed":
    var replayed = 0
    for c in harvestSource(testsRs):
      if c.isReplayable: inc replayed
    # 31 `assert_documentation!`, 12 pages, 4 search items, the search JSON.
    check replayed + 12 + 4 + 1 == 47
    var files = 0
    for _ in walkFiles(golden / "*.snap"): inc files
    check files == 47

proc commentedDefinitionDoc(name: string): (string, string) =
  ## Upstream's test `name` compiles one module and checks that the documentation
  ## of a commented-out definition is not in the output: the source and the
  ## text, read from the Rust test (tests.rs, copied in golden/docs).
  let strings = stringLiterals(rustFunctionBody(testsRs, name))
  # config.name, the module's path, its source, and the text it must not hold.
  doAssert strings.len == 4
  var config = defaultPackageConfig()
  config.name = strings[0]
  (compile(config, @[(strings[1], strings[2])]), strings[3])

suite "docs: a doc comment before a commented-out definition":
  test "doc_for_commented_definitions_is_not_included_in_next_constant":
    let (output, text) = commentedDefinitionDoc("doc_for_commented_definitions_is_not_included_in_next_constant")
    check text notin output and "Included!" in output
  test "doc_for_commented_definitions_is_not_included_in_next_type":
    let (output, text) = commentedDefinitionDoc("doc_for_commented_definitions_is_not_included_in_next_type")
    check text notin output and "Included!" in output
  test "doc_for_commented_definitions_is_not_included_in_next_function":
    let (output, text) = commentedDefinitionDoc("doc_for_commented_definitions_is_not_included_in_next_function")
    check text notin output and "Included!" in output
  test "doc_for_commented_definitions_is_not_included_in_next_type_alias":
    let (output, text) = commentedDefinitionDoc("doc_for_commented_definitions_is_not_included_in_next_type_alias")
    check text notin output and "Included!" in output
