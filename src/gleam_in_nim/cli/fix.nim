## port-of: compiler-cli/src/fix.rs
## port-status: verified
##
## `gleam fix`: build the project, keep its warnings, and raise the `gleam`
## version requirement of `gleam.toml` to what the code needs. `run` is the
## entry point, taking the project's paths as upstream's `fix::run` does.
## Errors are raised as `CompileFailure`.

import std/[options, strutils]
import ../[build, paths, toml_parser, warning]
import ../error as crateerror
import ../error/file_io
import ../hexpm/version
import ../io except write
import ../build/project_compiler
import ../analyse/inferred
from ../typ/error import WarningKind
import ./[build as clibuild, cli, fs]

func rendered(toml: string): string =
  ## toml_edit writes the document back with `\n` at the end of every line,
  ## the last one included, whatever the file had.
  result = toml.replace("\r\n", "\n")
  if result.len > 0 and not result.endsWith('\n'): result.add '\n'

proc setGleamRequirement*(toml, requirement: string): string =
  ## What upstream does with toml_edit, `toml["gleam"] = value(requirement)`:
  ## the value of the top-level `gleam` key is replaced, keeping its key as
  ## written and dropping the value's own spacing and trailing comment (a new
  ## value has toml_edit's default decor, one space before it). When there is
  ## no such key, one is added after the last key of the top-level table.
  let tokens = newSource(toml).tokens
  let events = newEventList()
  parseDocument(tokens, events, proc (e: ParseError) = discard)
  let value = " \"" & requirement.multiReplace(("\\", "\\\\"), ("\"", "\\\"")) & "\""
  var depth = 0
  var keys: seq[string]
  var lastRootLineEnd = 0
  var lineHasValue = false
  var i = 0
  let list = events.events
  while i < list.len:
    let e = list[i]
    case e.kind
    of ekStdTableOpen, ekArrayTableOpen: break # The top-level table ends.
    of ekInlineTableOpen, ekArrayOpen: inc depth
    of ekInlineTableClose, ekArrayClose: dec depth
    of ekSimpleKey:
      if depth == 0: keys.add toml[e.span.start ..< e.span.`end`].strip(chars = {'"', '\''})
    of ekKeyValSep:
      if depth == 0:
        if keys == @["gleam"]:
          # The value runs to the end of the line, comment included.
          var stop = e.span.`end`
          var j = i + 1
          var inner = 0
          while j < list.len:
            let v = list[j]
            case v.kind
            of ekInlineTableOpen, ekArrayOpen: inc inner
            of ekInlineTableClose, ekArrayClose: dec inner
            else: discard
            if v.kind == ekNewline and inner == 0: break
            stop = v.span.`end`
            inc j
          return rendered(toml[0 ..< e.span.`end`] & value & toml[stop .. ^1])
        keys.setLen 0
        lineHasValue = true
    of ekNewline:
      if depth == 0 and lineHasValue: lastRootLineEnd = e.span.`end`
      lineHasValue = false
    else: discard
    inc i
  # No `gleam` key at the top: toml_edit puts the new one after the others.
  # (Not reached by `gleam fix`: without a requirement there is no warning.)
  rendered(toml[0 ..< lastRootLineEnd] & "gleam =" & value & "\n" & toml[lastRootLineEnd .. ^1])

proc minimumRequiredVersionFromWarnings(warnings: seq[warning.Warning]): Option[Version] =
  ## The highest minimum required version among the warnings that ask for a
  ## Gleam version the `gleam` requirement of `gleam.toml` does not allow.
  for w in warnings:
    if w.kind != wkType: continue
    let inner = w.vType.warning
    if inner.kind != waFeatureRequiresHigherGleamVersion: continue
    let version = inner.vFeatureRequiresHigherGleamVersion.minimumRequiredVersion
    if result.isNone or result.get <= version: result = some(version)

proc fixMinimumRequiredVersion(paths: ProjectPaths, warnings: seq[Warning]) =
  let minimum = minimumRequiredVersionFromWarnings(warnings)
  if minimum.isNone: return
  let requirement = ">= " & $minimum.get
  # Set the version requirement in gleam.toml
  let rootConfig = paths.rootConfig
  let toml = fs.read(rootConfig)
  fs.write(rootConfig, setGleamRequirement(toml, requirement))
  echo "- Set required Gleam version to \"" & requirement & "\""

proc run*(paths: ProjectPaths) =
  ## `gleam fix`. Raises `CompileFailure`.
  # When running gleam fix we want all the compilation warnings to be hidden,
  # at the same time we need to access those to apply the fixes: so we
  # accumulate those into a vector.
  let warnings = newVectorWarningEmitterIO()
  try:
    discard clibuild.mainWithWarnings(paths, Options(
      rootTargetSupport: tsEnforced,
      warningsAsErrors: false,
      codegen: cgDepsOnly,
      compile: cpAll,
      mode: mdDev,
      target: none(Target),
      noPrintProgress: false,
      erlangOutput: eoBinary), clibuild.downloadDependencies(paths, newReporter()), warnings)
    fixMinimumRequiredVersion(paths, warnings.take())
  except FileIoFailure as e:
    raise compileFailure(crateerror.Error(kind: ekFileIo, vFileIo: e.error))
  echo "Done!"
