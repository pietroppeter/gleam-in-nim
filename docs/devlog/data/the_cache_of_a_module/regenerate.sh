#!/bin/sh
# Regenerates the data of the post "The cache of a module": the output of the
# differential check of the .cache files. Needs cargo (nightly), the crates of
# the reference lock file, the reference gleam and the corpus; see
# tools/metadatacheck.nim.
set -e
cd "$(dirname "$0")/../../../.."
nim r -d:release --hints:off tools/metadatacheck.nim | grep -v "^skipped" \
  > docs/devlog/data/the_cache_of_a_module/metadatacheck.out.txt
