#!/bin/sh
# Regenerates the data of the post Where the time goes: the port at four commits
# (before the side quest, then after each of its three fixes) and the reference
# gleam, timed on gleam_stdlib and on every Erlang package of the corpus, and the
# instructions each port build executes on gleam_stdlib (valgrind's callgrind).
# Needs the corpus and its goldens (nim r tools/corpus.nim fetch; nim r tools/golden.nim run)
# and valgrind. Takes about half an hour.
set -e
cd "$(dirname "$0")/../../../.."
data=docs/devlog/data/where_the_time_goes
ref=${GLEAM_BIN:-reference/bin/gleam}
builds="before=11ad77a lookups=3afb5f9 scope=dedda40 names=fd84657"
mkdir -p build/speed
for b in $builds; do
  name=${b%%=*}; commit=${b#*=}
  [ -x build/speed/gleamc-$name-$commit ] && continue   # already built
  rm -rf build/speed/src && mkdir -p build/speed/src
  git archive "$commit" | tar -x -C build/speed/src
  (cd build/speed/src && nim c --hints:off -d:release --debugger:native -o:../gleamc-$name-$commit tools/gleamc.nim)
done
nim r --hints:off tools/golden.nim list > build/golden.cases
args="reference=$ref"
for b in $builds; do args="$args ${b%%=*}=build/speed/gleamc-${b%%=*}-${b#*=}"; done
nim r --hints:off -d:release tools/speed.nim --runs:9 --out:$data/stdlib.json $args
nim r --hints:off -d:release tools/speed.nim --runs:3 --cases:build/golden.cases --out:$data/corpus.json $args
p=.corpus-cache/gleam-lang__stdlib
: > $data/instructions.txt
: > $data/hotspots.txt
for b in $builds; do
  name=${b%%=*}; bin=build/speed/gleamc-$name-${b#*=}
  rm -rf build/speed/out
  valgrind --tool=callgrind --callgrind-out-file=build/speed/cg-$name $bin compile-package \
    --target erlang --package $p --out build/speed/out --lib $p/build/dev/erlang --no-beam \
    2>&1 >/dev/null | sed -n 's/.*refs: *\([0-9,]*\).*/\1/p' | tr -d , | sed "s/^/$name /" >> $data/instructions.txt
  # Instructions spent inside each hot spot (inclusive), one line per spot.
  callgrind_annotate --inclusive=yes --threshold=100 build/speed/cg-$name > build/speed/cg-$name.txt
  for spot in 'module_interface::eqcopy_(var<module_interface::ModuleInterface>' \
      'environment::openNewScope(ref' 'environment::closeScope(ref' 'metadata::checkName(' \
      'eqdup_(seq<KeyValuePair<string, module_interface::ModuleInterface>'; do
    n=$(grep -F "$spot" build/speed/cg-$name.txt | awk '{print $1}' | tr -d , | sort -rn | head -1)
    echo "$name ${n:-0} $spot" >> $data/hotspots.txt
  done
done
