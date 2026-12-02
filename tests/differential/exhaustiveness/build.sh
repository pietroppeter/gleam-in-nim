#!/usr/bin/env bash
# Builds the exhaustiveness oracle: target/release/exhaustiveness-driver.
#
# It is built against a copy of the pinned checkout, in
# build/exhaustiveness-oracle, with one file added and three lines changed:
#
# - patch/oracle.rs becomes compiler-core/src/exhaustiveness/oracle.rs, and
#   exhaustiveness.rs declares it (`pub mod oracle;`);
# - type_/expression.rs calls it right after compiling a `let` and a `case`
#   (and clones the subject type of a `let`, which it needs afterwards).
#
# Nothing the compiler computes changes: the recorder only reads.
#
# Needs cargo and the pinned source (bash reference/fetch.sh, or $GLEAM_REF).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
root="../../.."
source="${GLEAM_REF:-$root/reference/gleam}"
copy="$root/build/exhaustiveness-oracle/gleam"
if [ ! -d "$source/compiler-core" ]; then
  echo "ERROR no pinned source: run bash reference/fetch.sh or set GLEAM_REF" >&2
  exit 1
fi
if [ ! -f "$copy/.patched" ]; then
  rm -rf "$copy"
  mkdir -p "$(dirname "$copy")"
  cp -r "$source" "$copy"
  rm -rf "$copy/.git" "$copy/target"
  python3 - "$copy/compiler-core/src" <<'PY'
import sys
src = sys.argv[1]

def patch(path, old, new):
    text = open(path).read()
    assert text.count(old) == 1, f"{path}: expected one {old!r}"
    open(path, "w").write(text.replace(old, new))

patch(f"{src}/exhaustiveness.rs", "pub mod printer;\n", "pub mod oracle;\npub mod printer;\n")
expression = f"{src}/type_/expression.rs"
patch(expression,
    "let mut case = exhaustiveness::CaseToCompile::new(&[subject]);\n",
    "let mut case = exhaustiveness::CaseToCompile::new(&[subject.clone()]);\n")
patch(expression,
    "        let output = case.compile(self.environment);\n",
    "        let output = case.compile(self.environment);\n"
    "        exhaustiveness::oracle::record_let(self.environment, &subject, pattern, &output);\n")
patch(expression,
    "        let result = case.compile(self.environment);\n",
    "        let result = case.compile(self.environment);\n"
    "        exhaustiveness::oracle::record_case(self.environment, subject_types, clauses, &result);\n")
PY
  touch "$copy/.patched"
fi
cp patch/oracle.rs "$copy/compiler-core/src/exhaustiveness/oracle.rs"
cargo build --quiet --release
