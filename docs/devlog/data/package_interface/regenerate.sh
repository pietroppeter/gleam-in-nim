#!/usr/bin/env bash
# Regenerates interface.txt and build.txt: the port against every corpus golden.
# Needs `nim r tools/corpus.nim fetch` and `nim r tools/golden.nim run` first.
# One line per package: exit code, the tool's summary line, the golden's folder.
set -u
cd "$(dirname "$0")/../../../.."
here=docs/devlog/data/package_interface
bin=build/pkginterface/pkginterface
nim c -d:release --hints:off -o:$bin tools/pkginterface.nim
golden_dir() { # .corpus-cache/golden/<repo>/<package or _root> -> the package's folder
  local rel=${1#.corpus-cache/golden/}; local repo=${rel%%/*}; local pkg=${rel#*/}
  if [ "$pkg" = "_root" ]; then echo .corpus-cache/$repo; else echo .corpus-cache/$repo/$pkg; fi
}
find .corpus-cache/golden -name interface.json | LC_ALL=C sort | while read -r g; do
  d=$(dirname "$g"); out=$(timeout 300 $bin "$(golden_dir "$d")" "$g" 2>&1); code=$?
  echo "$code $(echo "$out" | tail -1) ${d#.corpus-cache/golden/}"
done > $here/interface.txt
find .corpus-cache/golden -name build-erlang.txt | LC_ALL=C sort | while read -r g; do
  d=$(dirname "$g"); out=$(timeout 300 $bin --build "$(golden_dir "$d")" "$g" 2>&1); code=$?
  echo "$code $(echo "$out" | tail -1) ${d#.corpus-cache/golden/}"
done > $here/build.txt
