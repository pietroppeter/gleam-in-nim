//# sourceMappingURL=mod.mjs.map
import { makeError } from "../gleam.mjs";

const FILEPATH = "src/my/mod.gleam";

export function main() {
  let x = true;
  if (!x) {
    throw makeError(
      "assert",
      FILEPATH,
      "my/mod",
      4,
      "main",
      "Assertion failed.",
      {
        kind: "expression",
        expression: { kind: "expression", value: false, start: 41, end: 42 },
        start: 34,
        end: 42,
        expression_start: 41
      }
    )
  }
  return undefined;
}
