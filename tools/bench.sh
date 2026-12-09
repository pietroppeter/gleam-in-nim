#!/bin/sh
# bench: the benchmark of phase 7 (Performance). Builds the port's compiler (tools/gleamc.nim)
# once per variant of build options, then times every variant and the reference on:
#
#   stdlib   `compile-package` of gleam_stdlib to Erlang (tools/speed.nim, median of 9)
#   corpus   `compile-package` of every Erlang package of the corpus (median of 3, summed)
#   lsp      a language server session per project of $BENCH_LSP_PROJECTS: open, then the
#            hover and definition of every name (hover_over_the_corpus/drive.py, which also
#            checks that the port answers as the reference does), median of 3
#
#   sh tools/bench.sh OUT.json [NAME='NIM OPTIONS' | NAME=@BINARY ...]
#
# With no variant, one: port='-d:release -d:lto' (decision 0023). Each variant is built at the
# current checkout into build/bench/gleamc-NAME. OUT.json gets, per compiler, the three numbers in seconds (lsp per
# project), the language server answers that differ from the reference's, and the compiles that
# failed (a failure is fast, so its times mean nothing). Needs the corpus and its goldens
# (tools/corpus.nim fetch; tools/golden.nim run) and the reference binary ($GLEAM_BIN or
# reference/bin/gleam).
set -e
cd "$(dirname "$0")/.."
out=$1; shift
ref=${GLEAM_BIN:-$PWD/reference/bin/gleam}
projects=${BENCH_LSP_PROJECTS:-alii__arc gleam-lang__website zwubs__betamine}
[ $# -eq 0 ] && set -- "port=-d:release -d:lto"
mkdir -p build/bench
names=""
args="reference=$ref"
for v in "$@"; do
  name=${v%%=*}; opts=${v#*=}
  case $opts in
    @*) # a compiler built elsewhere (another commit, say): use it as it is
      echo "bench: $name is ${opts#@}"
      cp "${opts#@}" build/bench/gleamc-$name ;;
    *)
      echo "bench: building $name ($opts)"
      # shellcheck disable=SC2086
      nim c --hints:off $opts -o:build/bench/gleamc-$name tools/gleamc.nim ;;
  esac
  names="$names $name"
  args="$args $name=build/bench/gleamc-$name"
done
nim r --hints:off tools/golden.nim list > build/bench/golden.cases
# shellcheck disable=SC2086
nim r --hints:off -d:release tools/speed.nim --runs:9 --out:build/bench/stdlib.json $args | tee build/bench/speed.log
# shellcheck disable=SC2086
nim r --hints:off -d:release tools/speed.nim --runs:3 --cases:build/bench/golden.cases --out:build/bench/corpus.json $args | tee -a build/bench/speed.log
drive=docs/devlog/data/hover_over_the_corpus/drive.py
for name in $names; do
  for run in 1 2 3; do
    # shellcheck disable=SC2086
    python3 $drive "$ref" build/bench/gleamc-$name build/bench/lsp-$name-$run.json 2000 $projects
  done
done
python3 - "$out" $names <<'PY'
import json, statistics, sys
out, names = sys.argv[1], sys.argv[2:]
def total(path, name): return sum(json.load(open(path))[name].values())
result = {"reference": {"stdlib": total("build/bench/stdlib.json", "reference"),
                        "corpus": total("build/bench/corpus.json", "reference"), "lsp": {}}}
refs = {}
for name in names:
    runs = [json.load(open(f"build/bench/lsp-{name}-{r}.json")) for r in (1, 2, 3)]
    lsp, bad = {}, 0
    for project in [p["project"] for p in runs[0]]:
        rows = [next(p for p in run if p["project"] == project) for run in runs]
        lsp[project] = statistics.median(r["seconds"]["port"] for r in rows)
        refs.setdefault(project, []).extend(r["seconds"]["reference"] for r in rows)
        bad += sum(r["requests"] - r["identical"] for r in rows)
    result[name] = {"stdlib": total("build/bench/stdlib.json", name),
                    "corpus": total("build/bench/corpus.json", name), "lsp": lsp,
                    "lsp_differences": bad,
                    # A compile that failed is fast: count them, so that no one trusts its time.
                    "failures": sum(f"gleamc-{name} failed" in l for l in open("build/bench/speed.log"))}
result["reference"]["lsp"] = {p: statistics.median(s) for p, s in refs.items()}
for v in result.values():
    for k in ("stdlib", "corpus"): v[k] = round(v[k], 3)
    v["lsp"] = {p: round(s, 3) for p, s in sorted(v["lsp"].items())}
json.dump(result, open(out, "w"), indent=1, sort_keys=True)
for name, v in result.items():
    print(f"{name}: stdlib {v['stdlib']:.2f}s, corpus {v['corpus']:.1f}s, lsp " +
          ", ".join(f"{p} {s:.2f}s" for p, s in v["lsp"].items()))
PY
