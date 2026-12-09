#!/bin/sh
# repro.sh: the crash of perf-lto. Builds the port with link time optimisation, with and
# without gcc's identical code folding, and compiles a package of one bit array pattern.
# Run from the root of the repository. Before decision 0023, nim.cfg did not pass
# -fno-ipa-icf: to see the crash on a later checkout, remove those two lines of nim.cfg first.
set -e
tmp=$(mktemp -d)
mkdir -p "$tmp/src" "$tmp/lib"
printf 'name = "ba"\nversion = "1.0.0"\n' > "$tmp/gleam.toml"
cat > "$tmp/src/ba.gleam" <<'GLEAM'
pub fn f(x) {
  case x {
    <<a:size(8)>> -> a
    _ -> 0
  }
}
GLEAM
nim c --hints:off -d:release -d:lto --nimcache:build/nc-repro -o:build/gleamc-repro tools/gleamc.nim
if build/gleamc-repro compile-package --target erlang --package "$tmp" --out "$tmp/out" \
    --lib "$tmp/lib" --no-beam; then echo "repro: no crash"; else echo "repro: crash ($?)"; fi
