#!/bin/sh
# Regenerates the numbers of the post. projectcheck.before.txt is the run of
# the post building-a-project (docs/devlog/data/building_a_project/); this
# script makes the other two with the current port. Needs the corpus, its
# goldens and the metadata driver (see tools/projectcheck.nim). About an hour.
set -e
cd "$(dirname "$0")/../../../.."
nim c --hints:off -d:release -o:build/gleamc tools/gleamc.nim
d=docs/devlog/data/sharing_interfaces
nim r --hints:off -d:release tools/projectcheck.nim | grep -v '^ERROR' > $d/projectcheck.after.txt
# The middle line is a build of the port before this change (git checkout of the parent).
nim r --hints:off -d:release tools/speed.nim --runs:5 reference="$(command -v gleam)" \
  copying="${GLEAMC_BEFORE:?set GLEAMC_BEFORE to a gleamc built before the change}" \
  sharing="$PWD/build/gleamc" | tail -3 > $d/stdlib.txt
