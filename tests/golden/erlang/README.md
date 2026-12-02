What the reference Erlang code generator (Gleam v1.19.2, through `tests/differential/erlang`)
makes of the typed modules of upstream's tests. Made by `tools/erlgen.sh golden`; do not edit.

- `assert_erl.txt`: cases from `assert_erl!` (the Erlang generator's own tests, and
  `windows_file_escaping_bug`), one per line:
  name, source and dependencies, tab separated and escaped as `tools/lexdump.nim` does.
  `assert_erl.expected`: for each, the typed module (`{:#?}`), the Erlang source, the binary
  output in hex and the record headers. Only the cases whose output is at most 13,000 bytes,
  and one case with `echo`.
- `other_tests.txt` and `.expected`: the same for the modules of `assert_js!`,
  `assert_ts_def!`, `assert_warning!` and `assert_no_warnings!`, at most 8,000 bytes.

- `snapshots/`: the snapshots of upstream's unit tests of `record_definition` and of the echo
  helpers, copied.

`tests/test_erlang.nim` reads the typed modules back, generates their Erlang with the port and
compares. `tools/erlgen.sh` does it for every case.
