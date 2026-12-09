#!/bin/sh
# Differential test of the age format with a passphrase: the age crate
# (src/main.rs, the version gleam v1.19.2 locks) against the port
# (src/gleam_in_nim/age.nim, through driver.nim).
#
# 1. Each side encrypts; the other side decrypts, and so does it.
# 2. The files the crate wrote, and mutants of them (armor, header, payload),
#    are decrypted by both: the answers (plaintext or error kind) must match.
#
#   sh tests/differential/age/run.sh [N]     # N files to encrypt (default 40)
# KEEP=1 keeps the work directory.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
n=${1:-40}
work=$(mktemp -d)
cd "$here"
cargo build --release --offline -q
nim c -d:release --hints:off --path:"$root/src" -o:"$work/nimdrv" driver.nim
rust="$here/target/release/age-driver"
python3 cases.py encrypt "$n" 1 > "$work/enc"
"$rust" < "$work/enc" > "$work/rust.enc"
"$work/nimdrv" < "$work/enc" > "$work/nim.enc"
# Decrypt each other's files (and their own), with a maximum work factor of 10.
paste -d' ' "$work/enc" "$work/rust.enc" | awk '{print "dec 10", $5, $4}' > "$work/dec.rust"
paste -d' ' "$work/enc" "$work/nim.enc" | awk '{print "dec 10", $5, $4}' > "$work/dec.nim"
awk '{print "OK", $3}' "$work/enc" > "$work/expected"
fail=0
for files in rust nim; do
  for side in rust nim; do
    if [ $side = rust ]; then drv=$rust; else drv=$work/nimdrv; fi
    "$drv" < "$work/dec.$files" > "$work/out.$files.$side"
    if cmp -s "$work/out.$files.$side" "$work/expected"; then
      echo "files written by $files, decrypted by $side: $(wc -l < "$work/expected") of $(wc -l < "$work/expected") round trips"
    else
      echo "ERROR files written by $files do not decrypt with $side"; fail=1
    fi
  done
done
# Mutants of the crate's files.
paste -d' ' "$work/enc" "$work/rust.enc" | awk '{print "file 10", $4, $5}' | head -n 25 > "$work/files"
python3 cases.py mutate "$work/files" 2 > "$work/mut"
"$rust" < "$work/mut" > "$work/mut.rust"
"$work/nimdrv" < "$work/mut" > "$work/mut.nim"
total=$(wc -l < "$work/mut")
same=$(paste -d'|' "$work/mut.rust" "$work/mut.nim" | awk -F'|' '$1 == $2' | wc -l)
paste -d'|' "$work/mut" "$work/mut.rust" "$work/mut.nim" | awk -F'|' '$2 != $3 {print "ERROR", substr($1, 1, 60), "rust:", substr($2, 1, 30), "nim:", substr($3, 1, 30)}' | head -n 20
echo "mutants: $same of $total identical ($(awk '{print ($1 == "OK" ? "OK" : $2)}' "$work/mut.rust" | sort | uniq -c | sort -rn | awk '{printf "%s%s %s", (NR > 1 ? ", " : ""), $1, $2}'))"
[ "$same" = "$total" ] || fail=1
if [ "${KEEP:-}" = 1 ]; then echo "kept $work"; else rm -rf "$work"; fi
exit $fail
