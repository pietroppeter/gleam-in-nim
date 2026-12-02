#!/usr/bin/env bash
# Regenerates the data of the post "The same calls, in bytes":
#   erlcheck.out.txt    the Nim binary builder against the reference one (needs cargo)
#   abstrcheck.out.txt  the .abstr files of corpus packages, rebuilt (needs the reference
#                       gleam and escript)
#   packages.json       those packages: files and bytes
#   calls.json          how often each builder call is in those files
#   area.out.txt        Erlang reading the bytes the Nim builder wrote for shapes.abstr
#   sizes.json          how big the Rust and the Nim are
# Run from the root of the repository, after `bash reference/fetch.sh` and
# `nim r tools/corpus.nim fetch stdlib erlang otp json time filepath snag justin splitter
# houdini tom jot colour glam prng edit_distance crypto http gleeunit envoy argv`.
set -euo pipefail
here=docs/devlog/data/the_same_calls_in_bytes
tools/erlcheck.sh binary 100000 2026 > "$here/erlcheck.out.txt"
tools/abstrcheck.sh | grep -v '^skipped' > "$here/abstrcheck.out.txt"

# Erlang reads what the Nim builder wrote: the bytes of the replayed shapes script, decoded
# with binary_to_term and printed back as Erlang source, one function of it.
build/abstrcheck/erldump binary tests/golden/erlang_builder/shapes.calls.txt build/abstrcheck/shapes.nim
sed -n 's/^| //p' build/abstrcheck/shapes.nim > build/abstrcheck/shapes.hex
erl -noshell -eval '
  {ok, Hex} = file:read_file("build/abstrcheck/shapes.hex"),
  Bin = binary:decode_hex(string:trim(Hex)),
  Forms = binary_to_term(Bin),
  [io:put_chars(erl_pp:form(F)) || {function, _, area, 1, _} = F <- Forms],
  halt().' > "$here/area.out.txt"

python3 - "$here" <<'PY'
import collections, glob, json, os, sys
here = sys.argv[1]
packages = []
for d in sorted(glob.glob('build/abstrcheck/forms/*/')):
    files = glob.glob(d + '_gleam_artefacts/*.abstr')
    packages.append({"package": os.path.basename(d.rstrip('/')), "files": len(files),
                     "bytes": sum(os.path.getsize(f) for f in files)})
json.dump(packages, open(here + '/packages.json', 'w'), indent=1)

calls = collections.Counter()
for line in open('build/abstrcheck/calls.txt'):
    if not line.startswith('== '):
        calls[line.split('\t')[0].strip()] += 1
del calls['source']
rust = open('reference/gleam/erlang-generation/src/lib.rs').read().split('\n')
trait_start = next(i for i, l in enumerate(rust) if l.startswith('pub trait ErlangBuilder'))
trait_end = next(i for i, l in enumerate(rust) if l.startswith('pub struct ErlangSourceBuilder'))
functions = [l.strip()[3:].split('(')[0].split('<')[0] for l in rust[trait_start:trait_end]
             if l.strip().startswith('fn ')]
functions.remove('into_output')
json.dump({"used": dict(calls.most_common()),
           "never": [f for f in functions if f not in calls]},
          open(here + '/calls.json', 'w'), indent=1)

start = next(i for i, l in enumerate(rust) if l.startswith('pub struct ErlangBinaryBuilder'))
part = rust[start:]
nim = open('src/gleam_in_nim/erlang_generation.nim').read().split('\n')
nim_start = next(i for i, l in enumerate(nim) if l.startswith('# --- ErlangBinaryBuilder'))
enum_start = next(i for i, l in enumerate(rust) if l.startswith('enum BinaryBuilderPosition'))
enum_end = next(i for i in range(enum_start, len(rust)) if rust[i] == '}')
json.dump({
    "rust_lines_file": len(rust) - 1,
    "rust_lines_ported": len(part) - 1,
    "position_kinds": sum(1 for l in rust[enum_start:enum_end]
                          if l.startswith('    ') and not l.startswith('     ') and l.strip()[0].isupper()),
    "nim_lines": len(nim) - nim_start - 1,
    "nim_lines_file": len(nim) - 1,
}, open(here + '/sizes.json', 'w'), indent=1)
PY
cat "$here/sizes.json" "$here/erlcheck.out.txt" "$here/abstrcheck.out.txt" "$here/area.out.txt"
