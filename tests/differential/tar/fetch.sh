#!/usr/bin/env bash
# Downloads the package tarballs that the differential test of unpacking reads,
# into cache/ (not committed), named by their checksum as in Gleam's global
# package cache: the newest release of COUNT packages (pick.nim), plus a few
# that Gleam projects use every day. Needs tests/differential/hexpm/fetch.sh
# first (the registry records).
#
#   tests/differential/tar/fetch.sh [COUNT]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
[[ -d ../hexpm/cache/packages ]] || ../hexpm/fetch.sh > /dev/null
mkdir -p cache/tarballs
nim r --hints:off --warnings:off -d:release pick.nim "${1:-300}" > cache/picked.tsv
while IFS=$'\t' read -r name version checksum; do
  file="cache/tarballs/$checksum.tar"
  [[ -s "$file" ]] && continue
  curl -sSf -A "gleam-in-nim differential test" -o "$file.part" "https://repo.hex.pm/tarballs/$name-$version.tar" || { rm -f "$file.part"; continue; }
  if [[ "$(sha256sum "$file.part" | cut -d' ' -f1)" == "${checksum,,}" ]]; then mv "$file.part" "$file"; else rm -f "$file.part"; fi
done < cache/picked.tsv
echo "fetched: $(ls cache/tarballs | wc -l) tarballs, $(du -sh cache/tarballs | cut -f1)"
