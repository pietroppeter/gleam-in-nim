---
title: The interfaces of importable modules are shared by reference
status: accepted
date: 2026-12-08
---

## Context

Each module is typed with the interfaces of every module it may import. Upstream keeps them in
an `imbl::HashMap`, a persistent map: the package compiler clones it into each analysis, and
the analysis clones it again into its environment, at the cost of a pointer each time. The
port first used a Nim `Table[string, ModuleInterface]`, a table of values, so each of those
clones copied every interface typed so far. On a project, where the table holds the
interfaces of all the dependencies, that copy was most of the work: the port took about six
times the reference's time on the projects of the corpus (post *gleam build, by the port*), and
the side quest *Where the time goes* measured it as the largest cost left in `compile-package`.

## Decision

The analyser (`ModuleAnalyzerConstructor`, `ModuleAnalyzer`) and the type checker's
`Environment` hold an `ImportableModules`, a `TableRef[string, ModuleInterface]`
(`typ/module_interface.nim`). The package compiler passes its own table: one table, shared,
for the whole build. A converter turns a `Table` into an `ImportableModules` (one copy), so
the tests and tools that build a table of values still work unchanged.

## Consequences

- Upstream's clone is a snapshot; the port's is the same table. That is safe because nothing
  in the analysis writes to it: only the package compiler adds a module's interface, once
  that module is typed, between two analyses. A later change that writes to the table during
  an analysis must copy first.
- An environment kept after its analysis would see the
  modules typed after it.
- The language server's own tables are unchanged.
