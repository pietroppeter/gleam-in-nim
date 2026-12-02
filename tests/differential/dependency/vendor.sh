#!/usr/bin/env bash
# Makes vendor/pubgrub: the pubgrub crate at the version of Gleam's lock file,
# with one change, so that the solver gives one answer for one input.
#
# Upstream keeps the requirements of a release in a hash map with a random
# seed, and pubgrub keeps some of its own state in hash maps too. The order in
# which a hash map hands out its entries is the order in which the solver
# meets the requirements, and that changes which conflict it reports, and
# sometimes which versions it picks. The same `gleam` on the same project can
# print two different answers. Here:
#
#   - pubgrub's Map keeps the order of insertion (indexmap, which the
#     crate already depends on);
#   - the dependencies of a release are taken in the order of their names.
#
# Nothing else is touched. The port makes the same two choices, so the two can
# be compared byte for byte. vendor/ is not committed (the crate is MPL-2.0).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
[[ -f Cargo.lock ]] || cp ../../../reference/gleam/Cargo.lock Cargo.lock
registry="${CARGO_HOME:-$HOME/.cargo}/registry/src"
ls -d "$registry"/*/pubgrub-0.3.0 > /dev/null 2>&1 || cargo fetch --quiet --manifest-path ../../../reference/gleam/Cargo.toml
crate="$(ls -d "$registry"/*/pubgrub-0.3.0 | head -1)"
rm -rf vendor/pubgrub
mkdir -p vendor
cp -r "$crate" vendor/pubgrub
cd vendor/pubgrub
python3 - <<'PY'
import re
def edit(path, pairs):
    text = open(path).read()
    for old, new in pairs:
        assert text.count(old) >= 1, (path, old)
        text = text.replace(old, new)
    open(path, "w").write(text)

edit("src/type_aliases.rs", [
    ("pub type Map<K, V> = rustc_hash::FxHashMap<K, V>;",
     "pub type Map<K, V> = indexmap::IndexMap<K, V, rustc_hash::FxBuildHasher>;"),
])
# Removing from an insertion-ordered map: keep the order of what is left.
edit("src/internal/small_map.rs", [
    ("out = data.remove(key);", "out = data.shift_remove(key);"),
    ("map.remove(key).unwrap();", "map.shift_remove(key).unwrap();"),
    ("Map(std::collections::hash_map::Iter<'a, K, V>),", "Map(indexmap::map::Iter<'a, K, V>),"),
])
edit("src/internal/core.rs", [
    ("Arc::into_inner(precomputed.remove(&incompat).unwrap()).unwrap()",
     "Arc::into_inner(precomputed.shift_remove(&incompat).unwrap()).unwrap()"),
    ("""        // Create incompatibilities and allocate them in the store.
        let new_incompats_id_range =""",
     """        // The dependencies in the order of their names (the differential test's one change).
        let mut deps: Vec<(DP::P, DP::VS)> = deps.into_iter().collect();
        deps.sort_by_key(|(dep_p, _)| dep_p.to_string());
        // Create incompatibilities and allocate them in the store.
        let new_incompats_id_range ="""),
])
PY
echo "vendor/pubgrub: pubgrub 0.3.0 with ordered maps"
