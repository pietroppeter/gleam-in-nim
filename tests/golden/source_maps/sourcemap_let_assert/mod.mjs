//# sourceMappingURL=mod.mjs.map
import { Ok, makeError } from "../gleam.mjs";

const FILEPATH = "src/my/mod.gleam";

export function unwrap_or_panic(result) {
  let value;
  if (result instanceof Ok) {
    value = result[0];
  } else {
    throw makeError(
      "let_assert",
      FILEPATH,
      "my/mod",
      3,
      "unwrap_or_panic",
      "Pattern match failed, no pattern matched the value.",
      { value: result, start: 38, end: 67, pattern_start: 49, pattern_end: 58 }
    )
  }
  return value;
}
