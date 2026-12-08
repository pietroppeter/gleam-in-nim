#!/usr/bin/env bash
# Downloads what the differential test of the registry reads, into cache/ (not
# committed): the list of every package on repo.hex.pm (`/versions`), and the
# registry record (`/packages/NAME`) of COUNT packages picked from it with a
# fixed seed, plus a few that Gleam projects use every day.
#
#   tests/differential/hexpm/fetch.sh [COUNT]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
count="${1:-1500}"
mkdir -p cache/packages
[[ -s cache/versions ]] || curl -sSf -A "gleam-in-nim differential test" -o cache/versions https://repo.hex.pm/versions
python3 - "$count" <<'PY' > cache/names.txt
import gzip, random, sys
# The names, without decoding the signed protobuf: each package record in the
# payload starts with its name as field 1 (tag 0x0a). Good enough to pick names.
data = gzip.decompress(open("cache/versions", "rb").read())
names, i = set(), 0
while True:
    i = data.find(b"\x0a", i)
    if i < 0 or i + 2 >= len(data): break
    n = data[i + 1]
    word = data[i + 2:i + 2 + n]
    if 1 < n < 60 and all(c in b"abcdefghijklmnopqrstuvwxyz0123456789_" for c in word) and word[:1].isalpha():
        names.add(word.decode())
    i += 1
picked = sorted(random.Random(1).sample(sorted(names), min(int(sys.argv[1]), len(names))))
for name in ["gleam_stdlib", "gleam_otp", "gleam_erlang", "gleam_json", "lustre", "wisp", "mist", "phoenix", "plug", "ecto"]:
    if name not in picked: picked.append(name)
print("\n".join(picked))
PY
while read -r name; do
  [[ -e "cache/packages/$name" ]] && continue
  curl -sS -A "gleam-in-nim differential test" -o "cache/packages/$name" -w "%{http_code}" "https://repo.hex.pm/packages/$name" | grep -q 200 || rm -f "cache/packages/$name"
done < cache/names.txt
echo "fetched: $(ls cache/packages | wc -l) package records"
