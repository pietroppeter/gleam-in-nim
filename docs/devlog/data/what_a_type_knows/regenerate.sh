#!/usr/bin/env bash
# Regenerates the data of the post "What a type knows":
#   typecheck.out.txt  the functions on types of the port against upstream's, on random cases
#                      (needs cargo and the pinned source: bash reference/fetch.sh)
#   sizes.json         how many functions and lines were ported
# Run from the root of the repository.
set -euo pipefail
here=docs/devlog/data/what_a_type_knows
tools/typecheck.sh fuzz 200000 2026 2>/dev/null > "$here/typecheck.out.txt"
python3 - "$here" <<'PY'
import json, re, sys
here = sys.argv[1]
ref = [l.rstrip('\n').split(' | ') for l in open('build/typecheck/ref.txt')]
nim = open('src/gleam_in_nim/typ.nim').read().split('\n')
pretty = open('src/gleam_in_nim/typ/pretty.nim').read().split('\n')
json.dump({
    "answers_per_case": len(ref[0]),
    "same_as_true": sum(r[28] == 'true' for r in ref),
    "cases": len(ref),
    "nim_lines_typ": len(nim),
    "nim_lines_pretty": len(pretty),
}, open(here + '/sizes.json', 'w'), indent=1)
PY
cat "$here/typecheck.out.txt" "$here/sizes.json"
