What the reference type checker (Gleam v1.19.2, through `tests/differential/analyse`) makes of
the sources of upstream's type checker tests. Made by `tools/infercheck.sh golden`; do not edit.

- `statements.txt`: the sources of `assert_infer!` and `assert_error!`, one escaped source per
  line. `statements.expected`: for each, `ok` with the type of the last statement and the typed
  statements, or `error` with the errors.
- `modules.txt`: the sources of `assert_module_infer!`, `assert_module_error!`,
  `assert_warning!` and `assert_no_warnings!` that need no other module. `modules.expected`:
  the values and types of each module's interface, its errors and its warnings.

Both outputs went through `tools/debugsort.nim`, which sorts what Rust prints in hash order.
The port's type checker is compared with these files once it can type a module.
