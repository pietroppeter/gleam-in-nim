#!/usr/bin/env bash
# Runs the exhaustiveness oracle on every module of upstream's type checker
# tests and compares the port with it:
#
#   bash tools/exhaustoracle.sh           build, record, compare
#   bash tools/exhaustoracle.sh --golden  also rewrite tests/golden/exhaustiveness
#
# The golden file is what CI checks without cargo: each recorded case once.
# Needs cargo (a toolchain recent enough for the pinned checkout: Rust 1.99 or
# later, for example RUSTUP_TOOLCHAIN=nightly) and the pinned source.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mkdir -p build/exhaustiveness
bash tests/differential/exhaustiveness/build.sh
nim r --hints:off tools/exhaustcases.nim > build/exhaustiveness/cases.jsonl
tests/differential/exhaustiveness/target/release/exhaustiveness-driver \
  build/exhaustiveness/cases.jsonl > build/exhaustiveness/oracle.jsonl
nim r --hints:off -d:release tools/exhaustcheck.nim build/exhaustiveness/oracle.jsonl
if [ "${1:-}" = "--golden" ]; then
  python3 - <<'PY'
import json
sources = {}
for line in open("build/exhaustiveness/cases.jsonl"):
    case = json.loads(line)
    sources[case["name"]] = case["src"]
seen, out = set(), []
for line in open("build/exhaustiveness/oracle.jsonl"):
    module = json.loads(line)
    records = []
    for record in module.get("records", []):
        key = json.dumps(record, sort_keys=True)
        if key not in seen:
            seen.add(key)
            records.append(record)
    if records:
        out.append(json.dumps({"name": module["name"], "src": sources[module["name"]],
                               "records": records},
                              sort_keys=True, separators=(",", ":")))
open("tests/golden/exhaustiveness/oracle.jsonl", "w").write("\n".join(out) + "\n")
print(f"exhaustoracle: golden has {sum(len(json.loads(l)['records']) for l in out)} cases")
PY
fi
