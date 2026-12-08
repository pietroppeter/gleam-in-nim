#!/usr/bin/env bash
# The differential test of the Markdown renderer: pulldown-cmark 0.13.4 (the
# Rust crate, src/main.rs) and its port (driver.nim) render the same documents
# with the options Gleam uses, and the outputs are compared byte for byte.
#
#   tests/differential/markdown/run.sh [SEED] [N] [OUT.json]
#
# The documents: the inputs of the crate's test suite, the Markdown files and
# doc comments of the corpus (inputs.py; `nim r tools/corpus.nim fetch` first),
# then N (default 200000) of the suite's inputs mutated at random with SEED
# (mutate.py). With OUT.json, also writes the counts there.
set -euo pipefail
seed="${1:-1}"
n="${2:-200000}"
out="${3:+$(realpath -m "$3")}"
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cargo build --offline --quiet --release
nim c --hints:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
python3 inputs.py "$work/docs.bin" "$work/docs.names"
python3 - "$work" <<'PY'
import sys
w = sys.argv[1]
docs = open(f"{w}/docs.bin", "rb").read().split(b"\0")
names = open(f"{w}/docs.names", encoding="utf-8").read().split("\n")
open(f"{w}/suite.bin", "wb").write(b"\0".join(d for d, n in zip(docs, names) if n.startswith("suite/")))
PY
python3 mutate.py "$seed" "$n" "$work/suite.bin" "$work/mutated.bin"
for set in docs mutated; do
  ./target/release/markdown-driver < "$work/$set.bin" > "$work/$set.rust"
  "$work/driver" < "$work/$set.bin" > "$work/$set.nim"
done
python3 - "$work" "$seed" "$out" <<'PY'
import json, sys
w, seed, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
names = open(f"{w}/docs.names", encoding="utf-8").read().split("\n")
result = {"seed": seed, "sets": {}}
bad = 0
for s in ("docs", "mutated"):
    ins = open(f"{w}/{s}.bin", "rb").read().split(b"\0")
    rs = open(f"{w}/{s}.rust", "rb").read().split(b"\0")
    ns = open(f"{w}/{s}.nim", "rb").read().split(b"\0")
    assert len(ins) == len(rs) == len(ns), (s, len(ins), len(rs), len(ns))
    groups = {}
    for k, (r, n) in enumerate(zip(rs, ns)):
        g = s if s == "mutated" else ("suite" if names[k].startswith("suite/") else
            "doc comments" if names[k].endswith("///") else "Markdown files")
        c = groups.setdefault(g, {"documents": 0, "identical": 0, "panics": 0, "bytes": 0})
        c["documents"] += 1
        c["bytes"] += len(ins[k])
        if r == n:
            c["identical"] += 1
            c["panics"] += r == b"\x01PANIC"
        else:
            bad += 1
            label = names[k] if s == "docs" else f"mutated #{k}"
            print(f"ERROR {label}: the port's HTML differs")
    result["sets"].update(groups)
for g, c in result["sets"].items():
    print(f"{g}: {c['identical']}/{c['documents']} identical ({c['panics']} panic in both)")
if out:
    json.dump(result, open(out, "w"), indent=2)
print("all identical" if bad == 0 else f"{bad} differ")
sys.exit(1 if bad else 0)
PY
