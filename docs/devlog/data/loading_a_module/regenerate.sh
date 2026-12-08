#!/bin/sh
# Regenerates the data of the post "Loading a module": the two differential
# checks it quotes. Needs cargo (nightly) and the crates of the reference
# lock file; see tools/cachemetacheck.nim and tools/deptreecheck.nim.
set -e
cd "$(dirname "$0")/../../../.."
out=docs/devlog/data/loading_a_module
for seed in 1 2 3; do
  nim r -d:release --hints:off tools/cachemetacheck.nim --cases:5000 --seed:$seed | tail -1
done > $out/cachemeta.out.txt
nim r -d:release --hints:off tools/deptreecheck.nim | tail -1 > $out/deptree.out.txt
