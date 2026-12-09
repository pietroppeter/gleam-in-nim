#!/bin/bash
# The last run of every comparison, for the post The audit, closing. Each check runs the port
# against the reference (the binary, or the crates of the pinned snapshot through a driver in
# tests/differential/) and writes its whole output to build/closing/NAME.log; this script keeps
# the last lines of each in build/closing/summary.txt, from which closing.tsv is written by
# hand. Needs what regenerate.sh needs (GLEAM_REF, GLEAM_BIN, OTP 28, cargo nightly, the corpus
# and its goldens), plus Node, and a build/gleamc built with -d:release -d:ssl. Takes a few
# hours: run the checks you need by name (`closing.sh difftest-erlang projectcheck`).
cd "$(dirname "$0")/../../../.."
out=build/closing
mkdir -p $out
ref=${GLEAM_BIN:-reference/bin/gleam}
[ -f build/golden.cases ] || nim r --hints:off tools/golden.nim list > build/golden.cases

check() {
  name=$1; shift
  if [ -n "$only" ] && ! echo " $only " | grep -q " $name "; then return; fi
  start=$(date +%s)
  "$@" > $out/$name.log 2>&1
  code=$?
  {
    echo "=== $name (exit $code, $(( $(date +%s) - start )) s): $*"
    grep -v -e 'Warning:' -e 'Hint:' -e '^CC:' $out/$name.log | tail -n 4
  } >> $out/summary.txt
}

only="$*"
[ -z "$only" ] && rm -f $out/summary.txt
nr="nim r --hints:off -d:release"
check lexer bash tools/lexcheck.sh corpus .corpus-cache
rm -rf build/lexcheck  # the token dumps of the corpus take gigabytes
# the parse dumps of the whole corpus do not fit on a small disk: one checkout at a time
check parser bash -c 'for d in .corpus-cache/*/; do bash tools/parsecheck.sh corpus "$d" 2>&1 |
  grep -E "^(ok|ERROR)" | sed "s|^|$d |"; rm -f build/parsecheck/corpus.*; done'
rm -rf build/parsecheck
check difftest-format $nr tools/difftest.nim format --candidate:build/gleamc
check difftest-erlang $nr tools/difftest.nim erlang --candidate:build/gleamc --cases:build/golden.cases
check difftest-javascript $nr tools/difftest.nim javascript --candidate:build/gleamc --cases:build/golden.cases
check erlgen bash tools/erlgen.sh
check jsgen bash tools/jsgen.sh
check errors bash tools/errorcheck.sh
check exhaustiveness bash tools/exhaustoracle.sh
rm -rf build/exhaustiveness
check wildtypes $nr tools/wildtypes.nim
check metadata $nr tools/metadatacheck.nim
check cachemeta $nr tools/cachemetacheck.nim
check deptree $nr tools/deptreecheck.nim
check lsp $nr tools/lspcheck.nim check
check cli $nr tools/clicheck.nim
check deps $nr tools/depscheck.nim
check tar bash tests/differential/tar/run.sh
check hextarball $nr tools/hextarballcheck.nim
check docs $nr tools/docscheck.nim
check browser $nr tools/browsercheck.nim
check wasm nim js --hints:off -d:nodejs -d:release -r tests/test_wasm.nim
check abstr bash tools/abstrcheck.sh
check porttests-erlang $nr tools/porttests.nim all --target erlang --compare
check porttests-javascript $nr tools/porttests.nim all --target javascript --compare
check m6 sh tools/m6check.sh build/gleamc
check projects $nr tools/projectcheck.nim
check every-request python3 docs/devlog/data/every_request_everywhere/drive.py $ref build/gleamc $out/every_request.json
cat $out/summary.txt
