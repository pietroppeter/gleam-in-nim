## port-of: compiler-core/src/docs/source_links.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/docs/source_links.rs.

## The "View Source" links of the documentation: for a definition of a
## module, the address of its lines in the package's repository, at the tag
## of the version being documented.

import std/[options, os, strutils]
import ../[config, http_uri, paths, src_span]
import ../build/module

type
  SourceLinker* = object
    lineNumbers: LineNumbers
    urlPattern: Option[(string, string)]
      ## The address up to the first line number, and what goes between the
      ## first and the last line of a span longer than a line.

func toUrlPath(path: string): string =
  ## Joins the normal components of a path with `/`: no root, no `.`.
  var parts: seq[string]
  for part in path.split({'/', '\\'}):
    if part.len == 0 or part == ".": continue
    parts.add part
  parts.join("/")

func components(path: string): seq[string] =
  ## A path's components as Rust sees them: the root `/`, then the names
  ## (empty names and `.` dropped).
  if path.startsWith('/'): result.add "/"
  for part in path.split('/'):
    if part.len > 0 and part != ".": result.add part

func stripPrefix(path, prefix: string): string =
  ## `Utf8Path::strip_prefix`, by components.
  let pathParts = components(path)
  let prefixParts = components(prefix)
  if pathParts.len < prefixParts.len or pathParts[0 ..< prefixParts.len] != prefixParts:
    raise newException(ValueError, "path is not in root")
  pathParts[prefixParts.len .. ^1].join("/")

proc newSourceLinker*(paths: ProjectPaths, projectConfig: PackageConfig,
                      module: BuildModule): SourceLinker =
  let path = paths.srcDirectory.joinPath(module.name).stripPrefix(paths.root) & ".gleam"

  let repoPath =
    if projectConfig.repository.isSome: projectConfig.repository.get.path
    else: none(string)
  let pathInRepo =
    if repoPath.isSome: toUrlPath(repoPath.get.joinPath(path))
    else: toUrlPath(path)

  let tag = projectConfig.tagForVersion(projectConfig.version)

  var urlPattern = none((string, string))
  if projectConfig.repository.isSome:
    let r = projectConfig.repository.get
    case r.kind
    of rpGitHub:
      urlPattern = some(("https://github.com/" & r.vHosted.user & "/" & r.vHosted.repo &
        "/blob/" & tag & "/" & pathInRepo & "#L", "-L"))
    of rpGitLab:
      urlPattern = some(("https://gitlab.com/" & r.vHosted.user & "/" & r.vHosted.repo &
        "/-/blob/" & tag & "/" & pathInRepo & "#L", "-"))
    of rpBitBucket:
      urlPattern = some(("https://bitbucket.com/" & r.vHosted.user & "/" & r.vHosted.repo &
        "/src/" & tag & "/" & pathInRepo & "#lines-", ":"))
    of rpCodeberg:
      urlPattern = some(("https://codeberg.org/" & r.vHosted.user & "/" & r.vHosted.repo &
        "/src/tag/" & tag & "/" & pathInRepo & "#L", "-"))
    of rpSourceHut:
      urlPattern = some(("https://git.sr.ht/~" & r.vHosted.user & "/" & r.vHosted.repo &
        "/tree/" & tag & "/item/" & pathInRepo & "#L", "-"))
    of rpTangled:
      urlPattern = some(("https://tangled.org/" & r.vHosted.user & "/" & r.vHosted.repo &
        "/blob/" & tag & "/" & pathInRepo & "#L", "-"))
    of rpGitea, rpForgejo:
      let cleanedHost = ($r.vHosted.host).strip(leading = false, chars = {'/'})
      urlPattern = some((cleanedHost & "/" & r.vHosted.user & "/" & r.vHosted.repo &
        "/src/tag/" & tag & "/" & pathInRepo & "#L", "-L"))
    of rpCustom: discard

  SourceLinker(lineNumbers: initLineNumbers(module.code), urlPattern: urlPattern)

func url*(self: SourceLinker, span: SrcSpan): string =
  if self.urlPattern.isNone: return ""
  let (base, lineSep) = self.urlPattern.get
  let startLine = self.lineNumbers.lineNumber(span.start)
  let endLine = self.lineNumbers.lineNumber(span.stop)
  if startLine == endLine: base & $startLine
  else: base & $startLine & lineSep & $endLine
