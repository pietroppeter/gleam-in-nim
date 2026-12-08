#!/usr/bin/env bash
# Regenerates mutate.out.txt: the check of findNode on broken modules, two seeds.
set -eu
cd "$(dirname "$0")/../../../.."
out=docs/devlog/data/under_the_cursor/mutate.out.txt
: > "$out"
for seed in 1 2; do
  echo "seed $seed: $(bash tools/locatecheck.sh mutate "$seed" 2>/dev/null | tail -1)" >> "$out"
done
cat "$out"
