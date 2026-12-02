//# sourceMappingURL=mod.mjs.map
import { CustomType as $CustomType } from "../gleam.mjs";

/**
 * Wibble
 */
export class Wibble extends $CustomType {}
export const Wibble$Wibble$const = new Wibble();
export const Wibble$Wibble = () => Wibble$Wibble$const;
export const Wibble$isWibble = (value) => value instanceof Wibble;

/**
 * Wobble
 */
export class Wobble extends $CustomType {
  constructor(field) {
    super();
    this.field = field;
  }
}
export const Wibble$Wobble = (field) => new Wobble(field);
export const Wibble$isWobble = (value) => value instanceof Wobble;
export const Wibble$Wobble$field = (value) => value.field;
export const Wibble$Wobble$0 = (value) => value.field;

/**
 * Wabble
 */
export class Wabble extends $CustomType {
  constructor($0) {
    super();
    this[0] = $0;
  }
}
export const Wibble$Wabble = ($0) => new Wabble($0);
export const Wibble$isWabble = (value) => value instanceof Wabble;
export const Wibble$Wabble$0 = (value) => value[0];
