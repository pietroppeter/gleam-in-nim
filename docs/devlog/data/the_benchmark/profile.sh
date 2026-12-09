#!/bin/sh
# Regenerates profile.json of the post The benchmark and the plan: callgrind on the port
# (-d:release --debugger:native) compiling gleam_stdlib, and on the language server session of
# the benchmark for gleam-lang__website (2000 hovers and definitions); then, for each part
# named below, the largest inclusive count of instructions of its function.
set -e
cd "$(dirname "$0")/../../../.."
data=docs/devlog/data/the_benchmark
nim c --hints:off -d:release --debugger:native -o:build/bench/gleamc-prof tools/gleamc.nim
p=$PWD/.corpus-cache/gleam-lang__stdlib
rm -rf build/bench/out
valgrind --tool=callgrind --callgrind-out-file=build/bench/cg-stdlib.out build/bench/gleamc-prof \
  compile-package --target erlang --package $p --out build/bench/out --lib $p/build/dev/erlang --no-beam
w=$PWD/.corpus-cache/gleam-lang__website
python3 -c "
import os, sys
sys.path.insert(0, 'docs/devlog/data/hover_over_the_corpus')
import drive
data, _ = drive.session('$w', 2000)
open('build/bench/website.lsp', 'wb').write(data)"
rm -rf $w/build/lsp
(cd $w && valgrind --tool=callgrind --callgrind-out-file=$OLDPWD/build/bench/cg-website.out \
  $OLDPWD/build/bench/gleamc-prof lsp < $OLDPWD/build/bench/website.lsp > /dev/null)
callgrind_annotate --inclusive=yes --threshold=100 build/bench/cg-stdlib.out > build/bench/cg-stdlib.txt
callgrind_annotate --inclusive=yes --threshold=100 build/bench/cg-website.out > build/bench/cg-website.txt
python3 - $data/profile.json <<'PY'
import json, re, sys
def counts(path):
    out = []
    for line in open(path):
        m = re.match(r"\s*([\d,]+) \(", line)
        if m: out.append((int(m.group(1).replace(",", "")), line))
    return out
def largest(rows, needle):
    return max((n for n, l in rows if needle in l), default=0)
build = counts("build/bench/cg-stdlib.txt")
session = counts("build/bench/cg-website.txt")
result = {
  "stdlib": {
    "total": largest(build, "PROGRAM TOTALS"),
    "typing": largest(build, "package_compiler::analyse(var"),
    "reading caches": largest(build, "metadata::decode(openArray<uInt8>, uid"),
    "writing caches": largest(build, "metadata::encode(module_interface"),
    "generating Erlang": largest(build, "codegen::render(codegen::Erlang"),
    "parsing": largest(build, "parse::parseModule(string"),
    "allocating and freeing": largest(build, "system::rawAlloc(var") + largest(build, "system::rawDealloc(var"),
  },
  "website": {
    "total": largest(session, "PROGRAM TOTALS"),
    "finding the node under the cursor": largest(session, "engine::nodeAtPosition("),
    "compiling the project": largest(session, "compiler::compile(ref"),
  },
}
json.dump(result, open(sys.argv[1], "w"), indent=1)
print(json.dumps(result, indent=1))
PY
