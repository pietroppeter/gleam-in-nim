#!/bin/sh
# Regenerates projectcheck.txt: `gleamc build` against `gleam build` on every
# project of the corpus, both targets. Needs the corpus and its goldens
# (nim r tools/corpus.nim fetch; nim r tools/golden.nim run) and the metadata
# driver (nim r -d:release tools/metadatacheck.nim, once). About an hour.
set -e
cd "$(dirname "$0")/../../../.."
nim c --hints:off -d:release -o:build/gleamc tools/gleamc.nim
nim r --hints:off -d:release tools/projectcheck.nim | grep -v '^ERROR' \
  > docs/devlog/data/building_a_project/projectcheck.txt
