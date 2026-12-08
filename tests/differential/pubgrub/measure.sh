#!/usr/bin/env bash
# Writes the numbers of the post *pubgrub, in Nim*: runs the differential test
# on several seeds and counts the kinds of derivation tree nodes the crate
# printed for the first one.
#
#   tests/differential/pubgrub/measure.sh OUT.json [COUNT] [SEEDS...]
#
# The mutants are counted by mutants.sh; pass its summary line in MUTANTS
# ("mutants: N caught, M survived") and the worlds per mutant in
# MUTANT_UNIVERSES.
set -euo pipefail
out="$(realpath -m "$1")"; shift
cd "$(dirname "${BASH_SOURCE[0]}")"
count="${1:-20000}"; shift || true
seeds=("${@:-11 12 13 14 15}")
seeds=(${seeds[@]})
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
../dependency/vendor.sh > /dev/null
cargo build --quiet --release 2> /dev/null || cargo build --release
nim c --hints:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
runs=""
for seed in "${seeds[@]}"; do
  nim r --hints:off generate.nim "$seed" "$count" > "$work/u-$seed.txt"
  target/release/pubgrub-driver < "$work/u-$seed.txt" > "$work/r-$seed.txt"
  "$work/driver" < "$work/u-$seed.txt" > "$work/n-$seed.txt"
  identical=false
  cmp -s "$work/r-$seed.txt" "$work/n-$seed.txt" && identical=true
  solved=$(grep -c '^ok' "$work/r-$seed.txt" || true)
  unsolved=$(grep -c '^no solution' "$work/r-$seed.txt" || true)
  runs="$runs${runs:+,}
    {\"seed\": $seed, \"universes\": $count, \"solved\": $solved, \"unsolved\": $unsolved, \"identical\": $identical}"
  echo "seed $seed: $solved solved, $unsolved without a solution, identical: $identical"
done
first="${seeds[0]}"
# Count the nodes of the trees before collapse_no_versions only.
before="$work/before.txt"
awk '/^no solution/{t=1;next} /^packages/{t=0} t' "$work/r-$first.txt" > "$before"
c() { grep -c "$1" "$before" || true; }
mutants="${MUTANTS:-mutants: 0 caught, 0 survived}"
caught=$(echo "$mutants" | sed -E 's/.* ([0-9]+) caught.*/\1/')
survived=$(echo "$mutants" | sed -E 's/.* ([0-9]+) survived.*/\1/')
cat > "$out" <<JSON
{
  "generator": {"packages": 8, "versions": 7},
  "runs": [$runs
  ],
  "shapes": {
    "seed": $first, "universes": $count,
    "derived": $(c 'derived '), "shared": $(c 'derived Some'),
    "from_dependency_of": $(c 'from_dependency_of:'), "no_versions": $(c 'no_versions:'),
    "custom": $(c 'custom:'), "not_root": $(c 'not_root:')
  },
  "mutants": {"total": $((caught + survived)), "caught": $caught, "survived": $survived, "universes": ${MUTANT_UNIVERSES:-0}}
}
JSON
echo "wrote $out"
