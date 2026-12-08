## The Nim half of the differential test of the reference tracker
## (`src/gleam_in_nim/reference_tracker.nim`): reads scripts of calls and
## prints what the tracker recorded, as the Rust driver does
## (`tests/differential/types/src/refs.rs`, run as `types-driver refs`).
##
##   refdump gen COUNT SEED     COUNT random scripts on stdout
##   refdump answer FILE OUT    the port's answers to the scripts of FILE
##
## A script is one call per line, and scripts are separated by a line `==`:
##
##   begin                                  begin_constant
##   constant NAME PUBLICITY S E            register_constant
##   value NAME KIND PUBLICITY S E          register_value
##   type NAME KIND PUBLICITY S E           register_type
##   current NAME                           set_current_node
##   module USED MODULE S E MS ME [AS AE]   register_module
##   aliased USED MODULE AS AE IS IE MS ME  register_aliased_module
##   vref MODULE NAME REFERENCED S E KIND   register_value_reference
##   tref MODULE NAME REFERENCED S E KIND   register_type_reference
##   typecg NAME                            register_type_reference_in_call_graph
##   modalias NAME                          register_module_reference_by_alias
##   label OWNER LABEL S E l|s              register_label_reference
##   labeldef OWNER LABEL S E VARIANT|-     register_label_definition
##
## PUBLICITY is pub, priv or int; an entity KIND is fn, const, ctor, type, or
## imod:M, alias:M, ictor:M, itype:M, ivalue:M; a reference KIND is q:ALIAS:S:E,
## u, imp:S:E, def or alias; an OWNER is r:MODULE:NAME or f:MODULE:NAME.
##
## The answer is `== N` (the number of calls), then the unused entities and
## every recorded reference, one per line in Rust's debug format, sorted; or
## `panic` when upstream would panic (an edge from a node that does not exist).
import std/[algorithm, options, os, random, strutils, tables]
import gleam_in_nim/[ast, reference, reference_tracker, src_span]

proc dq(s: string): string = "\"" & s & "\""

proc dSpan(s: SrcSpan): string =
  "SrcSpan { start: " & $s.start & ", end: " & $s.stop & " }"

proc dEntity(e: Entity): string =
  let layer = ($e.layer)[2 .. ^1]
  "Entity { name: " & dq(e.name) & ", layer: " & layer & " }"

proc dKind(k: EntityKind): string =
  case k.kind
  of ekFunction: "Function"
  of ekConstant: "Constant"
  of ekConstructor: "Constructor"
  of ekType: "Type"
  of ekImportedModule: "ImportedModule { module_name: " & dq(k.moduleName) & " }"
  of ekModuleAlias: "ModuleAlias { module: " & dq(k.module) & " }"
  of ekImportedConstructor: "ImportedConstructor { module: " & dq(k.module) & " }"
  of ekImportedType: "ImportedType { module: " & dq(k.module) & " }"
  of ekImportedValue: "ImportedValue { module: " & dq(k.module) & " }"

proc dReferenceKind(k: ReferenceKind): string =
  case k.kind
  of rkQualified:
    "Qualified { module_alias: " & dq(k.vQualified.moduleAlias) & ", module_location: " &
      dSpan(k.vQualified.moduleLocation) & " }"
  of rkUnqualified: "Unqualified"
  of rkImport: "Import(" & dSpan(k.vImport) & ")"
  of rkDefinition: "Definition"
  of rkAlias: "Alias"

proc dList[T](items: seq[T], f: proc(x: T): string): string =
  result = "["
  for i, x in items:
    if i > 0: result.add ", "
    result.add f(x)
  result.add "]"

proc dReference(r: Reference): string =
  "Reference { location: " & dSpan(r.location) & ", kind: " & dReferenceKind(r.kind) & " }"

proc dModuleReference(r: ModuleNameReference): string =
  case r.kind
  of mnrModuleSelect: "ModuleSelect(" & dSpan(r.vModuleSelect) & ")"
  of mnrAliasedModuleSelect: "AliasedModuleSelect(" & dSpan(r.vAliasedModuleSelect) & ")"
  of mnrImport:
    "Import { module_location: " & dSpan(r.vImport.moduleLocation) & ", import_end: " &
      $r.vImport.importEnd & " }"
  of mnrAliasedImport:
    "AliasedImport { module_location: " & dSpan(r.vAliasedImport.moduleLocation) &
      ", alias_location: " & dSpan(r.vAliasedImport.aliasLocation) & ", alias: " &
      dq(r.vAliasedImport.alias) & " }"

proc dLabelKey(k: LabelKey): string =
  let owner =
    case k.owner.kind
    of loRecord:
      "Record { module: " & dq(k.owner.vRecord.module) & ", name: " & dq(k.owner.vRecord.name) & " }"
    of loFunction:
      "Function { module: " & dq(k.owner.vFunction.module) & ", name: " &
        dq(k.owner.vFunction.name) & " }"
  "LabelKey { owner: " & owner & ", label: " & dq(k.label) & " }"

proc dLabelReference(r: LabelReference): string =
  let syntax = if r.syntax == lsLonghand: "Longhand" else: "Shorthand"
  "LabelReference { location: " & dSpan(r.location) & ", syntax: " & syntax & " }"

proc dLabelDefinition(d: LabelDefinition): string =
  let variant = if d.variant.isSome: "Some(" & dq(d.variant.get) & ")" else: "None"
  "LabelDefinition { location: " & dSpan(d.location) & ", variant: " & variant & " }"

proc span(s, e: string): SrcSpan = SrcSpan(start: parseInt(s), stop: parseInt(e))

proc publicity(p: string): Publicity =
  case p
  of "pub": Publicity(kind: pbPublic)
  of "priv": Publicity(kind: pbPrivate)
  else: Publicity(kind: pbInternal)

proc entityKind(k: string): EntityKind =
  let parts = k.split(':', 1)
  let module = if parts.len > 1: parts[1] else: ""
  case parts[0]
  of "fn": EntityKind(kind: ekFunction)
  of "const": EntityKind(kind: ekConstant)
  of "ctor": EntityKind(kind: ekConstructor)
  of "type": EntityKind(kind: ekType)
  of "imod": EntityKind(kind: ekImportedModule, moduleName: module)
  of "alias": EntityKind(kind: ekModuleAlias, module: module)
  of "ictor": EntityKind(kind: ekImportedConstructor, module: module)
  of "itype": EntityKind(kind: ekImportedType, module: module)
  of "ivalue": EntityKind(kind: ekImportedValue, module: module)
  else: raiseAssert "kind " & k

proc referenceKind(k: string): ReferenceKind =
  let p = k.split(':')
  case p[0]
  of "q":
    ReferenceKind(kind: rkQualified, vQualified: ReferenceKindQualified(
      moduleAlias: p[1], moduleLocation: span(p[2], p[3])))
  of "u": ReferenceKind(kind: rkUnqualified)
  of "imp": ReferenceKind(kind: rkImport, vImport: span(p[1], p[2]))
  of "def": ReferenceKind(kind: rkDefinition)
  of "alias": ReferenceKind(kind: rkAlias)
  else: raiseAssert "reference kind " & k

proc owner(o: string): LabelOwner =
  let p = o.split(':')
  if p[0] == "r":
    LabelOwner(kind: loRecord, vRecord: LabelOwnerRecord(module: p[1], name: p[2]))
  else:
    LabelOwner(kind: loFunction, vFunction: LabelOwnerFunction(module: p[1], name: p[2]))

proc run(script: seq[string]): seq[string] =
  var t = newReferenceTracker()
  for line in script:
    let w = line.split(' ')
    case w[0]
    of "begin": t.beginConstant()
    of "constant": t.registerConstant(w[1], span(w[3], w[4]), publicity(w[2]))
    of "value": t.registerValue(w[1], entityKind(w[2]), span(w[4], w[5]), publicity(w[3]))
    of "type": t.registerType(w[1], entityKind(w[2]), span(w[4], w[5]), publicity(w[3]))
    of "current": t.setCurrentNode(w[1])
    of "module":
      t.registerModule(w[1], w[2], span(w[3], w[4]), span(w[5], w[6]),
        if w.len > 7: some(span(w[7], w[8])) else: none(SrcSpan))
    of "aliased":
      t.registerAliasedModule(w[1], w[2], span(w[3], w[4]), span(w[5], w[6]), span(w[7], w[8]))
    of "vref": t.registerValueReference(w[1], w[2], w[3], span(w[4], w[5]), referenceKind(w[6]))
    of "tref": t.registerTypeReference(w[1], w[2], w[3], span(w[4], w[5]), referenceKind(w[6]))
    of "typecg": t.registerTypeReferenceInCallGraph(w[1])
    of "modalias": t.registerModuleReferenceByAlias(w[1])
    of "label":
      t.registerLabelReference(owner(w[1]), w[2], span(w[3], w[4]),
        if w[5] == "l": lsLonghand else: lsShorthand)
    of "labeldef":
      t.registerLabelDefinition(owner(w[1]), w[2], span(w[3], w[4]),
        if w[5] == "-": none(string) else: some(w[5]))
    else: raiseAssert "call " & w[0]
  var unused: seq[string]
  for e, i in t.unused:
    unused.add "unused " & dEntity(e) & " EntityInformation { origin: " & dSpan(i.origin) &
      ", kind: " & dKind(i.kind) & " }"
  unused.sort(system.cmp)
  result.add unused
  var refs: seq[string]
  for k, v in t.valueReferences:
    refs.add "value (" & dq(k[0]) & ", " & dq(k[1]) & ") " & dList(v, dReference)
  for k, v in t.typeReferences:
    refs.add "type (" & dq(k[0]) & ", " & dq(k[1]) & ") " & dList(v, dReference)
  for k, v in t.moduleReferences:
    refs.add "module " & dq(k) & " " & dList(v, dModuleReference)
  for k, v in t.labelReferences:
    refs.add "label " & dLabelKey(k) & " " & dList(v, dLabelReference)
  for k, v in t.labelDefinitions:
    refs.add "labeldef " & dLabelKey(k) & " " & dList(v, dLabelDefinition)
  refs.sort(system.cmp)
  result.add refs

proc answer*(scripts: seq[seq[string]]): string =
  for script in scripts:
    result.add "== " & $script.len & "\n"
    try:
      for line in run(script):
        result.add line & "\n"
    except AssertionDefect:
      result.add "panic\n"

proc readScripts*(text: string): seq[seq[string]] =
  var script: seq[string]
  for line in text.splitLines:
    if line == "==":
      result.add script
      script = @[]
    elif line.len > 0:
      script.add line
  if script.len > 0:
    result.add script

# ---------------------------------------------------------------------------
# Random scripts: few names, so that they collide, shadow and reference each
# other.

var rng: Rand
proc pick[T](items: openArray[T]): T = items[rng.rand(items.high)]

proc s(): string =
  let a = rng.rand(40)
  $a & " " & $(a + rng.rand(9))

proc genScript(): seq[string] =
  let names = ["a", "b", "c", "wibble", "option"]
  let modules = ["gleam/option", "option", "wobble", "a"]
  let publicities = ["pub", "priv", "int"]
  proc ekind(): string =
    pick(["fn", "const", "ctor", "type", "imod:" & pick(modules), "alias:" & pick(modules),
      "ictor:" & pick(modules), "itype:" & pick(modules), "ivalue:" & pick(modules)])
  proc rkind(): string =
    let roll = rng.rand(4)
    case roll
    of 0: "q:" & pick(["option", "maybe", "wobble", "a"]) & ":" & s().replace(' ', ':')
    of 1: "u"
    of 2: "imp:" & s().replace(' ', ':')
    of 3: "def"
    else: "alias"
  proc ownerText(): string = pick(["r", "f"]) & ":" & pick(modules) & ":" & pick(names)
  # Upstream starts at node 0: most scripts register something first.
  if rng.rand(9) > 0:
    result.add "value " & pick(names) & " " & ekind() & " " & pick(publicities) & " " & s()
  for _ in 0 .. rng.rand(14):
    let roll = rng.rand(13)
    result.add(
      case roll
      of 0: "begin"
      of 1: "constant " & pick(names) & " " & pick(publicities) & " " & s()
      of 2: "value " & pick(names) & " " & ekind() & " " & pick(publicities) & " " & s()
      of 3: "type " & pick(names) & " " & ekind() & " " & pick(publicities) & " " & s()
      of 4: "current " & pick(names)
      of 5:
        "module " & pick(names) & " " & pick(modules) & " " & s() & " " & s() &
          (if rng.rand(1) == 0: " " & s() else: "")
      of 6: "aliased " & pick(names) & " " & pick(modules) & " " & s() & " " & s() & " " & s()
      of 7, 8: "vref " & pick(modules) & " " & pick(names) & " " & pick(names) & " " & s() & " " & rkind()
      of 9: "tref " & pick(modules) & " " & pick(names) & " " & pick(names) & " " & s() & " " & rkind()
      of 10: "typecg " & pick(names)
      of 11: "modalias " & pick(names)
      of 12: "label " & ownerText() & " " & pick(names) & " " & s() & " " & pick(["l", "s"])
      else: "labeldef " & ownerText() & " " & pick(names) & " " & s() & " " & pick(["-", "V"])
    )

when isMainModule:
  let args = commandLineParams()
  if args.len == 3 and args[0] == "gen":
    rng = initRand(parseInt(args[2]))
    var lines: seq[string]
    for i in 1 .. parseInt(args[1]):
      if i > 1: lines.add "=="
      lines.add genScript()
    echo lines.join("\n")
  elif args.len == 3 and args[0] == "answer":
    writeFile(args[2], answer(readScripts(readFile(args[1]))))
  else:
    quit "usage: refdump gen COUNT SEED | refdump answer FILE OUT", 1
