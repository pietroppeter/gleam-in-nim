
fn add_3_to_result(i, f) {
    f(i) + 3
}

pub fn go(x) {
  use a <- add_3_to_result(1)
  a + 2
}
