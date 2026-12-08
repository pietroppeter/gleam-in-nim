//# sourceMappingURL=mod.mjs.map
import { Ok, Error } from "../gleam.mjs";

export function go(one, other) {
  if (one instanceof Ok) {
    if (other instanceof Error && one[0] === 1) {
      return 1;
    } else {
      return 2;
    }
  } else if (other instanceof Ok && other[0] === 2) {
    return 3;
  } else {
    return 4;
  }
}
