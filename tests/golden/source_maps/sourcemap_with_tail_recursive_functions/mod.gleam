
pub fn wibble(lon, acc) {
  case lon {
    [] -> 0
    [n, ..rest] -> wibble(rest, acc + n)
  }
}
