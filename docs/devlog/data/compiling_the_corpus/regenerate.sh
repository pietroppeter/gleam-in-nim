#!/bin/sh
# Regenerates difftest.out.txt: the port's compile-package against the
# reference's, on every package of the corpus. Needs the corpus and its goldens
# (nim r tools/corpus.nim fetch; nim r tools/golden.nim run).
set -e
cd "$(dirname "$0")/../../../.."
nim c --hints:off -d:release -o:build/gleamc tools/gleamc.nim
nim r --hints:off tools/golden.nim list > build/golden.cases
out=docs/devlog/data/compiling_the_corpus/difftest.out.txt
nim r --hints:off -d:release tools/difftest.nim erlang --candidate:"$PWD/build/gleamc" --cases:build/golden.cases | tail -1 > "$out"
nim r --hints:off -d:release tools/difftest.nim javascript --candidate:"$PWD/build/gleamc" --cases:build/golden.cases | tail -1 >> "$out"
python3 - build/golden.cases >> "$out" <<'PY'
import json, os, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
for t in ("erlang", "javascript"):
    r = [x for x in rows if x["target"] == t]
    repos = {"__".join(x["id"].split("__")[:2]) for x in r}
    files = 0
    for x in r:
        for _, _, fs in os.walk(os.path.join(x["expected"], "out")):
            files += sum(1 for f in fs if not f.endswith((".cache", ".cache_meta")))
    print(f"{t}: {len(r)} packages from {len(repos)} repositories, {files} files")
PY
