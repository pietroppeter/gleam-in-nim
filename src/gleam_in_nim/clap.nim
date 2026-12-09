# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream's command line is declared with the
# Rust crate clap 4.6 (`#[derive(Parser)]` in compiler-cli/src/lib.rs); this is
# the part of clap that declaration uses, written from clap's documented
# behaviour and its source (clap_builder 4.6, clap_derive 4.6, both MIT or
# Apache-2.0): commands with arguments and subcommands, the help it prints
# (`-h` and `--help`), the doc comment rules of the derive macro, the parser
# and its error messages with their suggestions.

## The command line, declared as data. A `Cmd` has arguments (flags, options
## that take a value, positionals) and subcommands. `parse` reads `argv`
## against it and gives the `Matches`, or a `ClapError`, which also carries
## `--help` and `--version`, as clap does: printing them is an error that
## exits 0.
##
## Not here: what Gleam does not use (environment variables, groups,
## conflicts other than the two of `deps tree`, colours: clap colours only a
## terminal, and the port prints as it does for a pipe).

import std/[algorithm, options, sequtils, sets, strutils, tables, unicode]

const
  Tab = "  "
  NextLineIndent = "        "
  TermWidth = 100 ## clap's width when it cannot ask the terminal (no `wrap_help`).

type
  ArgKind* = enum
    akFlag        ## `--stdin`: present or not
    akOption      ## `--target <TARGET>`: takes a value
    akPositional  ## `<PROJECT_ROOT>`, `[FILES]...`

  PossibleValue* = object
    name*: string
    aliases*: seq[string]  ## hidden: `erl` for `erlang`
    help*: string          ## a doc comment on the variant: listed in long help

  Arg* = object
    id*: string           ## the Rust field name, `warnings_as_errors`
    kind*: ArgKind
    short*: char          ## '\0' when none
    long*: string         ## "" when none
    valueName*: string    ## `TARGET`: the field name in capitals unless given
    help*: string         ## the short help
    longHelp*: string     ## "" when the long help is the short one
    possibleValues*: seq[PossibleValue]
    ignoreCase*: bool
    defaultValue*: Option[string]
    required*: bool
    multiple*: bool       ## a `Vec<String>` positional
    trailingVarArg*: bool ## `trailing_var_arg`: after it, everything is a value
    conflictsWith*: string ## an id
    hidden*: bool

  Cmd* = ref object
    name*: string
    about*: string
    longAbout*: string    ## "" when none
    args*: seq[Arg]
    subcommands*: seq[Cmd]
    subcommandRequired*: bool
    hidden*: bool
    version*: string      ## only the root has one
    sortSubcommands*: bool ## `next_display_order = None`: list them by name
    helpTemplate*: string
    isHelpSubcommand: bool

  Matches* = object
    ## What the command line said: the path of subcommands and, for the
    ## innermost one, its arguments by id.
    path*: seq[string]
    values*: Table[string, seq[string]]
    flags*: HashSet[string]

  ClapErrorKind* = enum
    ceDisplayHelp
    ceDisplayVersion
    ceDisplayHelpOnMissing
    ceUnknownArgument
    ceInvalidSubcommand
    ceInvalidValue
    ceMissingRequiredArgument
    ceArgumentConflict
    ceTooManyValues
    ceValueValidation

  ClapError* = object of CatchableError
    kind*: ClapErrorKind
    output*: string  ## what to print: the message, or the help
    exitCode*: int   ## 0 for help and version, 2 otherwise
    toStdout*: bool

# -- The derive macro's doc comments ----------------------------------------------

proc isBlank(s: string): bool = s.strip.len == 0

proc mergeLines(lines: openArray[string]): string =
  lines.mapIt(it.strip).join(" ")

proc removePeriod(s: string): string =
  if s.endsWith('.') and not s.endsWith(".."): s[0 ..< ^1] else: s

proc splitParagraphs(lines: seq[string]): seq[string] =
  var i = 0
  while i < lines.len:
    while i < lines.len and lines[i].isBlank: inc i
    var j = i
    while j < lines.len and not lines[j].isBlank: inc j
    if j > i: result.add mergeLines(lines[i ..< j])
    i = j

proc docComment*(text: string, verbatim = false, forceLong = false): (string, string) =
  ## clap_derive's `extract_doc_comment` and `format_doc_comment`: the help
  ## (or about) and the long help (or long about) of a doc comment. `text` is
  ## the comment with the `/// ` of each line taken off. Without
  ## `verbatim_doc_comment`, paragraphs are joined into one line each, and the
  ## short version loses a final period. The long one is "" when there is
  ## none.
  var lines = text.split('\n')
  while lines.len > 0 and lines[0].isBlank: lines.delete(0)
  while lines.len > 0 and lines[^1].isBlank: discard lines.pop
  if not verbatim:
    var short, long: string
    if lines.anyIt(it.isBlank):
      let paragraphs = splitParagraphs(lines)
      short = paragraphs[0]
      long = paragraphs.join("\n\n")
    else:
      short = mergeLines(lines)
      if forceLong: long = short
    (removePeriod(short), long)
  else:
    let firstBlank = lines.find("")
    var blank = -1
    for i, line in lines:
      if line.isBlank:
        blank = i
        break
    discard firstBlank
    if blank >= 0:
      (lines[0 ..< blank].join("\n"), lines.join("\n"))
    else:
      (lines.join("\n"), (if forceLong: lines.join("\n") else: ""))

# -- Building ---------------------------------------------------------------------

proc flag*(id, help: string, long = "", short = '\0', longHelp = ""): Arg =
  Arg(id: id, kind: akFlag, long: (if long.len > 0: long else: id.replace('_', '-')),
      short: short, help: help, longHelp: longHelp)

proc option*(id, help: string, long = "", short = '\0', longHelp = "", valueName = "",
             possibleValues: seq[PossibleValue] = @[], ignoreCase = false,
             defaultValue = none(string), required = false): Arg =
  Arg(id: id, kind: akOption, long: (if long.len > 0: long else: id.replace('_', '-')),
      short: short, help: help, longHelp: longHelp,
      valueName: (if valueName.len > 0: valueName else: id.toUpperAscii),
      possibleValues: possibleValues, ignoreCase: ignoreCase, defaultValue: defaultValue,
      required: required)

proc positional*(id, help: string, longHelp = "", required = false, multiple = false,
                 defaultValue = none(string), trailingVarArg = false): Arg =
  Arg(id: id, kind: akPositional, valueName: id.toUpperAscii, help: help, longHelp: longHelp,
      required: required, multiple: multiple, defaultValue: defaultValue,
      trailingVarArg: trailingVarArg)

proc values*(names: varargs[string]): seq[PossibleValue] =
  for name in names: result.add PossibleValue(name: name)

proc withDoc*(arg: Arg, doc: string, verbatim = false): Arg =
  ## The help and long help of an argument from its doc comment.
  result = arg
  (result.help, result.longHelp) = docComment(doc, verbatim)

proc command*(name, doc: string, args: seq[Arg] = @[], subcommands: seq[Cmd] = @[],
              verbatim = false, subcommandRequired = false, hidden = false): Cmd =
  ## A command, its about and long about from its doc comment.
  result = Cmd(name: name, args: args, subcommands: subcommands,
               subcommandRequired: subcommandRequired, hidden: hidden)
  (result.about, result.longAbout) = docComment(doc, verbatim)

proc isHelpOrVersion(arg: Arg): bool =
  ## The flags `build` adds. An option of the command may be called
  ## `version` too (`gleam hex retire --version 1.0.0`): it is an option.
  arg.kind == akFlag and arg.id in ["help", "version"]

proc longHelpExists(cmd: Cmd): bool =
  ## `long_help_exists_`: a long about, or an argument with a long help.
  cmd.longAbout.len > 0 or cmd.args.anyIt(not it.hidden and (it.longHelp.len > 0 or
    it.possibleValues.anyIt(it.help.len > 0)))

proc helpSubcommand(): Cmd =
  Cmd(name: "help", about: "Print this message or the help of the given subcommand(s)",
      isHelpSubcommand: true,
      args: @[positional("command", "Print help for the subcommand(s)", multiple = true)])

proc build*(cmd: Cmd) =
  ## `Command::_build_self`: add `-h`, `-V` and the `help` subcommand.
  let help = if cmd.longHelpExists:
      flag("help", "Print help (see more with '--help')", short = 'h',
           longHelp = "Print help (see a summary with '-h')")
    else:
      flag("help", "Print help", short = 'h')
  if not cmd.isHelpSubcommand:
    cmd.args.add help
  if cmd.version.len > 0:
    cmd.args.add flag("version", "Print version", short = 'V')
  for sub in cmd.subcommands: sub.build()
  if cmd.subcommands.len > 0:
    cmd.subcommands.add helpSubcommand()

proc visibleSubcommands(cmd: Cmd): seq[Cmd] =
  result = cmd.subcommands.filterIt(not it.hidden)
  if cmd.sortSubcommands:
    result.sort(proc (a, b: Cmd): int = cmp(a.name, b.name))

proc findSubcommand*(cmd: Cmd, name: string): Cmd =
  for sub in cmd.subcommands:
    if sub.name == name: return sub

# -- Usage ------------------------------------------------------------------------

proc argDisplay(arg: Arg): string =
  ## `Arg`'s `Display`: `--target <TARGET>`, `-t`, `<PROJECT_ROOT>`, `[FILES]...`.
  case arg.kind
  of akFlag:
    if arg.long.len > 0: "--" & arg.long else: "-" & $arg.short
  of akOption:
    (if arg.long.len > 0: "--" & arg.long else: "-" & $arg.short) & " <" & arg.valueName & ">"
  of akPositional:
    let name = if arg.required: "<" & arg.valueName & ">" else: "[" & arg.valueName & "]"
    if arg.multiple: name & "..." else: name

proc usage*(cmd: Cmd, binName: string): string =
  ## `Usage::create_usage_no_title`.
  result = binName
  let needsOptions = cmd.args.anyIt(it.kind != akPositional and not it.isHelpOrVersion and
                                     not it.hidden and not it.required)
  if needsOptions: result.add " [OPTIONS]"
  for arg in cmd.args:
    if arg.kind != akPositional and arg.required: result.add " " & arg.argDisplay
  for arg in cmd.args:
    if arg.kind == akPositional and not arg.hidden: result.add " " & arg.argDisplay
  if cmd.visibleSubcommands.len > 0:
    result.add(if cmd.subcommandRequired: " <COMMAND>" else: " [COMMAND]")

# -- Help -------------------------------------------------------------------------

proc useLongPv(arg: Arg, useLong: bool): bool =
  useLong and arg.possibleValues.anyIt(it.help.len > 0)

proc specVals(arg: Arg, useLong: bool): string =
  var vals: seq[string]
  if arg.kind != akFlag and arg.defaultValue.isSome:
    let value = arg.defaultValue.get
    vals.add "[default: " & (if value.len == 0 or ' ' in value: "\"" & value & "\"" else: value) & "]"
  if arg.possibleValues.len > 0 and not useLongPv(arg, useLong):
    vals.add "[possible values: " & arg.possibleValues.mapIt(it.name).join(", ") & "]"
  vals.join(if useLong: "\n" else: " ")

proc displayWidth(s: string): int = s.runeLen

proc indentLines(text, indent: string): string =
  ## `StyledStr::indent("", indent)`: every line after the first.
  text.replace("\n", "\n" & indent)

proc writeHelpText(output: var string, arg: Option[Arg], about, specVals: string,
                   nextLineHelp, useLong: bool, longest: int) =
  if nextLineHelp:
    output.add "\n" & Tab & NextLineIndent
  let spaces = if nextLineHelp: Tab.len + NextLineIndent.len else: longest + Tab.len * 2
  let trailingIndent = " ".repeat(spaces)
  var help = about
  var helpIsEmpty = help.len == 0
  let nextLineSpecs = useLong and arg.isSome
  if specVals.len > 0 and not nextLineSpecs:
    if not helpIsEmpty: help.add " "
    help.add specVals
    helpIsEmpty = help.len == 0
  output.add help.indentLines(trailingIndent)
  var hasPossibleValues = false
  if arg.isSome and useLongPv(arg.get, useLong):
    let pvs = arg.get.possibleValues
    hasPossibleValues = true
    var longest = 0
    for pv in pvs: longest = max(longest, pv.name.displayWidth)
    let pvSpaces = spaces + Tab.len - 2
    let pvIndent = " ".repeat(pvSpaces + 2)
    if not helpIsEmpty: output.add "\n\n" & " ".repeat(pvSpaces)
    output.add "Possible values:"
    for pv in pvs:
      var descr = pv.name
      if pv.help.len > 0:
        descr.add ": " & " ".repeat(longest - pv.name.displayWidth) & pv.help
      output.add "\n" & " ".repeat(pvSpaces) & "- " & descr.indentLines(pvIndent)
  if specVals.len > 0 and nextLineSpecs:
    var more = ""
    if not helpIsEmpty or hasPossibleValues: more.add "\n\n"
    more.add specVals
    output.add more.indentLines(trailingIndent)

proc argNextLineHelp(arg: Arg, useLong: bool, longest: int): bool =
  if useLong: return true
  let h = if arg.help.len > 0: arg.help else: arg.longHelp
  let hw = h.displayWidth + specVals(arg, useLong).displayWidth
  let taken = longest + Tab.len * 2
  TermWidth >= taken and taken / TermWidth > 0.40 and hw > TermWidth - taken

proc writeArgs(output: var string, args: seq[Arg], useLong: bool) =
  var longest = 2
  for arg in args:
    let width = arg.argDisplay.displayWidth
    longest = max(longest, if arg.long.len > 0: width + 4 else: width)
  let nextLineHelp = args.anyIt(argNextLineHelp(it, useLong, longest))
  for i, arg in args:
    if i != 0:
      output.add "\n"
      if nextLineHelp and useLong: output.add "\n"
    output.add Tab
    if arg.short != '\0': output.add "-" & $arg.short
    elif arg.long.len > 0: output.add "    "
    if arg.long.len > 0:
      if arg.short != '\0': output.add ", "
      output.add "--" & arg.long
    case arg.kind
    of akOption: output.add " <" & arg.valueName & ">"
    of akPositional: output.add arg.argDisplay
    of akFlag: discard
    # align_to_about
    if not (useLong or nextLineHelp):
      if arg.kind != akPositional:
        let selfLen = arg.argDisplay.displayWidth + 4
        let padding = if arg.long.len > 0: Tab.len else: Tab.len + 4
        output.add " ".repeat(longest + padding - selfLen)
      else:
        output.add " ".repeat(longest + Tab.len - arg.argDisplay.displayWidth)
    let about =
      if useLong: (if arg.longHelp.len > 0: arg.longHelp else: arg.help)
      else: (if arg.help.len > 0: arg.help else: arg.longHelp)
    writeHelpText(output, some(arg), about, specVals(arg, useLong), nextLineHelp, useLong, longest)

proc writeSubcommands(output: var string, cmd: Cmd) =
  var longest = 2
  let subs = cmd.visibleSubcommands
  for sub in subs: longest = max(longest, sub.name.displayWidth)
  let nextLineHelp = subs.anyIt(block:
    let h = if it.about.len > 0: it.about else: it.longAbout
    let taken = longest + Tab.len * 2
    TermWidth >= taken and taken / TermWidth > 0.40 and h.displayWidth > TermWidth - taken)
  for i, sub in subs:
    if i > 0: output.add "\n"
    output.add Tab & sub.name
    if not nextLineHelp: output.add " ".repeat(longest + Tab.len - sub.name.displayWidth)
    let about = if sub.about.len > 0: sub.about else: sub.longAbout
    writeHelpText(output, none(Arg), about, "", nextLineHelp, false, longest)

proc writeAllArgs(output: var string, cmd: Cmd, useLong: bool) =
  let positionals = cmd.args.filterIt(it.kind == akPositional and not it.hidden)
  let options = cmd.args.filterIt(it.kind != akPositional and not it.hidden)
  var first = true
  if cmd.visibleSubcommands.len > 0:
    first = false
    output.add "Commands:\n"
    writeSubcommands(output, cmd)
  if positionals.len > 0:
    if not first: output.add "\n\n"
    first = false
    output.add "Arguments:\n"
    writeArgs(output, positionals, useLong)
  if options.len > 0:
    if not first: output.add "\n\n"
    first = false
    output.add "Options:\n"
    writeArgs(output, options, useLong)

proc renderHelp*(cmd: Cmd, binName: string, useLong: bool): string =
  ## `Command::render_help` (`-h`) and `render_long_help` (`--help`).
  var output = ""
  let usageLine = "Usage: " & cmd.usage(binName)
  if cmd.helpTemplate.len > 0:
    # The root's template: "{name} {version}\n\n{usage-heading} {usage}\n\n{all-args}"
    output.add cmd.name & " " & cmd.version & "\n\n" & usageLine & "\n\n"
  else:
    let about = if useLong and cmd.longAbout.len > 0: cmd.longAbout else: cmd.about
    if about.len > 0: output.add about & "\n"
    output.add "\n" & usageLine & "\n\n"
  writeAllArgs(output, cmd, useLong)
  # write_help: trim the end, then one newline.
  output.stripLineEnd
  while output.len > 0 and output[^1] in {' ', '\n'}: output.setLen(output.len - 1)
  output & "\n"

# -- Suggestions --------------------------------------------------------------------

proc jaro*(a, b: string): float =
  ## strsim's `jaro`, on characters.
  let a = a.toRunes
  let b = b.toRunes
  if a.len == 0 and b.len == 0: return 1.0
  if a.len == 0 or b.len == 0: return 0.0
  let searchRange = max(0, max(a.len, b.len) div 2 - 1)
  var bConsumed = newSeq[bool](b.len)
  var matches = 0.0
  var transpositions = 0.0
  var bMatchIndex = 0
  for i, ac in a:
    let lower = max(0, i - searchRange)
    let upper = min(b.len - 1, i + searchRange)
    if lower > upper: continue
    for j in lower .. upper:
      if not bConsumed[j] and ac == b[j]:
        bConsumed[j] = true
        matches += 1
        if j < bMatchIndex: transpositions += 1
        bMatchIndex = j
        break
  if matches == 0: return 0.0
  (1.0 / 3.0) * ((matches / a.len.float) + (matches / b.len.float) +
                 ((matches - transpositions) / matches))

proc didYouMean(v: string, candidates: openArray[string]): seq[string] =
  ## clap's `did_you_mean`: the candidates more than 0.7 similar, best last.
  var found: seq[(float, string)]
  for pv in candidates:
    let confidence = jaro(v, pv)
    if confidence > 0.7:
      var pos = 0
      while pos < found.len and not (found[pos][0] > confidence): inc pos
      found.insert((confidence, pv), pos)
  found.mapIt(it[1])

# -- Errors -------------------------------------------------------------------------

proc smartUsage(cmd: Cmd, binName: string, used: seq[string]): string =
  ## `Usage::write_smart_usage`, the usage of an error: the required
  ## arguments and those given (`used`), without `[OPTIONS]`.
  if used.len == 0: return cmd.usage(binName)
  result = binName
  var opts: seq[string]
  for arg in cmd.args:
    if arg.kind != akPositional and arg.required and arg.id notin opts: opts.add arg.id
  for id in used:
    for arg in cmd.args:
      if arg.id == id and arg.kind != akPositional and id notin opts: opts.add id
  for id in opts:
    for arg in cmd.args:
      if arg.id == id: result.add " " & arg.argDisplay
  for arg in cmd.args:
    if arg.kind == akPositional and not arg.hidden:
      var shown = arg
      shown.required = arg.required or arg.id in used
      result.add " " & shown.argDisplay
  if cmd.subcommandRequired and cmd.visibleSubcommands.len > 0: result.add " <COMMAND>"

proc fail(kind: ClapErrorKind, message: string, cmd: Cmd, binName: string,
          tips: seq[string] = @[], suggested: seq[string] = @[], suggestedWhat = "",
          used: seq[string] = @[]) {.noreturn.} =
  var output = "error: " & message
  var didSuggest = false
  if suggested.len > 0:
    output.add "\n\n" & Tab & "tip: "
    if suggested.len == 1: output.add "a similar " & suggestedWhat & " exists: "
    else: output.add "some similar " & suggestedWhat & "s exist: "
    output.add suggested.mapIt("'" & it & "'").join(", ")
    didSuggest = true
  if tips.len > 0:
    if not didSuggest: output.add "\n"
    for tip in tips: output.add "\n" & Tab & "tip: " & tip
  output.add "\n\nUsage: " & cmd.smartUsage(binName, used)
  output.add "\n\nFor more information, try '--help'.\n"
  raise (ref ClapError)(kind: kind, output: output, exitCode: 2, msg: output)

proc display(kind: ClapErrorKind, output: string, exitCode: int, toStdout: bool) {.noreturn.} =
  raise (ref ClapError)(kind: kind, output: output, exitCode: exitCode, toStdout: toStdout,
                        msg: output)

# -- Parsing ------------------------------------------------------------------------

proc matchValue(arg: Arg, value: string, cmd: Cmd, binName: string): string =
  if arg.possibleValues.len == 0: return value
  for pv in arg.possibleValues:
    for name in @[pv.name] & pv.aliases:
      if name == value or (arg.ignoreCase and cmpIgnoreCase(name, value) == 0):
        return pv.name
  var message = "invalid value '" & value & "' for '" & arg.argDisplay & "'\n" & Tab &
    "[possible values: " & arg.possibleValues.mapIt(it.name).join(", ") & "]"
  let similar = didYouMean(value, arg.possibleValues.mapIt(it.name))
  var output = "error: " & message
  if similar.len > 0:
    output.add "\n\n" & Tab & "tip: a similar value exists: '" & similar[^1] & "'"
  output.add "\n\nFor more information, try '--help'.\n"
  raise (ref ClapError)(kind: ceInvalidValue, output: output, exitCode: 2, msg: output)

proc parse*(root: Cmd, argv: seq[string], binName = ""): Matches =
  ## `Command::try_get_matches_from`, without the program name. The usage
  ## lines name the program as it was called (`binName`, the file name of
  ## argv[0]), the command's name when there is none.
  var cmd = root
  var binName = if binName.len > 0: binName else: root.name
  var i = 0
  var positionalIndex = 0
  var trailing = false
  var seen: seq[string]  # ids given, for conflicts and duplicates
  proc positionals(c: Cmd): seq[Arg] = c.args.filterIt(it.kind == akPositional)
  while i < argv.len:
    let token = argv[i]
    inc i
    if trailing:
      let pos = positionals(cmd)
      result.values.mgetOrPut(pos[min(positionalIndex, pos.high)].id, @[]).add token
      continue
    if token == "--":
      trailing = true
      continue
    if token.startsWith("--") or (token.startsWith("-") and token.len > 1 and
                                  not (cmd.isHelpSubcommand)):
      var name, value: string
      var hasValue = false
      var arg: Arg
      var found = false
      if token.startsWith("--"):
        name = token[2 .. ^1]
        if '=' in name:
          value = name.split('=', 1)[1]
          name = name.split('=', 1)[0]
          hasValue = true
        for a in cmd.args:
          if a.kind != akPositional and a.long == name:
            arg = a
            found = true
            break
      else:
        name = $token[1]
        if token.len > 2:
          value = token[2 .. ^1]
          if value.startsWith("="): value = value[1 .. ^1]
          hasValue = true
        for a in cmd.args:
          if a.kind != akPositional and a.short == token[1]:
            arg = a
            found = true
            break
      if not found:
        var tips: seq[string]
        if token.startsWith("--"):
          # `did_you_mean_error`: the usage names what was given, and the
          # argument suggested.
          let longs = cmd.args.filterIt(it.long.len > 0 and it.kind != akPositional).mapIt(it.long)
          let similar = didYouMean(name, longs)
          var used = seen
          if similar.len > 0:
            for a in cmd.args:
              if a.long == similar[^1] and a.id notin used: used.add a.id
          let pos = positionals(cmd)
          if (similar.len == 0 or pos.anyIt(it.trailingVarArg)) and pos.len > 0:
            tips.add "to pass '" & token & "' as a value, use '-- " & token & "'"
          fail(ceUnknownArgument, "unexpected argument '" & token & "' found", cmd, binName,
               tips, (if similar.len > 0: @["--" & similar[^1]] else: @[]), "argument", used)
        if positionals(cmd).len > 0:
          tips.add "to pass '" & token & "' as a value, use '-- " & token & "'"
        fail(ceUnknownArgument, "unexpected argument '" & token & "' found", cmd, binName, tips)
      if arg.isHelpOrVersion:
        if arg.id == "help":
          # `write_help_err`: the long help only when there is one.
          display(ceDisplayHelp, cmd.renderHelp(binName,
                  useLong = token == "--help" and cmd.longHelpExists), 0, true)
        else:
          display(ceDisplayVersion, cmd.name & " " & cmd.version & "\n", 0, true)
      if arg.id in seen and arg.kind != akPositional:
        fail(ceArgumentConflict, "the argument '" & arg.argDisplay &
             "' cannot be used multiple times", cmd, binName)
      seen.add arg.id
      case arg.kind
      of akFlag:
        if hasValue:
          fail(ceTooManyValues, "unexpected value '" & value & "' for '" & arg.argDisplay &
               "' found; no more were expected", cmd, binName,
               # The values of a positional are not in clap's matcher yet.
               used = seen.filterIt(it notin positionals(cmd).mapIt(it.id)))
        result.flags.incl arg.id
      of akOption:
        if not hasValue:
          if i < argv.len and not (argv[i].startsWith("-") and argv[i].len > 1):
            value = argv[i]
            inc i
          else:
            var output = "error: a value is required for '" & arg.argDisplay &
              "' but none was supplied"
            if arg.possibleValues.len > 0:
              output.add "\n" & Tab & "[possible values: " &
                arg.possibleValues.mapIt(it.name).join(", ") & "]"
            output.add "\n\nFor more information, try '--help'.\n"
            raise (ref ClapError)(kind: ceInvalidValue, output: output, exitCode: 2, msg: output)
        result.values[arg.id] = @[matchValue(arg, value, cmd, binName)]
      of akPositional: discard
      continue
    # A subcommand, or a positional.
    if cmd.subcommands.len > 0 and positionalIndex == 0 and positionals(cmd).len == 0:
      let sub = cmd.findSubcommand(token)
      if sub.isNil:
        let names = cmd.subcommands.mapIt(it.name)
        let similar = didYouMean(token, names)
        fail(ceInvalidSubcommand, "unrecognized subcommand '" & token & "'", cmd, binName,
             suggested = similar, suggestedWhat = "subcommand")
      if sub.isHelpSubcommand:
        # `help [COMMAND]...`: the long help of the command named.
        var target = cmd
        var name = binName
        while i < argv.len:
          let next = target.findSubcommand(argv[i])
          if next.isNil or next.isHelpSubcommand:
            fail(ceInvalidSubcommand, "unrecognized subcommand '" & argv[i] & "'", target, name)
          target = next
          name.add " " & next.name
          inc i
        display(ceDisplayHelp, target.renderHelp(name, useLong = target.longHelpExists), 0, true)
      result.path.add sub.name
      binName.add " " & sub.name
      cmd = sub
      seen = @[]
      positionalIndex = 0
      continue
    let pos = positionals(cmd)
    if pos.len == 0 or positionalIndex >= pos.len:
      var tips: seq[string]
      fail(ceUnknownArgument, "unexpected argument '" & token & "' found", cmd, binName, tips)
    let arg = pos[positionalIndex]
    if arg.id notin seen: seen.add arg.id
    result.values.mgetOrPut(arg.id, @[]).add token
    if arg.trailingVarArg: trailing = true
    if not arg.multiple: inc positionalIndex
  # Missing subcommand: the help, on stderr, exit 2.
  if cmd.subcommandRequired and cmd.subcommands.len > 0:
    display(ceDisplayHelpOnMissing, cmd.renderHelp(binName, useLong = false), 2, false)
  # Required arguments.
  # Conflicts (`validate_conflicts`): the first argument given that has one.
  for id in seen:
    for arg in cmd.args:
      if arg.id == id and arg.conflictsWith.len > 0 and arg.conflictsWith in seen:
        var other: Arg
        for a in cmd.args:
          if a.id == arg.conflictsWith: other = a
        fail(ceArgumentConflict, "the argument '" & arg.argDisplay &
             "' cannot be used with '" & other.argDisplay & "'", cmd, binName,
             used = seen.filterIt(it != other.id))
  var missing: seq[string]
  var missingIds: seq[string]
  for arg in cmd.args:
    if arg.required and not result.values.hasKey(arg.id) and arg.id notin result.flags:
      missing.add arg.argDisplay
      missingIds.add arg.id
  if missing.len > 0:
    fail(ceMissingRequiredArgument, "the following required arguments were not provided:" &
         missing.mapIt("\n" & Tab & it).join(""), cmd, binName, used = seen & missingIds)
  # Defaults.
  for arg in cmd.args:
    if arg.defaultValue.isSome and not result.values.hasKey(arg.id):
      result.values[arg.id] = @[arg.defaultValue.get]

proc has*(m: Matches, id: string): bool = id in m.flags
proc get*(m: Matches, id: string): Option[string] =
  if m.values.hasKey(id) and m.values[id].len > 0: some(m.values[id][0]) else: none(string)
proc getAll*(m: Matches, id: string): seq[string] = m.values.getOrDefault(id)
