## port-part-of: compiler-core/src/reference.rs
## (`ReferenceTracker`; the data types it records are in `reference.nim`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/reference.rs.

## Tracks the references between the names of a module while it is analysed:
## a call graph of which value or type uses which, for the warnings about
## unused names, and the locations of every reference, for renaming and
## "find references".
##
## How this differs from the Rust:
##
## - Upstream's graph is a `petgraph::StableGraph` with no data on its nodes
##   or edges, from which nothing is ever removed. Here a node is its index,
##   and the graph is the list of each node's outgoing edges. Upstream walks
##   the neighbours in its own order; the walk only collects the set of what
##   is reachable, so the order does not matter.
## - `entities` is a `BiMap` upstream (an entity has one node, a node one
##   entity). `EntityNodes` below has the two tables and the one `insert` that
##   is used, with what `bimap` reports it overwrote: the shadowing of an
##   entity depends on it.
## - `current_node` starts at node 0, as upstream's default `NodeIndex`. An
##   edge from a node that does not exist is a panic upstream, an assertion
##   here.

import std/[options, sets, strutils, tables]
import ./[ast, reference, src_span]

type
  EntityNodes = object
    ## Upstream `BiMap<Entity, NodeIndex>`.
    byEntity: Table[Entity, int]
    byNode: Table[int, Entity]

  Overwritten = object
    ## What `BiMap::insert` reports, reduced to what the tracker reads: the
    ## pair it removed that shares the entity, else the one that shares the
    ## node (`Left`, `Pair` and `Both` give the first, `Right` the second).
    removed: Option[(Entity, int)]

  ReferenceTracker* = object
    graph: seq[seq[int]]
      ## A call-graph which tracks which values are referenced by which other
      ## value, used for dead code detection.
    entities: EntityNodes
    currentNode: int
    publicEntities: HashSet[Entity]
    entityInformation: Table[Entity, EntityInformation]

    valueReferences*: ReferenceMap
      ## The locations of the references to each value in this module, used
      ## for renaming and go-to reference.
    typeReferences*: ReferenceMap
      ## The locations of the references to each type in this module, used
      ## for renaming and go-to reference.
    moduleReferences*: Table[string, seq[ModuleNameReference]]
      ## The locations of every reference to a module name.
    labelReferences*: Table[LabelKey, seq[LabelReference]]
    labelDefinitions*: Table[LabelKey, seq[LabelDefinition]]

    moduleNameToNode: Table[string, int]
      ## This map is used to access the nodes of modules that were not
      ## aliased, given their name. We need this to add references to them.

proc insert(self: var EntityNodes, entity: Entity, index: int): Overwritten =
  ## `BiMap::insert`: removes the pair of `entity` and the pair of `index`,
  ## if any, then adds the new pair.
  var left, right: Option[(Entity, int)]
  if entity in self.byEntity:
    let old = self.byEntity[entity]
    left = some((entity, old))
    self.byEntity.del entity
    self.byNode.del old
  if index in self.byNode:
    let old = self.byNode[index]
    right = some((old, index))
    self.byNode.del index
    self.byEntity.del old
  self.byEntity[entity] = index
  self.byNode[index] = entity
  Overwritten(removed: if left.isSome: left else: right)

func getByLeft(self: EntityNodes, entity: Entity): Option[int] =
  if entity in self.byEntity: some(self.byEntity[entity]) else: none(int)

func getByRight(self: EntityNodes, index: int): Option[Entity] =
  if index in self.byNode: some(self.byNode[index]) else: none(Entity)

func newReferenceTracker*(): ReferenceTracker =
  ## Upstream `ReferenceTracker::new`.
  ReferenceTracker()

proc addNode(self: var ReferenceTracker): int =
  self.graph.add @[]
  self.graph.high

iterator neighbours(self: ReferenceTracker, index: int): int =
  ## petgraph's `neighbors_directed(index, Outgoing)`: none for a node that
  ## does not exist (a constant registered before any node, on node 0).
  if index < self.graph.len:
    for target in self.graph[index]:
      yield target

proc addEdge(self: var ReferenceTracker, source, target: int) =
  doAssert source < self.graph.len and target < self.graph.len,
    "the graph has no node " & $max(source, target)
  self.graph[source].add target

proc getOrCreateNode(self: var ReferenceTracker, name: string, layer: EntityLayer): int =
  let entity = Entity(name: name, layer: layer)
  let found = self.entities.getByLeft(entity)
  if found.isSome:
    found.get
  else:
    let index = self.addNode()
    discard self.entities.insert(entity, index)
    index

proc createNodeAndMaybeShadow(self: var ReferenceTracker, entity: Entity, index: int) =
  let overwritten = self.entities.insert(entity, index)
  if overwritten.removed.isSome:
    var (entity, index) = overwritten.removed.get
    # If an entity with the same name as this already exists,
    # we still need to keep track of its usage! Thought it cannot
    # be referenced anymore, it still might have been used before this
    # point, or need to be marked as unused.
    # To do this, we keep track of a "Shadowed" entity in `entity_information`.
    if entity in self.entityInformation:
      let information = self.entityInformation[entity]
      entity.layer = elShadowed
      self.entityInformation[entity] = information
      discard self.entities.insert(entity, index)

proc createNode(self: var ReferenceTracker, name: string, layer: EntityLayer): int =
  let entity = Entity(name: name, layer: layer)
  let index = self.addNode()
  self.createNodeAndMaybeShadow(entity, index)
  index

proc addReferenceEdge(self: var ReferenceTracker, name: string, layer: EntityLayer) =
  let target = self.getOrCreateNode(name, layer)
  self.addEdge(self.currentNode, target)

proc beginConstant*(self: var ReferenceTracker) =
  self.currentNode = self.addNode()

proc registerPublicity(self: var ReferenceTracker, entity: Entity, publicity: Publicity) =
  ## Not upstream: the `match publicity` its four registers repeat.
  case publicity.kind
  of pbPublic, pbInternal: self.publicEntities.incl entity
  of pbPrivate: discard

proc registerConstant*(
    self: var ReferenceTracker, name: string, location: SrcSpan, publicity: Publicity
) =
  let entity = Entity(name: name, layer: elValue)
  self.createNodeAndMaybeShadow(entity, self.currentNode)
  self.registerPublicity(entity, publicity)
  self.entityInformation[entity] =
    EntityInformation(kind: EntityKind(kind: ekConstant), origin: location)

proc registerModuleReferenceByModuleName(self: var ReferenceTracker, name: string) =
  # If the module has no node then it was imported with a discarded
  # alias, meaning there's no import for the reference to point at.
  if name notin self.moduleNameToNode:
    return
  self.addEdge(self.currentNode, self.moduleNameToNode[name])

proc registerModuleReferenceFromImportedEntity(
    self: var ReferenceTracker, entityKind: EntityKind
) =
  case entityKind.kind
  of ekFunction, ekConstant, ekConstructor, ekType, ekImportedModule, ekModuleAlias:
    discard
  of ekImportedConstructor, ekImportedType, ekImportedValue:
    self.registerModuleReferenceByModuleName(entityKind.module)

proc registerValue*(
    self: var ReferenceTracker,
    name: string,
    kind: EntityKind,
    location: SrcSpan,
    publicity: Publicity,
) =
  self.currentNode = self.createNode(name, elValue)
  self.registerModuleReferenceFromImportedEntity(kind)
  let entity = Entity(name: name, layer: elValue)
  self.registerPublicity(entity, publicity)
  self.entityInformation[entity] = EntityInformation(kind: kind, origin: location)

proc setCurrentNode*(self: var ReferenceTracker, name: string) =
  self.currentNode = self.getOrCreateNode(name, elValue)

proc registerType*(
    self: var ReferenceTracker,
    name: string,
    kind: EntityKind,
    location: SrcSpan,
    publicity: Publicity,
) =
  self.currentNode = self.createNode(name, elType)
  self.registerModuleReferenceFromImportedEntity(kind)
  let entity = Entity(name: name, layer: elType)
  self.registerPublicity(entity, publicity)
  self.entityInformation[entity] = EntityInformation(kind: kind, origin: location)

proc registerModuleNameReference*(
    self: var ReferenceTracker, module: string, reference: ModuleNameReference
) =
  self.moduleReferences.mgetOrPut(module, @[]).add reference

proc registerModule*(
    self: var ReferenceTracker,
    usedName: string,
    moduleName: string,
    location: SrcSpan,
    moduleLocation: SrcSpan,
    aliasLocation: Option[SrcSpan],
) =
  self.currentNode = self.createNode(usedName, elModule)
  self.moduleNameToNode[moduleName] = self.currentNode

  let reference =
    if aliasLocation.isSome:
      ModuleNameReference(
        kind: mnrAliasedImport,
        vAliasedImport: ModuleNameReferenceAliasedImport(
          moduleLocation: moduleLocation, aliasLocation: aliasLocation.get, alias: usedName
        ),
      )
    else:
      ModuleNameReference(
        kind: mnrImport,
        vImport:
          ModuleNameReferenceImport(moduleLocation: moduleLocation, importEnd: location.stop),
      )
  self.registerModuleNameReference(moduleName, reference)

  let entity = Entity(name: usedName, layer: elModule)
  self.entityInformation[entity] = EntityInformation(
    kind: EntityKind(kind: ekImportedModule, moduleName: moduleName), origin: location
  )

proc registerAliasedModule*(
    self: var ReferenceTracker,
    usedName: string,
    moduleName: string,
    aliasLocation: SrcSpan,
    importLocation: SrcSpan,
    moduleLocation: SrcSpan,
) =
  # We first record a node for the module being aliased.
  self.registerModule(usedName, moduleName, importLocation, moduleLocation, some(aliasLocation))

  # Then we create a node for the alias, as the alias itself might be
  # unused!
  self.currentNode = self.createNode(usedName, elModule)
  # Also we want to register the fact that if this alias is used then the
  # import is used: so we add a reference from the alias to the import
  # we've just added.
  self.registerModuleReferenceByModuleName(moduleName)

  # Finally we can add information for this alias:
  let entity = Entity(name: usedName, layer: elModule)
  self.entityInformation[entity] = EntityInformation(
    kind: EntityKind(kind: ekModuleAlias, module: moduleName), origin: aliasLocation
  )

func lastModuleSegment(module: string): string =
  ## `module.split('/').next_back().unwrap_or(&module)`
  let slash = module.rfind('/')
  if slash < 0: module else: module[slash + 1 .. ^1]

proc registerTypeReferenceInCallGraph*(self: var ReferenceTracker, name: string) =
  ## The call graph knows which values use which types: a type referenced in
  ## a value's annotations or body is an edge from that value.
  self.addReferenceEdge(name, elType)

proc registerQualifiedModuleName(
    self: var ReferenceTracker, module: string, kind: ReferenceKindQualified
) =
  ## Not upstream: the `Qualified` branch that its two registers repeat.
  let reference =
    if lastModuleSegment(module) == kind.moduleAlias:
      ModuleNameReference(kind: mnrModuleSelect, vModuleSelect: kind.moduleLocation)
    else:
      ModuleNameReference(kind: mnrAliasedModuleSelect, vAliasedModuleSelect: kind.moduleLocation)
  self.registerModuleNameReference(module, reference)

proc registerValueReference*(
    self: var ReferenceTracker,
    module: string,
    name: string,
    referencedName: string,
    location: SrcSpan,
    kind: ReferenceKind,
) =
  case kind.kind
  of rkQualified: self.registerQualifiedModuleName(module, kind.vQualified)
  of rkImport, rkDefinition: discard
  of rkAlias, rkUnqualified: self.addReferenceEdge(referencedName, elValue)
  self.valueReferences.mgetOrPut((module, name), @[]).add Reference(location: location, kind: kind)

proc registerTypeReference*(
    self: var ReferenceTracker,
    module: string,
    name: string,
    referencedName: string,
    location: SrcSpan,
    kind: ReferenceKind,
) =
  case kind.kind
  of rkQualified: self.registerQualifiedModuleName(module, kind.vQualified)
  of rkImport, rkDefinition: discard
  of rkAlias, rkUnqualified: self.registerTypeReferenceInCallGraph(referencedName)
  self.typeReferences.mgetOrPut((module, name), @[]).add Reference(location: location, kind: kind)

proc registerLabelReference*(
    self: var ReferenceTracker,
    owner: LabelOwner,
    label: string,
    location: SrcSpan,
    syntax: LabelSyntax,
) =
  self.labelReferences.mgetOrPut(LabelKey(owner: owner, label: label), @[]).add LabelReference(
    location: location, syntax: syntax
  )

proc registerLabelDefinition*(
    self: var ReferenceTracker,
    owner: LabelOwner,
    label: string,
    location: SrcSpan,
    variant: Option[string],
) =
  self.labelDefinitions.mgetOrPut(LabelKey(owner: owner, label: label), @[]).add LabelDefinition(
    location: location, variant: variant
  )

proc registerModuleReferenceByAlias*(self: var ReferenceTracker, name: string) =
  self.addReferenceEdge(name, elModule)

proc markEntityAsUsed(
    self: ReferenceTracker,
    unused: var Table[Entity, EntityInformation],
    entity: Entity,
    index: int,
) =
  if entity in unused:
    unused.del entity
    for node in self.neighbours(index):
      let entity = self.entities.getByRight(node)
      if entity.isSome:
        self.markEntityAsUsed(unused, entity.get, node)

proc markReferencedImportsAsUsed(
    self: ReferenceTracker,
    unused: var Table[Entity, EntityInformation],
    entity: Entity,
    index: int,
) =
  # If the entity is a module there's no way it can reference other
  # modules so we just ignore it.
  # This also means that module aliases do not count as using a module!
  if entity.layer == elModule:
    return
  for node in self.neighbours(index):
    # We only want to mark referenced modules as used, so if the node
    # is not a module we just skip it.
    let module = self.entities.getByRight(node)
    if module.isNone or module.get.layer != elModule:
      continue
    # If the value appears in the module import list, it doesn't count
    # as using it!
    let key = (module.get.name, entity.name)
    let appearsInModuleImportList = key in self.typeReferences or key in self.valueReferences
    if not appearsInModuleImportList:
      self.markEntityAsUsed(unused, module.get, node)

proc unused*(self: ReferenceTracker): Table[Entity, EntityInformation] =
  ## The entities nothing public reaches. Upstream returns a `HashMap`, in
  ## no order: who reads it sorts.
  for entity, information in self.entityInformation:
    result[entity] = information
  for entity in self.publicEntities:
    let index = self.entities.getByLeft(entity)
    if index.isSome:
      self.markEntityAsUsed(result, entity, index.get)
  for entity, index in self.entities.byEntity:
    if entity in self.publicEntities:
      self.markEntityAsUsed(result, entity, index)
    else:
      # If the entity is not public, we still want to mark referenced
      # imports as used.
      self.markReferencedImportsAsUsed(result, entity, index)
