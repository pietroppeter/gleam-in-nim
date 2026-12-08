#!/usr/bin/env bash
# The differential test of writing tar archives: the same specs (files of the
# standard library and of the corpus, given names, files from memory, long
# names, bad names) written by tar 0.4.46 and flate2 over zlib-rs
# (src/main.rs) and by src/gleam_in_nim/tar_builder.nim and gz_encoder.nim
# (driver.nim), plain and gzipped, compared byte for byte.
#
#   tests/differential/tarwrite/run.sh [OUT.json]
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
rng = random.Random(2)
sources = sorted(glob.glob(os.path.join(root, "**", "*.gleam"), recursive=True))
sources += sorted(glob.glob(os.path.join(root, "**", "*.erl"), recursive=True))
sources += sorted(glob.glob(os.path.join(root, "**", "*.mjs"), recursive=True))
sources = [s for s in sources if "/deps/" not in s and "/.git/" not in s]
big = os.path.join(files, "big.txt")
with open(big, "w") as f:
    for i in range(30000): f.write("line %d of a file bigger than one write\n" % i)
sources.append(big)
empty = os.path.join(files, "empty")
open(empty, "w").close()
sources.append(empty)
def spec(name, lines):
    with open(os.path.join(specs, name), "w") as f: f.write("\n".join(lines) + "\n")
n = 0
for gz in (False, True):
    for i in range(60):
        lines = ["gzip"] if gz else []
        for s in rng.sample(sources, min(len(sources), rng.randrange(1, 40))):
            name = os.path.relpath(s, root) if not s.startswith(files) else "src/" + os.path.basename(s)
            if rng.random() < 0.3:
                lines.append("data\tsrc/%s\t%s" % (os.path.basename(s).replace(".gleam", ".erl"), s))
            else:
                lines.append("file\t%s\t%s" % (s, name))
        spec("spec-%03d" % n, lines); n += 1
    # names: long ones (GNU long name entries), with `.` and `//`, bad ones
    s = sources[0]
    for name in ["src/" + "a" * 99, "src/" + "b" * 96, "src/" + "c" * 200 + ".gleam",
                 "src/" + "é" * 60 + ".gleam", "./src/x.gleam", "src//y.gleam", "src/./z.gleam",
                 "src/dir/", "../escape.gleam", "/abs.gleam", "src/../w.gleam", ".", ""]:
        for kind in ("file", "data"):
            lines = ["gzip"] if gz else []
            lines.append("%s\t%s\t%s" % (kind, s, name) if kind == "file" else "data\t%s\t%s" % (name, s))
            spec("spec-%03d" % n, lines); n += 1
    # a directory and a symbolic link
    d = os.path.join(files, "dir"); os.makedirs(d, exist_ok=True)
    link = os.path.join(files, "link")
    if not os.path.lexists(link): os.symlink("big.txt", link)
    spec("spec-%03d" % n, (["gzip"] if gz else []) + ["file\t%s\tsrc/dir" % d, "file\t%s\tsrc/link" % link]); n += 1
PY
specs=("$work"/specs/*)
printf '%s\0' "${specs[@]}" | xargs -0 -n 100 target/release/tarwrite-driver
printf '%s\0' "${specs[@]}" | xargs -0 -n 100 "$work/driver"
same=0; different=0; errors=0
for f in "${specs[@]}"; do
  if cmp -s "$f.rs.out" "$f.nim.out"; then
    same=$((same + 1))
    if head -c 6 "$f.rs.out" | grep -q '^ERROR '; then errors=$((errors + 1)); fi
  else
    different=$((different + 1)); echo "ERROR $(basename "$f"): different archives"
  fi
done
echo "tarwrite: $same of ${#specs[@]} archives identical ($errors of them the same error), $different different"
if [[ -n "$out" ]]; then
  printf '{"specs": %d, "identical": %d, "errors": %d}\n' "${#specs[@]}" "$same" "$errors" > "$out"
fi
[[ $different -eq 0 ]]
