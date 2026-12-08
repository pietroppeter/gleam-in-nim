#!/usr/bin/env bash
# Runs the errors oracle on every test of upstream's type checker that prints
# an error or a warning (and on the cases of tests/differential/errors/extra.jsonl,
# written by hand for the errors no test reaches), and compares the port's
# messages with it:
#
#   bash tools/errorcheck.sh           build, record, compare
#   bash tools/errorcheck.sh --golden  also rewrite tests/golden/errors and
#                                      the numbers of the post on it
#
# It also checks the oracle against upstream's own snapshots: each snapshot of
# an error or a warning whose source is one of the cases must hold the
# messages the oracle printed for it (so the oracle runs the tests as the
# tests run).
#
# The golden file is what CI checks without cargo: every case with an error or
# a warning.
# Needs cargo (a toolchain recent enough for the pinned checkout: Rust 1.99 or
# later, for example RUSTUP_TOOLCHAIN=nightly) and the pinned source.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mkdir -p build/errors
bash tests/differential/errors/build.sh
nim r --hints:off tools/errorcases.nim > build/errors/cases.jsonl
cat tests/differential/errors/extra.jsonl >> build/errors/cases.jsonl
tests/differential/errors/target/release/errors-driver \
  build/errors/cases.jsonl > build/errors/oracle.jsonl
nim r --hints:off -d:release tools/errorcheck.nim build/errors/cases.jsonl build/errors/oracle.jsonl
python3 - "${GLEAM_REF:-reference/gleam}" <<'PY'
import glob, json, re, sys
ref = sys.argv[1]
printed = {"ERROR": {}, "WARNING": {}}
names = {}
for line in open("build/errors/oracle.jsonl"):
    case = json.loads(line)
    names[case["name"]] = case
for line in open("build/errors/cases.jsonl"):
    case = json.loads(line)
    oracle = names[case["name"]]
    if "pretty" in oracle:
        printed["ERROR"].setdefault(case["src"], set()).add(oracle["pretty"].rstrip("\n"))
    if oracle["warnings"]:
        text = "".join(pretty for _, pretty in oracle["warnings"])
        printed["WARNING"].setdefault(case["src"], set()).add(text.rstrip("\n"))
checks = {}
for kind in ["ERROR", "WARNING"]:
    snapshots = same = 0
    for path in sorted(glob.glob(f"{ref}/compiler-core/src/type_/tests/snapshots/*.snap")):
        body = open(path).read().split("\n---\n", 1)[1]
        match = re.match(r"----- SOURCE CODE\n(.*)\n\n----- " + kind + r"\n(.*)", body, re.S)
        if not match:
            continue
        src = match.group(1).rsplit("-- main.gleam\n", 1)[-1]
        if src not in printed[kind]:
            continue
        snapshots += 1
        if match.group(2).rstrip("\n") in printed[kind][src]:
            same += 1
        else:
            print(f"ERROR {path}: the oracle prints another message")
    print(f"errorcheck: {snapshots} {kind.lower()} snapshots, {same} hold the oracle's messages")
    checks[kind.lower()] = {"snapshots": snapshots, "identical": same}
json.dump(checks, open("build/errors/snapshots.json", "w"))
PY
if [ "${1:-}" = "--golden" ]; then
  mkdir -p tests/golden/errors docs/devlog/data/warning_messages
  python3 - <<'PY'
import json
sources = {}
for line in open("build/errors/cases.jsonl"):
    case = json.loads(line)
    sources[case["name"]] = case["src"]
out = []
for line in open("build/errors/oracle.jsonl"):
    case = json.loads(line)
    if "errors" in case or case["warnings"]:
        record = {"name": case["name"], "src": sources[case["name"]],
                  "warnings": case["warnings"]}
        if "errors" in case:
            record.update(errors=case["errors"], names=case["names"], pretty=case["pretty"])
        out.append(json.dumps(record, sort_keys=True, separators=(",", ":")))
open("tests/golden/errors/oracle.jsonl", "w").write("\n".join(out) + "\n")
print(f"errorcheck: golden has {len(out)} cases")
snapshots = json.load(open("build/errors/snapshots.json"))
cases = sum(1 for line in open("build/errors/cases.jsonl"))
# The numbers of the latest post (the type error post keeps the ones it was written with).
json.dump(dict(errors=snapshots["error"], warnings=snapshots["warning"], cases=cases),
    open("docs/devlog/data/warning_messages/checks.json", "w"), indent=2)
PY
fi
