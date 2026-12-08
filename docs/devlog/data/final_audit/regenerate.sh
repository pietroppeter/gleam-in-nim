#!/bin/sh
# Regenerates the data of the post The audit, part one. Needs the reference checkout
# (GLEAM_REF), the reference binary (GLEAM_BIN), OTP 28 on the PATH, cargo (nightly) for the
# oracles, and the corpus with its goldens (tools/corpus.nim fetch; tools/golden.nim run).
# Takes about an hour. runs.tsv and sizes.tsv are written by hand from the outputs.
set -e
cd "$(dirname "$0")/../../../.."
data=docs/devlog/data/final_audit
ref=${GLEAM_BIN:-reference/bin/gleam}
export GLEAM_AUDIT_LOG=$PWD/build/audit.log
rm -f "$GLEAM_AUDIT_LOG"
nim r -d:release tests/all.nim
rm -rf build/test_commands
nim r -d:release tests/test_commands.nim
nim r -d:release tests/test_output.nim
unset GLEAM_AUDIT_LOG
bash tools/erlgen.sh
bash tools/jsgen.sh
bash tools/errorcheck.sh
bash tools/exhaustoracle.sh
evidence=build/audit-evidence
mkdir -p $evidence/erlang $evidence/javascript $evidence/errors
cp build/erlang/cases.txt build/erlang/more.txt $evidence/erlang/
cp build/javascript/cases.txt build/javascript/more.txt $evidence/javascript/
cp build/errors/cases.jsonl $evidence/errors/
nim r -d:release tools/audit.nim build/audit.log $data/ledger.json --evidence:$evidence
nim c -d:release -d:ssl -o:build/gleamc tools/gleamc.nim
nim r --hints:off tools/golden.nim list > build/golden.cases
nim r -d:release tools/speed.nim --runs:9 --out:$data/stdlib.json reference=$ref port=build/gleamc
nim r -d:release tools/speed.nim --runs:3 --cases:build/golden.cases --out:$data/corpus.json reference=$ref port=build/gleamc
