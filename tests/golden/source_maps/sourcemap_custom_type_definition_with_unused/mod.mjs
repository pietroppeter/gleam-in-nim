//# sourceMappingURL=mod.mjs.map
import { CustomType as $CustomType } from "../gleam.mjs";

/**
 * Wibble
 */
export class Wibble extends $CustomType {}
export const Wibble$Wibble$const = new Wibble();
export const Wibble$Wibble = () => Wibble$Wibble$const;
export const Wibble$isWibble = (value) => value instanceof Wibble;

export class Wobble extends $CustomType {
  constructor($0) {
    super();
    this[0] = $0;
  }
}
export const Wobble$Wobble = ($0) => new Wobble($0);
export const Wobble$isWobble = (value) => value instanceof Wobble;
export const Wobble$Wobble$0 = (value) => value[0];
