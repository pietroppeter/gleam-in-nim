#!/usr/bin/env bash
# The differential test of writing ZIP archives (the archive of an escript):
# the same specs (files of the repository and of the corpus, a big text, an
# empty file, random bytes, names in UTF-8) written by zip 8.6 over flate2 and
# zlib-rs (src/main.rs) and by src/gleam_in_nim/zip_writer.nim (driver.nim),
# compared byte for byte.
#
#   tests/differential/zip/run.sh [OUT.json]
set -euo pipefail
out="${1:+$(realpath -m "$1")}"
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap '[[ -n "${KEEP:-}" ]] || rm -rf "$work"' EXIT; [[ -n "${KEEP:-}" ]] && echo "work: $work"
cargo build --quiet --release --offline 2> "$work/cargo.log" || { cat "$work/cargo.log"; exit 1; }
nim c --hints:off --warnings:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
mkdir -p "$work/specs" "$work/files"
python3 -I - "$work/specs" "$work/files" "$root" <<'PY'
import glob, os, random, sys
specs, files, root = sys.argv[1], sys.argv[2], sys.argv[3]
rng = random.Random(3)
sources = []
for ext in ("gleam", "erl", "mjs", "beam", "app", "nim"):
    sources += sorted(glob.glob(os.path.join(root, "**", "*." + ext), recursive=True))
sources = [s for s in sources if "/.git/" not in s and "/target/" not in s and "/build/" not in s]
big = os.path.join(files, "big.txt")
with open(big, "w") as f:
    for i in range(30000): f.write("line %d of a file bigger than one write\n" % i)
noise = os.path.join(files, "noise.bin")
with open(noise, "wb") as f: f.write(bytes(rng.randrange(256) for _ in range(100000)))
empty = os.path.join(files, "empty")
open(empty, "w").close()
extra = [big, noise, empty]
n = 0
for i in range(150):
    picked = rng.sample(sources, min(len(sources), rng.randrange(1, 30)))
    if i % 5 == 0: picked.append(rng.choice(extra))
    lines, seen = [], set()
    for j, s in enumerate(picked):
        name = os.path.basename(s)
        if i % 17 == 0 and j == 0: name = "modulo_é_" + name
        if name in seen: continue
        seen.add(name)
        lines.append("%s\t%s" % (s, name))
    with open(os.path.join(specs, "spec-%03d" % n), "w") as f: f.write("\n".join(lines) + "\n")
    n += 1
for s in extra:
    with open(os.path.join(specs, "spec-%03d" % n), "w") as f: f.write("%s\tonly\n" % s)
    n += 1
# a name twice: zip refuses it
with open(os.path.join(specs, "spec-%03d" % n), "w") as f:
    f.write("%s\ttwice.beam\n%s\ttwice.beam\n" % (big, empty))
PY
specs=("$work"/specs/*)
printf '%s\0' "${specs[@]}" | xargs -0 -n 100 target/release/zip-driver
printf '%s\0' "${specs[@]}" | xargs -0 -n 100 "$work/driver"
same=0; different=0; errors=0
for f in "${specs[@]}"; do
  if cmp -s "$f.rs.out" "$f.nim.out"; then
    same=$((same + 1))
    if head -c 6 "$f.rs.out" | grep -q '^ERROR '; then errors=$((errors + 1)); fi
  else different=$((different + 1)); echo "ERROR $(basename "$f"): different archives"; fi
done
echo "zip: $same of ${#specs[@]} archives identical ($errors of them the same error), $different different"
if [[ -n "$out" ]]; then
  printf '{"specs": %d, "identical": %d, "errors": %d}\n' "${#specs[@]}" "$same" "$errors" > "$out"
fi
[[ $different -eq 0 ]]
