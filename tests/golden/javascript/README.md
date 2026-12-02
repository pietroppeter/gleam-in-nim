What the reference JavaScript code generator (Gleam v1.19.2, through `tests/differential/javascript`)
makes of the typed modules of upstream's tests. Made by `tools/jsgen.sh golden`; do not edit.

- `assert_js.txt`: cases from `assert_js!` and `assert_ts_def!` (the JavaScript generator's own
  tests), one per line: name, source and dependencies, tab separated and escaped as
  `tools/lexdump.nim` does. `assert_js.expected`: for each, the typed module (`{:#?}`), the
  JavaScript and the TypeScript declarations. Only the cases whose output is at most 10,000 bytes,
  and three more: one with `echo`, one with a `case`, one with a recursive function.
- `other_tests.txt` and `.expected`: the same for the modules of `assert_warning!` and
  `assert_no_warnings!` and of the other tests of `compiler-core`, at most 6,000 bytes.

`tests/test_javascript.nim` reads the typed modules back, generates their JavaScript and
TypeScript declarations with the port and compares. `tools/jsgen.sh` does it for every case, and
replays upstream's snapshots.
