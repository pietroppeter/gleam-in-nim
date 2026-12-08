#!/usr/bin/env bash
# The differential test of unpacking Hex packages: every case of cases.py
# (real tarballs from fetch.sh, broken ones, crafted ones) unpacked by
# gleam-core's `Downloader` (src/main.rs) and by the port's (driver.nim),
# each into the same place in turn. Compared: what `extract_package_from_cache`
# returns or the error `gleam` prints, and the files left on disk (type, mode,
# bytes, mtime, link target).
#
#   tests/differential/tar/run.sh [SEED] [OUT.json]
#
# With OUT.json, also writes the counts there (the data of the post).
set -euo pipefail
seed="${1:-1}"
out="${2:+$(realpath -m "$2")}"
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'chmod -R u+rwx "$work" 2> /dev/null; rm -rf "$work"' EXIT
[[ -d cache/tarballs ]] || ./fetch.sh > /dev/null
RUSTC_BOOTSTRAP=1 RUSTFLAGS="--cap-lints warn -Zcrate-attr=feature(result_option_map_or_default)" \
  cargo build --quiet --release 2> "$work/cargo.log" || { cat "$work/cargo.log"; exit 1; }
nim c --hints:off --warnings:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
cp target/release/tar-driver "$work/rust-driver"
python3 -I cases.py "$seed" "$work" "$PWD/cache/tarballs" > "$work/cases.tsv"
awk -F'\t' -v w="$work/p" '{ printf "%s\t%s/%d\t%s\n", $1, w, NR, $3 }' "$work/cases.tsv" > "$work/input.tsv"

list() {  # the files under each case's project, one line each; an mtime in
  # the hour after $1 (when that side started) is `now`: a header whose mtime
  # field is broken leaves the time the file was written
  python3 -I - "$work/p" "$1" <<'PY'
import hashlib, os, stat, sys
base, start = sys.argv[1], int(sys.argv[2])
when = lambda t: "now" if start <= int(t) <= start + 3600 else int(t)
for case in sorted(os.listdir(base), key=int):
    top = os.path.join(base, case)
    for d, dirs, files in os.walk(top):
        dirs.sort()
        for n in sorted(dirs + files):
            p = os.path.join(d, n); s = os.lstat(p); rel = case + ":" + os.path.relpath(p, top)
            mode = oct(stat.S_IMODE(s.st_mode))
            if stat.S_ISLNK(s.st_mode): print(rel, "link", os.readlink(p), when(s.st_mtime))
            elif stat.S_ISDIR(s.st_mode): print(rel, "dir", mode)
            elif stat.S_ISREG(s.st_mode):
                os.chmod(p, s.st_mode | 0o400)
                print(rel, "file", mode, s.st_size, when(s.st_mtime), hashlib.sha256(open(p, "rb").read()).hexdigest()[:16])
            else: print(rel, "other", mode)
PY
}

# As root, modes do not stop a write; users are not root, so as root the drivers run as nobody.
as=()
if [[ "$(id -u)" == 0 ]] && command -v setpriv > /dev/null; then
  as=(setpriv --reuid=nobody --regid=nogroup --clear-groups --)
  chmod 755 "$work"
fi

run() {  # $1: side; $2: driver
  rm -rf "$work/p" && mkdir -p "$work/p" && chmod 777 "$work/p"
  local start; start="$(date +%s)"
  XDG_CACHE_HOME="$work/xdg" "${as[@]}" "$2" < "$work/input.tsv" > "$work/$1.out"
  chmod -R u+rwx "$work/p"
  list "$start" > "$work/$1.tree"
  chmod -R u+rwx "$work/p"
}
run rust "$work/rust-driver"
run nim "$work/driver"

python3 -I - "$work" "$out" <<'PY'
import collections, json, sys
work, out = sys.argv[1], sys.argv[2]
cases = [l.rstrip("\n").split("\t") for l in open(f"{work}/cases.tsv")]
rust, nim = open(f"{work}/rust.out").read().splitlines(), open(f"{work}/nim.out").read().splitlines()
def trees(side):
    t = collections.defaultdict(list)
    for line in open(f"{work}/{side}.tree"):
        case, rest = line.split(":", 1)
        t[int(case)].append(rest)
    return t
rt, nt = trees("rust"), trees("nim")
counts = collections.Counter()
same = collections.Counter()
outcomes = collections.Counter()
crafted = {}
for i, (checksum, kind, name) in enumerate(cases, 1):
    group = kind.split(":")[0]
    counts[group] += 1
    r, n = rust[i - 1], nim[i - 1]
    outcomes[(group, r.split(" ")[0] + (" " + r.split(" ")[1] if r.startswith("ok") else ""))] += 1
    if group == "crafted":
        title = r.split("\\n")[0].removeprefix("error error: ") if r.startswith("error") else r
        crafted[kind.split(":")[1]] = {"result": title, "files": sum(" file " in l for l in rt[i])}
    if r == n and rt[i] == nt[i]:
        same[group] += 1
    else:
        print(f"ERROR case {i} {kind} {name}")
        if r != n: print("  rust:", r[:400]); print("  nim: ", n[:400])
        if rt[i] != nt[i]:
            for line in sorted(set(rt[i]) ^ set(nt[i]))[:6]:
                print("  ", "rust" if line in rt[i] else "nim ", line.rstrip())
for group in counts:
    print(f"{group}: {same[group]} of {counts[group]} identical")
total = sum(counts.values())
print(f"summary: {sum(same.values())} of {total} cases identical")
if out:
    json.dump({"cases": dict(counts), "identical": dict(same),
               "outcomes": {f"{g} {o}": c for (g, o), c in sorted(outcomes.items())},
               "crafted": crafted},
              open(out, "w"), indent=1)
sys.exit(0 if sum(same.values()) == total else 1)
PY
