## wildtypes: the port's type checker over the corpus, for the side quest
## *What the type checker finds in real Gleam*.
##
##   nim r -d:release tools/wildtypes.nim            every package with goldens
##   nim r -d:release tools/wildtypes.nim lustre     only packages whose path has a word
##
## Needs the corpus and its goldens (`nim r tools/corpus.nim fetch`, then
## `nim r tools/golden.nim run`): the reference build leaves each package's
## Hex dependencies in `<package>/build/packages/`, and `interface.json`, the
## public types the reference gives the package, is the oracle.
##
## For each package it types the dependencies first (in the order of
## manifest.toml), then the package, module by module in import order, as
## upstream's package compiler does (this is a small stand-in for it, not a
## port: the real one is the step package-compiler). Then:
##
## - it compares the type of every public function and constant with the
##   oracle (`ERROR` on a difference);
## - it types each module again with the annotations of its functions removed,
##   and sorts each annotated function: same type, more general type, or an
##   error without its annotations;
## - it counts, over the public functions of every distinct package: type
##   variables, the length of the type, and which named types are used.
##
## It writes `build/wildtypes/summary.json`; the post copies it to
## `docs/devlog/data/types_in_the_wild/`.
import std/[algorithm, json, os, re, sequtils, sets, strutils, tables, options]
import gleam_in_nim/[analyse, ast, build, parse, rust_debug, src_span, uid]
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error, prelude, module_interface]

const
  root = currentSourcePath().parentDir.parentDir
  cache = root / ".corpus-cache"
  outDir = root / "build" / "wildtypes"

# -- Canonical types --------------------------------------------------------
# Both sides are printed the same way: `module.Name(args)`, `fn(a) -> b`,
# `#(a, b)`, and type variables named a, b, c in the order they appear.

proc varName(i: int): string =
  if i < 26: $chr(ord('a') + i) else: "t" & $i

proc canon(t: Type, vars: var Table[uint64, int]): string =
  let t = collapseLinks(t)
  case t.kind
  of tpNamed:
    result = t.vNamed.module & "." & t.vNamed.name
    if t.vNamed.arguments.len > 0:
      var parts: seq[string]
      for a in t.vNamed.arguments: parts.add canon(a, vars)
      result.add "(" & parts.join(", ") & ")"
  of tpFn:
    var parts: seq[string]
    for a in t.vFn.arguments: parts.add canon(a, vars)
    result = "fn(" & parts.join(", ") & ") -> " & canon(t.vFn.returns, vars)
  of tpTuple:
    var parts: seq[string]
    for a in t.vTuple.elements: parts.add canon(a, vars)
    result = "#(" & parts.join(", ") & ")"
  of tpVar:
    let v = t.vVar.typ
    let id = case v.kind
      of tvUnbound: v.vUnbound.id
      of tvGeneric: v.vGeneric.id
      of tvLink: 0'u64
    if id notin vars: vars[id] = vars.len
    result = varName(vars[id])

proc canon(t: Type): string =
  var vars = initTable[uint64, int]()
  canon(t, vars)

proc canonJson(t: JsonNode, vars: var Table[int, int]): string =
  case t["kind"].getStr
  of "named":
    result = t["module"].getStr & "." & t["name"].getStr
    if t["parameters"].len > 0:
      var parts: seq[string]
      for a in t["parameters"]: parts.add canonJson(a, vars)
      result.add "(" & parts.join(", ") & ")"
  of "fn":
    var parts: seq[string]
    for a in t["parameters"]: parts.add canonJson(a, vars)
    result = "fn(" & parts.join(", ") & ") -> " & canonJson(t["return"], vars)
  of "tuple":
    var parts: seq[string]
    for a in t["elements"]: parts.add canonJson(a, vars)
    result = "#(" & parts.join(", ") & ")"
  of "variable":
    let id = t["id"].getInt
    if id notin vars: vars[id] = vars.len
    result = varName(vars[id])
  else: raiseAssert "unknown kind " & t["kind"].getStr

proc canonJsonFn(f: JsonNode): string =
  var vars = initTable[int, int]()
  var parts: seq[string]
  for p in f["parameters"]: parts.add canonJson(p["type"], vars)
  "fn(" & parts.join(", ") & ") -> " & canonJson(f["return"], vars)

proc canonJsonConst(c: JsonNode): string =
  var vars = initTable[int, int]()
  canonJson(c["type"], vars)

# -- Packages ---------------------------------------------------------------

type
  Source = object
    name: string        ## module name, `wisp/internal`
    path: string
    text: string
    module: UntypedModule

  PackageResult = object
    name: string
    modules: Table[string, ModuleInterface]
    sources: seq[Source]
    failed: seq[string]  ## modules the port could not type, with the reason

proc readTarget(packageDir: string): Target =
  let toml = packageDir / "gleam.toml"
  if fileExists(toml):
    for line in lines(toml):
      if line.strip.startsWith("target") and "javascript" in line:
        return tgJavascript
  tgErlang

var localPaths = initTable[string, string]()
  ## Path dependencies (`source = "local"`) of the last manifest read.

proc manifestOrder(packageDir: string): seq[string] =
  ## The packages of manifest.toml, dependencies before what needs them.
  let path = packageDir / "manifest.toml"
  if not fileExists(path): return
  var requires = initOrderedTable[string, seq[string]]()
  localPaths.clear()
  for line in lines(path):
    var m: array[2, string]
    if line.match(re"""\s*\{\s*name\s*=\s*"([^"]+)".*requirements\s*=\s*\[([^\]]*)\]""", m):
      var reqs: seq[string]
      for r in m[1].split(','):
        let r = r.strip.strip(chars = {'"'})
        if r.len > 0: reqs.add r
      requires[m[0]] = reqs
      var p: array[1, string]
      if line.find(re"""source\s*=\s*"local",\s*path\s*=\s*"([^"]+)"""", p) >= 0:
        localPaths[m[0]] = p[0]
  var done = initHashSet[string]()
  var order: seq[string]
  proc visit(n: string) =
    if n in done or n notin requires: return
    done.incl n
    for r in requires[n]: visit(r)
    order.add n
  var names = toSeq(requires.keys)
  names.sort()
  for n in names: visit(n)
  order

proc collectSources(srcDir: string): seq[Source] =
  if not dirExists(srcDir): return
  for path in walkDirRec(srcDir):
    if path.endsWith(".gleam"):
      let rel = path.relativePath(srcDir).changeFileExt("").replace('\\', '/')
      result.add Source(name: rel, path: path, text: readFile(path))

var ids = newUniqueIdGenerator()
var preludeModule = buildPrelude(ids)

var importsOf = initTable[string, seq[string]]()
  ## The modules each typed module imports, for the closure above.

proc typeModule(source: Source, module: UntypedModule, package: string, target: Target,
                importable: Table[string, ModuleInterface],
                errors: var seq[string]): Option[TypedModule] =
  let sink: WarningSink = proc (warning: Warning) = discard
  # Only the prelude and the modules this one imports: the analyser copies the
  # table it is given, and the corpus has packages with hundreds of modules.
  # Imports of imports too: a record access reads the accessors of the module
  # that defines the record's type.
  var direct = initTable[string, ModuleInterface]()
  direct[PRELUDE_MODULE_NAME] = importable[PRELUDE_MODULE_NAME]
  var todo: seq[string]
  for (dep, _) in module.dependencies(target): todo.add dep
  while todo.len > 0:
    let dep = todo.pop
    if dep in direct or dep notin importable: continue
    direct[dep] = importable[dep]
    for d in importsOf.getOrDefault(dep): todo.add d
  try:
    let outcome = ModuleAnalyzerConstructor(
      target: target, ids: ids, origin: orSrc, importableModules: direct,
      warnings: sink, targetSupport: tsEnforced,
      packageConfig: AnalysedPackage(name: package),
    ).inferModule(module, initLineNumbers(source.text), source.path)
    case outcome.kind
    of ocOk: return some(outcome.vOk)
    of ocPartialFailure:
      for e in outcome.errors: errors.add ($e.kind & " " & debugRepr(e).replace("\n", " "))
      return some(outcome.partial)
    of ocTotalFailure:
      for e in outcome.vTotalFailure: errors.add ($e.kind & " " & debugRepr(e).replace("\n", " "))
  except AssertionDefect as defect:
    errors.add "unported: " & defect.msg.splitLines[0]
  except CatchableError as e:
    errors.add "exception: " & e.msg.splitLines[0]

proc parseSources(sources: var seq[Source], failed: var seq[string]) =
  var kept: seq[Source]
  for s in sources.mitems:
    var warnings: ParserWarnings
    let parsed = parseModule(s.text, warnings)
    if not parsed.isOk:
      failed.add s.name & ": syntax error"
      continue
    s.module = parsed.value.module
    s.module.name = s.name
    kept.add s
  sources = kept

proc importOrder(sources: seq[Source], target: Target): seq[int] =
  var byName = initTable[string, int]()
  for i, s in sources: byName[s.name] = i
  var state = newSeq[int](sources.len)  # 0 new, 1 visiting, 2 done
  var found: seq[int]
  proc visit(i: int) =
    if state[i] != 0: return
    state[i] = 1
    for (dep, _) in sources[i].module.dependencies(target):
      if dep in byName: visit(byName[dep])
    state[i] = 2
    found.add i
  var order = toSeq(0 ..< sources.len)
  order.sort(proc (a, b: int): int = cmp(sources[a].name, sources[b].name))
  for i in order: visit(i)
  found

proc typePackage(name, dir: string, target: Target,
                 importable: var Table[string, ModuleInterface]): PackageResult =
  result.name = name
  var sources = collectSources(dir / "src")
  parseSources(sources, result.failed)
  for i in importOrder(sources, target):
    importsOf[sources[i].name] = sources[i].module.dependencies(target).mapIt(it[0])
    var errors: seq[string]
    let typed = typeModule(sources[i], sources[i].module, name, target, importable, errors)
    if typed.isSome:
      importable[sources[i].name] = typed.get.typeInfo
      result.modules[sources[i].name] = typed.get.typeInfo
    if errors.len > 0:
      result.failed.add sources[i].name & ": " & errors[0].split(' ')[0]
  result.sources = sources

# -- Annotations ------------------------------------------------------------

proc stripped(module: UntypedModule, names: var seq[(string, int, int)]): UntypedModule =
  ## The module with the annotations of its Gleam functions removed.
  result = module
  for d in result.definitions.mitems:
    if d.definition.kind != dfFunction: continue
    template f: untyped = d.definition.vFunction
    if f.externalErlang.isSome or f.externalJavascript.isSome or f.name.isNone: continue
    var annotated = f.returnAnnotation.isSome
    for a in f.arguments:
      if a.annotation.isSome: annotated = true
    if not annotated: continue
    names.add (f.name.get[1], f.location.start.int, f.endPosition)
    f.returnAnnotation = none(TypeAst)
    for a in f.arguments.mitems: a.annotation = none(TypeAst)

type Tally = object
  errorKinds: CountTable[string]
  same, general, errors: int
  generalExamples: seq[(string, string, string)]   ## function, annotated, inferred
  errorExamples: seq[(string, string)]

proc annotationCheck(pkg: PackageResult, target: Target,
                     importable: Table[string, ModuleInterface], tally: var Tally) =
  for s in pkg.sources:
    if s.name notin pkg.modules: continue
    var names: seq[(string, int, int)]
    let bare = stripped(s.module, names)
    if names.len == 0: continue
    var errors: seq[string]
    let typed = typeModule(s, bare, pkg.name, target, importable, errors)
    let before = pkg.modules[s.name]
    var errorStarts: seq[int]
    var errorKinds: seq[string]
    for e in errors:
      errorKinds.add e.split(' ')[0]
      var m: array[1, string]
      if e.find(re"start: (\d+)", m) >= 0: errorStarts.add parseInt(m[0])
      else: errorStarts.add -1
    for (n, first, last) in names:
      if n notin before.values: continue
      var failed = false
      for k, start in errorStarts:
        if start == -1 or (start >= first and start <= last):
          if not failed: tally.errorKinds.inc errorKinds[k]
          failed = true
      let annotated = canon(before.values[n].typ)
      let qualified = pkg.name & "/" & s.name & "." & n
      if failed or typed.isNone or n notin typed.get.typeInfo.values:
        inc tally.errors
        if tally.errorExamples.len < 40: tally.errorExamples.add (qualified, annotated)
        continue
      let inferred = canon(typed.get.typeInfo.values[n].typ)
      if inferred == annotated: inc tally.same
      else:
        inc tally.general
        if tally.generalExamples.len < 200:
          tally.generalExamples.add (qualified, annotated, inferred)

# -- Main -------------------------------------------------------------------

proc main() =
  let words = commandLineParams()
  createDir outDir
  var packages: seq[(string, string)]   # (golden dir, package dir)
  for iface in walkDirRec(cache / "golden"):
    if not iface.endsWith("interface.json"): continue
    let goldenDir = iface.parentDir
    let rel = goldenDir.relativePath(cache / "golden")
    let parts = rel.split('/')
    let pkgPath = if parts[1] == "_root": parts[0] else: parts[0] / parts[1 .. ^1].join("/")
    if words.len > 0 and not words.anyIt(it in rel): continue
    packages.add (goldenDir, cache / pkgPath)
  packages.sort()

  var depCache = initTable[string, PackageResult]()   # name@version@target
  var seenPackages = initHashSet[string]()
  var stats = %*{"packages": 0, "modules": 0, "modules_typed": 0, "functions": 0,
                 "constants": 0, "identical": 0, "different": 0}
  var funcs: seq[JsonNode]
  var named = initCountTable[string]()    ## public functions whose type names it
  var namedPackages = initTable[string, HashSet[string]]()
  var tally: Tally
  var failures: seq[string]
  var differences: seq[string]

  for (goldenDir, dir) in packages:
    let iface = parseJson(readFile(goldenDir / "interface.json"))
    let name = iface["name"].getStr
    let target = readTarget(dir)
    var importable = initTable[string, ModuleInterface]()
    importable[PRELUDE_MODULE_NAME] = preludeModule
    for dep in manifestOrder(dir):
      let depDir =
        if dep in localPaths: normalizedPath(dir / localPaths[dep])
        else: dir / "build" / "packages" / dep
      if not dirExists(depDir) or dep == name: continue
      var version = ""
      let toml = depDir / "gleam.toml"
      if fileExists(toml):
        for line in lines(toml):
          if line.startsWith("version"): version = line.split('"')[1]; break
      let key = dep & "@" & version & "@" & $target & "@" & (if dep in localPaths: depDir else: "")
      if key notin depCache:
        # Its own dependencies are in `importable` already (manifest order).
        depCache[key] = typePackage(dep, depDir, target, importable)
      else:
        for m, i in depCache[key].modules: importable[m] = i
    let pkg = typePackage(name, dir, target, importable)
    stderr.writeLine "typed ", name, " (", dir.relativePath(cache), "): ", pkg.modules.len, "/", pkg.sources.len
    stats["packages"] = %(stats["packages"].getInt + 1)
    stats["modules"] = %(stats["modules"].getInt + pkg.sources.len)
    stats["modules_typed"] = %(stats["modules_typed"].getInt + pkg.modules.len)
    for f in pkg.failed: failures.add name & "/" & f

    # Compare with the oracle.
    for moduleName, m in iface["modules"]:
      if moduleName notin pkg.modules: continue
      let mine = pkg.modules[moduleName]
      for fname, f in m["functions"]:
        stats["functions"] = %(stats["functions"].getInt + 1)
        let want = canonJsonFn(f)
        let got = if fname in mine.values: canon(mine.values[fname].typ) else: "(missing)"
        if want == got: stats["identical"] = %(stats["identical"].getInt + 1)
        else:
          stats["different"] = %(stats["different"].getInt + 1)
          differences.add name & "/" & moduleName & "." & fname & "\n  reference " & want & "\n  port      " & got
      for cname, c in m["constants"]:
        stats["constants"] = %(stats["constants"].getInt + 1)
        let want = canonJsonConst(c)
        let got = if cname in mine.values: canon(mine.values[cname].typ) else: "(missing)"
        if want == got: stats["identical"] = %(stats["identical"].getInt + 1)
        else:
          stats["different"] = %(stats["different"].getInt + 1)
          differences.add name & "/" & moduleName & "." & cname & "\n  reference " & want & "\n  port      " & got

    # Distinct packages only for the counts and the annotation check.
    if name in seenPackages: continue
    seenPackages.incl name
    annotationCheck(pkg, target, importable, tally)
    for moduleName, m in iface["modules"]:
      if moduleName notin pkg.modules: continue
      let mine = pkg.modules[moduleName]
      for fname, _ in m["functions"]:
        if fname notin mine.values: continue
        var vars = initTable[uint64, int]()
        let t = canon(mine.values[fname].typ, vars)
        funcs.add %*{"package": name, "module": moduleName, "name": fname,
                     "type": t, "vars": vars.len, "length": t.len}
        for w in toHashSet(t.findAll(re"[a-z_/0-9]+\.[A-Z][A-Za-z0-9]*")):
          named.inc w
          namedPackages.mgetOrPut(w, initHashSet[string]()).incl name

  for d in differences: echo "ERROR different ", d
  writeFile(outDir / "failures.txt", failures.join("\n") & "\n")
  funcs.sort(proc (a, b: JsonNode): int = cmp(b["vars"].getInt, a["vars"].getInt))
  var byVars = newJArray()
  for f in funcs[0 ..< min(25, funcs.len)]: byVars.add f
  funcs.sort(proc (a, b: JsonNode): int = cmp(b["length"].getInt, a["length"].getInt))
  var byLength = newJArray()
  for f in funcs[0 ..< min(25, funcs.len)]: byLength.add f
  var varHistogram = initCountTable[int]()
  for f in funcs: varHistogram.inc f["vars"].getInt
  var hist = newJObject()
  for k in 0 .. 12:
    if varHistogram[k] > 0: hist[$k] = %varHistogram[k]
  # Ranked by how many packages use a type, then by functions.
  var ranked = toSeq(named.pairs)
  ranked.sort(proc (a, b: (string, int)): int =
    result = cmp(namedPackages[b[0]].len, namedPackages[a[0]].len)
    if result == 0: result = cmp(b[1], a[1]))
  var topNamed = newJArray()
  for (k, v) in ranked[0 ..< min(30, ranked.len)]:
    topNamed.add %*{"type": k, "functions": v, "packages": namedPackages[k].len}
  var general = newJArray()
  for (f, a, b) in tally.generalExamples: general.add %*{"function": f, "annotated": a, "inferred": b}
  tally.errorKinds.sort()
  var kinds = newJObject()
  for k, v in tally.errorKinds: kinds[k] = %v
  var errs = newJArray()
  for (f, a) in tally.errorExamples: errs.add %*{"function": f, "annotated": a}
  stats["distinct_packages"] = %seenPackages.len
  stats["public_functions_counted"] = %funcs.len
  stats["failures"] = %failures.len
  let summary = %*{"totals": stats, "most_generic": byVars, "longest": byLength,
    "type_variables": hist, "named_types": topNamed,
    "annotations": {"same": tally.same, "more_general": tally.general, "errors": tally.errors, "error_kinds": kinds,
                    "more_general_examples": general, "error_examples": errs}}
  writeFile(outDir / "summary.json", summary.pretty & "\n")
  echo "wildtypes: ", stats["packages"].getInt, " packages, ", stats["modules_typed"].getInt, "/",
    stats["modules"].getInt, " modules typed, ", stats["identical"].getInt, " identical, ",
    stats["different"].getInt, " different, ", failures.len, " failures; annotations same ",
    tally.same, ", more general ", tally.general, ", errors ", tally.errors

main()
