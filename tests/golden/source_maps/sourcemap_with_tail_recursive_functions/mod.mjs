//# sourceMappingURL=mod.mjs.map
import { Empty as $Empty } from "../gleam.mjs";

export function wibble(loop$lon, loop$acc) {
  while (true) {
    let lon = loop$lon;
    let acc = loop$acc;
    if (lon instanceof $Empty) {
      return 0;
    } else {
      let n = lon.head;
      let rest = lon.tail;
      loop$lon = rest;
      loop$acc = acc + n;
    }
  }
}
