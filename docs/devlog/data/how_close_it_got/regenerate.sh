#!/bin/sh
# Regenerates the data of the post How close it got (perf-report).
#
# bench.json: tools/bench.sh with the port as it was when phase 7 started (main at the merge of
# PR 150, commit 4f9914d, -d:release) and as it is now (-d:release -d:lto), in one session.
# instructions.json: callgrind's instructions for compile-package of gleam_stdlib, for the
# reference and both builds of the port, and for the parts of the port now (a -d:release
# --debugger:native build, as in the post The benchmark and the plan).
set -e
cd "$(dirname "$0")/../../../.."
data=docs/devlog/data/how_close_it_got
mkdir -p build/bench
if [ ! -x build/bench/gleamc-before-bin ]; then
  rm -rf build/bench/before-src
  git worktree add build/bench/before-src 4f9914d
  ln -s "$PWD/deps" build/bench/before-src/deps
  (cd build/bench/before-src && nim c --hints:off -d:release -o:../gleamc-before-bin tools/gleamc.nim)
fi
[ "$1" = "--no-bench" ] || sh tools/bench.sh $data/bench.json before=@build/bench/gleamc-before-bin after='-d:release -d:lto'
nim c --hints:off -d:release --debugger:native -o:build/bench/gleamc-prof tools/gleamc.nim
p=$PWD/.corpus-cache/gleam-lang__stdlib
ref=${GLEAM_BIN:-$PWD/reference/bin/gleam}
for c in reference:$ref before:build/bench/gleamc-before-bin after:build/bench/gleamc-after parts:build/bench/gleamc-prof; do
  name=${c%%:*}; bin=${c#*:}
  rm -rf build/bench/out
  valgrind --tool=callgrind --callgrind-out-file=build/bench/cg-report-$name.out $bin \
    compile-package --target erlang --package $p --out build/bench/out --lib $p/build/dev/erlang --no-beam
  callgrind_annotate --inclusive=yes --threshold=100 build/bench/cg-report-$name.out > build/bench/cg-report-$name.txt
done
python3 - $data/instructions.json <<'PY'
import json, re, sys
def counts(path):
    out = []
    for line in open(path):
        m = re.match(r"\s*([\d,]+) \(", line)
        if m: out.append((int(m.group(1).replace(",", "")), line))
    return out
def largest(rows, needle):
    return max((n for n, l in rows if needle in l), default=0)
result = {name: largest(counts(f"build/bench/cg-report-{name}.txt"), "PROGRAM TOTALS")
          for name in ("reference", "before", "after")}
parts = counts("build/bench/cg-report-parts.txt")
result["parts"] = {
  "total": largest(parts, "PROGRAM TOTALS"),
  "typing": largest(parts, "package_compiler::analyse(var"),
  "reading caches": largest(parts, "metadata::decode(openArray<uInt8>, uid"),
  "writing caches": largest(parts, "metadata::encode(module_interface"),
  "generating Erlang": largest(parts, "codegen::render(codegen::Erlang"),
  "parsing": largest(parts, "parse::parseModule(string"),
  "allocating and freeing": largest(parts, "system::rawAlloc(var") + largest(parts, "system::rawDealloc(var"),
}
json.dump(result, open(sys.argv[1], "w"), indent=1)
print(json.dumps(result, indent=1))
PY
