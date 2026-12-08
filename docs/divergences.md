Every place where the Nim port knowingly behaves differently from Gleam at the pin, with the
reason ([decision 0003](#0003-the-pinned-compiler-and-its-tests-are-the-specification)). Anything not listed here must be identical.

- **An unprintable character in a version requirement.** When a requirement holds a character
  the version lexer does not know, the error shows it the way Rust's `{:?}` does. Rust escapes
  every character Unicode calls non-printable (`\u{200b}`); the port escapes only the control
  characters and prints the others as they are. Tables for the full rule are not worth their
  size for an error message about a character nobody types. (`hexpm/version/parser.nim`,
  `debugEscape`.)

- **`0.0` and `-0.0` in one `case`.** Upstream's case compiler keeps its choices in a
  `HashMap` keyed by the check; a float check hashes the float's bits but compares the floats,
  so `0.0` and `-0.0` are equal with different hashes. Whether `-0.0` finds the choice made for
  `0.0` then depends on the random seed of the map: in 2 runs out of 300 the reference merges
  them and reports the `-0.0` clause as unreachable, in the others it keeps them apart. The port
  always keeps them apart, the reference's usual answer. (`exhaustiveness.nim`,
  `BranchSplitter`; the post *Every case, covered*.)

- **Which variable an alternative pattern misses.** When an alternative pattern of a clause
  (`a as b | _`) binds fewer variables than the first one, the error names one of the missing
  ones. Upstream takes the first of a `HashSet`, so the name changes from run to run when more
  than one is missing (`a` in about half the runs, `b` in the other half). The port takes the
  first of a Nim `HashSet`, which is always the same. (`typ/pattern.nim`,
  `inferAlternativeMultiPattern`; the post *Typing a case*.)
