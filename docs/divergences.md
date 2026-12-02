Every place where the Nim port knowingly behaves differently from Gleam at the pin, with the
reason ([decision 0003](#0003-the-pinned-compiler-and-its-tests-are-the-specification)). Anything not listed here must be identical.

- **An unprintable character in a version requirement.** When a requirement holds a character
  the version lexer does not know, the error shows it the way Rust's `{:?}` does. Rust escapes
  every character Unicode calls non-printable (`\u{200b}`); the port escapes only the control
  characters and prints the others as they are. Tables for the full rule are not worth their
  size for an error message about a character nobody types. (`hexpm/version/parser.nim`,
  `debugEscape`.)

- **The order of requirements in the resolver.** Upstream hands the solver the requirements of
  a release, and of the project, in the order of a Rust `HashMap`, which changes from run to
  run; on a few invented package worlds in a hundred, two runs pick other versions or print
  another error. The port takes them in the order of their names, and pubgrub's maps keep
  insertion order: one answer, the one the reference gives with that order. Decision 0012 and
  the post *The resolver changes its mind*. (`pubgrub/internal/core.nim`,
  `addIncompatibilityFromDependencies`.)
