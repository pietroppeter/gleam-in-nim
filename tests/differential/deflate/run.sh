#!/usr/bin/env bash
# The differential test of compressing: the same files gzipped by flate2 1.1.9
# over zlib-rs 0.6.7 (src/main.rs) and by src/gleam_in_nim/gz_encoder.nim
# (driver.nim), cut into the same writes, compared byte for byte. The files: every source of the
# standard library and of the corpus when fetched, the tarballs of the tar
# test, and made-up ones (empty, one byte, runs, random, text over 64 KiB),
# also as tar archives of many files like the ones `gleam publish` makes.
#
#   tests/differential/deflate/run.sh [OUT.json]
set -euo pipefail
out="${1:+$(realpath -m "$1")}"
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cargo build --quiet --release --offline 2> "$work/cargo.log" || { cat "$work/cargo.log"; exit 1; }
nim c --hints:off --warnings:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
mkdir -p "$work/in"
python3 -I - "$work/in" "$root" <<'PY'
import os, random, sys, tarfile, io, glob
out, root = sys.argv[1], sys.argv[2]
rng = random.Random(1)
def put(name, data):
    with open(os.path.join(out, name), "wb") as f: f.write(data)
put("empty", b"")
put("one", b"a")
put("run-a", b"a" * 100000)
put("run-ab", b"ab" * 70000)
put("random-small", bytes(rng.randrange(256) for _ in range(1000)))
put("random-large", bytes(rng.randrange(256) for _ in range(300000)))
put("random-letters", bytes(rng.choice(b"abcdefgh \n") for _ in range(200000)))
put("random-letters.cut", bytes(rng.choice(b"abcdefgh \n") for _ in range(400000)))
put("run-a.cut", b"a" * 300000)
sources = sorted(glob.glob(os.path.join(root, "**", "*.gleam"), recursive=True))
sources += sorted(glob.glob(os.path.join(root, "src", "**", "*.nim"), recursive=True))
sources = [s for s in sources if "/build/" not in s and "/deps/" not in s]
for i, s in enumerate(sources):
    with open(s, "rb") as f: put("src-%05d" % i, f.read())
# tar archives of many sources, as publish makes contents.tar
for n in range(40):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as t:
        for s in rng.sample(sources, min(len(sources), rng.randrange(1, 60))):
            t.add(s, arcname=os.path.relpath(s, root))
    put("tar-%02d.tar" % n, buf.getvalue())
    if n % 4 == 0: put("tar-%02d.cut" % n, buf.getvalue())
for t in sorted(glob.glob(os.path.join(root, "tests", "differential", "tar", "cache", "tarballs", "*")))[:50]:
    with open(t, "rb") as f: put("hex-" + os.path.basename(t) + ".tar", f.read())
PY
files=("$work"/in/*)
printf '%s\0' "${files[@]}" | xargs -0 -n 200 target/release/deflate-driver
printf '%s\0' "${files[@]}" | xargs -0 -n 200 "$work/driver"
same=0; different=0; bytes=0
for f in "${files[@]}"; do
  if cmp -s "$f.rs.gz" "$f.nim.gz"; then same=$((same + 1)); else
    different=$((different + 1)); echo "ERROR $(basename "$f"): different gzip"; fi
  bytes=$((bytes + $(stat -c %s "$f")))
done
echo "deflate: $same of ${#files[@]} files gzipped identically ($bytes bytes in), $different different"
if [[ -n "$out" ]]; then
  printf '{"files": %d, "identical": %d, "bytes": %d}\n' "${#files[@]}" "$same" "$bytes" > "$out"
fi
[[ $different -eq 0 ]]
