## Compares the port's module order (`dep_tree.nim`) with upstream's
## dep_tree.rs and petgraph, through the driver of tests/differential/dep_tree,
## on random graphs: acyclic and cyclic, self-loops, repeated edges, repeated
## names, dependencies that are not modules.
##
##   nim r -d:release tools/deptreecheck.nim [--cases:N] [--seed:S]
##
## One `ERROR` line per graph whose order or cycle differs, a summary last.
import std/[os, osproc, parseopt, random, strutils]
import common
import gleam_in_nim/dep_tree

when isMainModule:
  var count = 20000
  var seed = 2026
  for kind, key, val in getopt():
    if kind == cmdLongOption and key == "cases": count = parseInt(val)
    elif kind == cmdLongOption and key == "seed": seed = parseInt(val)
  let target = repoDir / "build" / "dep_tree"
  let driver = target / "release" / "dep-tree-driver"
  if not fileExists(driver):
    putEnv("RUSTUP_TOOLCHAIN", getEnv("RUSTUP_TOOLCHAIN", "nightly"))
    let (output, code) = execCmdEx("cargo build --release --offline --target-dir " &
      quoteShell(target), workingDir = repoDir / "tests" / "differential" / "dep_tree")
    if code != 0:
      echo output
      quit "ERROR the driver does not build", 1
  var r = initRand(seed)
  var graphs: seq[seq[(string, seq[string])]]
  var input = ""
  for i in 0 ..< count:
    let n = r.rand(1 .. 12)
    let acyclic = r.rand(1) == 0
    var names: seq[string]
    for k in 0 ..< n: names.add "m" & $r.rand(0 .. (if r.rand(9) == 0: n div 2 else: 30))
    var graph: seq[(string, seq[string])]
    var line: seq[string]
    for k, name in names:
      var deps: seq[string]
      for d in 0 ..< r.rand(0 .. 4):
        if r.rand(7) == 0: deps.add "x" & $r.rand(9)
        elif acyclic and k > 0: deps.add names[r.rand(0 .. k - 1)]
        elif not acyclic: deps.add r.sample(names)
      graph.add (name, deps)
      line.add name & ":" & deps.join(",")
    graphs.add graph
    input.add line.join(" ") & "\n"
  createDir(target)
  writeFile(target / "cases.txt", input)
  let (output, code) = execCmdEx(quoteShell(driver) & " < " & quoteShell(target / "cases.txt"))
  if code != 0:
    echo output
    quit "ERROR the driver failed", 1
  let answers = output.strip(leading = false).splitLines
  var same, failed, cycles = 0
  for i, graph in graphs:
    var got = ""
    try:
      got = "ok " & toposortDeps(graph).join(" ")
    except DepTreeFailure as e:
      got = "cycle " & e.error.vCycle.join(" ")
      inc cycles
    got = got.strip
    if got == answers[i].strip: inc same
    else:
      inc failed
      if failed <= 20: echo "ERROR graph ", i, ": got ", got, ", expected ", answers[i]
  echo "deptreecheck: ", graphs.len, " graphs (", cycles, " with a cycle): ", same,
    " identical, ", failed, " different"
  if failed > 0: quit 1
