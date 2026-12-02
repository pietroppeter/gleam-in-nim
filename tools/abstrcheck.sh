#!/usr/bin/env bash
# Does the Nim binary builder write the `.abstr` files the reference compiler
# writes? Compile packages of the corpus with the reference `gleam`, turn every
# `.abstr` file back into builder calls (tools/abstr2calls.escript), replay the
# calls with the Nim builder (tools/erldump.nim) and compare the bytes.
#
#   tools/abstrcheck.sh                  the packages of .corpus-cache
#   tools/abstrcheck.sh FILE.abstr...    these files
#
# Needs the reference gleam (`$GLEAM_BIN`, reference/bin/gleam or the PATH),
# escript and nim; fetch packages first with `nim r tools/corpus.nim fetch
# stdlib ...`. A package is compiled once its dependencies are (several
# rounds); one that never compiles is listed and skipped. Builds land in
# build/abstrcheck.
#
# `gleam compile-package` writes the `.abstr` files and then asks Erlang to
# compile them, which fails on an OTP older than 27: the files are there all
# the same, so that failure is ignored.
set -uo pipefail
cd "$(dirname "$0")/.."
out=build/abstrcheck
mkdir -p "$out"
gleam="${GLEAM_BIN:-}"
if [ -z "$gleam" ]; then
  if [ -x reference/bin/gleam ]; then gleam=reference/bin/gleam; else gleam=gleam; fi
fi

nim c --hints:off --verbosity:0 -d:release -o:"$out/erldump" tools/erldump.nim || exit 1

if [ $# -gt 0 ]; then
  files=("$@")
else
  rm -rf "$out/text" "$out/forms"
  mkdir -p "$out/text" "$out/forms"
  pending=()
  for dir in .corpus-cache/*/; do
    [ -f "$dir/gleam.toml" ] && pending+=("${dir%/}")
  done
  compiled=0
  while [ ${#pending[@]} -gt 0 ]; do
    next=()
    for dir in "${pending[@]}"; do
      name=$(sed -n 's/^name *= *"\(.*\)"/\1/p' "$dir/gleam.toml" | head -1)
      if "$gleam" compile-package --target erlang --package "$dir" --out "$out/text/$name" \
          --lib "$out/text" --no-beam --no-dev > "$out/$name.log" 2>&1; then
        "$gleam" compile-package --target erlang --package "$dir" --out "$out/forms/$name" \
          --lib "$out/text" --no-dev > /dev/null 2>&1 || true
        compiled=$((compiled + 1))
      else
        rm -rf "$out/text/$name"
        next+=("$dir")
      fi
    done
    [ ${#next[@]} -eq ${#pending[@]} ] && break
    pending=("${next[@]}")
  done
  if [ ${#pending[@]} -gt 0 ] && [ ${#next[@]} -gt 0 ]; then
    for dir in "${next[@]}"; do echo "skipped: $dir does not compile alone (see $out/*.log)"; done
  fi
  echo "packages compiled by the reference gleam: $compiled"
  mapfile -t files < <(ls "$out"/forms/*/_gleam_artefacts/*.abstr 2>/dev/null)
fi
if [ ${#files[@]} -eq 0 ]; then
  echo "ERROR no .abstr file: is the corpus fetched, and does $gleam run?"
  exit 1
fi

escript tools/abstr2calls.escript "$out/calls.txt" "$out/expected.txt" "${files[@]}" || exit 1
"$out/erldump" binary "$out/calls.txt" "$out/nim.txt" > /dev/null || exit 1
if cmp -s "$out/expected.txt" "$out/nim.txt"; then
  bytes=$(cat "${files[@]}" | wc -c)
  echo "ok: ${#files[@]} .abstr files, $bytes bytes, rebuilt identical by the Nim builder"
else
  echo "DIFFERENT"
  diff <(cut -c1-200 "$out/expected.txt") <(cut -c1-200 "$out/nim.txt") | head -20
  exit 1
fi
