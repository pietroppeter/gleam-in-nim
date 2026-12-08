
pub type Wibble {
  Wibble(Int, Int)
}

pub fn go(x) {
  case Wibble(1, 2) {
    Wibble(wibble, wobble) -> wibble + wobble
  }
}
