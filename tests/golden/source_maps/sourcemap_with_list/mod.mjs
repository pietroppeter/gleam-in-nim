//# sourceMappingURL=mod.mjs.map
import { List$Empty$const as $List$Empty$const, prepend as listPrepend } from "../gleam.mjs";

export function go(x) {
  return listPrepend(1, listPrepend(2, listPrepend(3, $List$Empty$const)));
}
