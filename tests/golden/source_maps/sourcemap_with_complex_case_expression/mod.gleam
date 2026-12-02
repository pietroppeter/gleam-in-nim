
pub fn go(one, other) {
  case one, other {
    Ok(1), Error(_) -> 1
    Ok(_), _ -> 2
    Error(_), Ok(2) -> 3
    _, _ -> 4
  }
}
