#!/usr/bin/env bash
# The numbers of the post *Why no version fits*: runs the differential test of
# the port (as run.sh does) on several seeds and writes, as JSON, how many
# universes each gave, whether the outputs were identical, and which kind of
# answer upstream gave.
#
#   tests/differential/dependency/port_measure.sh COUNT OUT.json SEED...
set -euo pipefail
count="$1"; out="$(realpath -m "$2")"; shift 2
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
[[ -x target/release/dependency-driver ]] || ./build.sh > /dev/null
nim c --hints:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
nim c --hints:off -d:release -o:"$work/generate" generate.nim
for seed in "$@"; do
  "$work/generate" "$seed" "$count" > "$work/u$seed.txt"
  target/release/dependency-driver < "$work/u$seed.txt" > "$work/rust$seed.txt"
  "$work/driver" < "$work/u$seed.txt" > "$work/nim$seed.txt"
done
python3 - "$work" "$count" "$out" "$@" <<'PY'
import collections, json, sys
work, count, out, seeds = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4:]
kinds = [("missing_version", "doesn't have a version"), ("no_versions_in_range", "has no versions in the range"),
         ("paths", "There's no compatible version"), ("fallback", "The conflicting packages are"),
         ("locked", "Incompatible locked version"), ("fetch", "An error occurred while")]
runs, tally = [], collections.Counter()
for seed in seeds:
    rust = open(f"{work}/rust{seed}.txt").read()
    nim = open(f"{work}/nim{seed}.txt").read()
    runs.append({"seed": int(seed), "universes": count, "identical": rust == nim})
    for line in rust.splitlines():
        if line.startswith("ok"):
            tally["solved"] += 1
            continue
        message = json.loads(line[len("error "):])
        tally[next((k for k, text in kinds if text in message), "other")] += 1
json.dump({"runs": runs, "answers": dict(tally)}, open(out, "w"), indent=2)
print(json.dumps({"runs": runs, "answers": dict(tally)}))
PY
