import { CustomType as $CustomType } from "./gleam.mjs";

class Circle extends $CustomType {
  constructor($0) {
    super();
    this[0] = $0;
  }
}

class Rectangle extends $CustomType {
  constructor($0, $1) {
    super();
    this[0] = $0;
    this[1] = $1;
  }
}

function area(shape) {
  if (shape instanceof Circle) {
    let r = shape[0];
    return 3 * r * r;
  } else {
    let w = shape[0];
    let h = shape[1];
    return w * h;
  }
}

export function main() {
  let total = area(new Circle(2)) + area(new Rectangle(3, 4));
  return total;
}
