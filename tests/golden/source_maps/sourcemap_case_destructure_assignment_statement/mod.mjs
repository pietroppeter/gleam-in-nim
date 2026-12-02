//# sourceMappingURL=mod.mjs.map
import { CustomType as $CustomType } from "../gleam.mjs";

export class Wibble extends $CustomType {
  constructor($0, $1) {
    super();
    this[0] = $0;
    this[1] = $1;
  }
}
export const Wibble$Wibble = ($0, $1) => new Wibble($0, $1);
export const Wibble$isWibble = (value) => value instanceof Wibble;
export const Wibble$Wibble$0 = (value) => value[0];
export const Wibble$Wibble$1 = (value) => value[1];

export function go(x) {
  let $ = new Wibble(1, 2);
  let wibble = $[0];
  let wobble = $[1];
  return wibble + wobble;
}
