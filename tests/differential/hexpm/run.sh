#!/usr/bin/env bash
# The differential test of reading Hex's registry: every record fetch.sh
# downloaded, parsed by the hexpm crate (src/main.rs) and by the port
# (driver.nim), compared byte for byte. Then the same records with bytes
# changed at random (seed SEED), to compare how both fail.
#
#   tests/differential/hexpm/run.sh [SEED] [OUT.json]
#
# With OUT.json, also writes the counts there (the data of the post).
set -euo pipefail
seed="${1:-1}"
out="${2:+$(realpath -m "$2")}"
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
[[ -d cache/packages ]] || ./fetch.sh > /dev/null
RUSTC_BOOTSTRAP=1 RUSTFLAGS="--cap-lints warn" cargo build --quiet --release
nim c --hints:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
sed -n '/HEXPM_PUBLIC_KEY/,/END PUBLIC KEY/p' "$root/reference/gleam/compiler-core/src/hex.rs" |
  sed 's/^.*b"//; s/";$//' > "$work/key.pem"
ls -d "$PWD"/cache/packages/* > "$work/paths.txt"
# Two sets of broken records. "broken": bytes of the gzip file changed. "resigned":
# bytes of the protobuf payload changed, then signed again with a key made here,
# which both drivers are given, so that the payload is decoded.
openssl genrsa -out "$work/test.key" 2048 2> /dev/null
openssl rsa -in "$work/test.key" -pubout -out "$work/test.pem" 2> /dev/null
python3 - "$seed" "$work" <<'PY'
import gzip, random, subprocess, sys
r = random.Random(int(sys.argv[1]))
work = sys.argv[2]

def varint(n):
    out = bytearray()
    while True:
        out.append((n & 0x7f) | (0x80 if n > 0x7f else 0))
        n >>= 7
        if not n: return bytes(out)

def read_varint(data, i):
    n = shift = 0
    while True:
        b = data[i]; i += 1
        n |= (b & 0x7f) << shift; shift += 7
        if not b & 0x80: return n, i

def payload(signed):
    assert signed[0] == 0x0a
    n, i = read_varint(signed, 1)
    return signed[i:i + n]

broken = open(f"{work}/broken.txt", "w")
resigned = open(f"{work}/resigned.txt", "w")
for i, path in enumerate(open(f"{work}/paths.txt").read().split()):
    raw = open(path, "rb").read()
    data = bytearray(raw)
    for _ in range(r.choice([1, 1, 2, 8])):
        data[r.randrange(len(data))] = r.randrange(256)
    open(f"{work}/broken-{i}", "wb").write(data)
    broken.write(f"{work}/broken-{i}\n")
    body = bytearray(payload(gzip.decompress(raw)))
    for _ in range(r.choice([1, 1, 2, 4])):
        body[r.randrange(len(body))] = r.randrange(256)
    open(f"{work}/payload", "wb").write(body)
    signature = subprocess.run(["openssl", "dgst", "-sha512", "-sign", f"{work}/test.key", f"{work}/payload"],
                               check=True, capture_output=True).stdout
    signed = b"\x0a" + varint(len(body)) + bytes(body) + b"\x12" + varint(len(signature)) + signature
    open(f"{work}/resigned-{i}", "wb").write(gzip.compress(signed))
    resigned.write(f"{work}/resigned-{i}\n")
PY
target/release/hexpm-driver "$work/key.pem" < "$work/paths.txt" > "$work/rust.txt"
"$work/driver" "$work/key.pem" < "$work/paths.txt" > "$work/nim.txt"
target/release/hexpm-driver "$work/key.pem" < "$work/broken.txt" > "$work/rust-broken.txt"
"$work/driver" "$work/key.pem" < "$work/broken.txt" > "$work/nim-broken.txt"
target/release/hexpm-driver "$work/test.pem" < "$work/resigned.txt" > "$work/rust-resigned.txt"
"$work/driver" "$work/test.pem" < "$work/resigned.txt" > "$work/nim-resigned.txt"
records=$(wc -l < "$work/paths.txt")
releases=$(grep -c '^release' "$work/rust.txt" || true)
status=0
for kind in "" "-broken" "-resigned"; do
  if cmp -s "$work/rust$kind.txt" "$work/nim$kind.txt"; then
    echo "hexpm$kind: $records records: identical"
  else
    echo "ERROR hexpm$kind: the outputs differ; first difference:"
    diff "$work/rust$kind.txt" "$work/nim$kind.txt" | head -10 || true
    status=1
  fi
done
for kind in broken resigned; do
  echo "hexpm-$kind answers:$(grep -aE '^(package|error|panic)' "$work/rust-$kind.txt" | cut -d' ' -f1-2 | sed 's/^package .*/package/' | sort | uniq -c | tr -s ' ' | tr '\n' ';')"
done
echo "hexpm: $records records, $releases releases"
if [[ -n "$out" ]]; then
  python3 - "$work" "$out" "$records" "$releases" "$status" "$seed" <<'PY'
import collections, json, sys
work, out, records, releases, status, seed = sys.argv[1:]
data = {"seed": int(seed), "records": int(records), "releases": int(releases), "identical": status == "0", "broken": {}}
for kind in ["broken", "resigned"]:
    counts = collections.Counter()
    for line in open(f"{work}/rust-{kind}.txt", errors="replace"):
        if line.startswith("package "): counts["parsed"] += 1
        elif line.startswith("error "): counts[line.split()[1]] += 1
        elif line.startswith("panic"): counts["panic"] += 1
    data["broken"][kind] = dict(counts)
dependencies = sum(1 for line in open(f"{work}/rust.txt") if line.startswith("  dependency"))
data["dependencies"] = dependencies
json.dump(data, open(out, "w"), indent=2)
PY
fi
exit $status
