import { CustomType as $CustomType, divideInt } from "./gleam.mjs";

class On extends $CustomType {}
const Light$On$const = new On();

class Off extends $CustomType {}
const Light$Off$const = new Off();

class Pair extends $CustomType {
  constructor($0, $1) {
    super();
    this[0] = $0;
    this[1] = $1;
  }
}

function lit(light) {
  if (light instanceof On) {
    return 1;
  } else {
    return 0;
  }
}

function count(pair) {
  if (pair[0] instanceof On) {
    if (pair[1] instanceof On) {
      return 2;
    } else {
      return 1;
    }
  } else {
    let other = pair[1];
    return lit(other);
  }
}

function word(n) {
  if (n === 0) {
    return "dark";
  } else if (n === 1) {
    return "dim";
  } else {
    return "bright";
  }
}

function share(lamps, rooms) {
  let lamps$1 = lamps * 100;
  let lamps$2 = divideInt(lamps$1, rooms);
  let _block;
  if (lamps$2 === 0) {
    _block = 1;
  } else {
    let other = lamps$2;
    _block = other + 1;
  }
  let rounded = _block;
  return globalThis.Math.trunc(rounded / 2);
}

export function dim(lamps) {
  return (lamps < 2) === (share(lamps, 2) > 0);
}

export function main() {
  let pair = new Pair(Light$On$const, Light$Off$const);
  let n = count(pair) + share(3, 2);
  return word(n);
}
