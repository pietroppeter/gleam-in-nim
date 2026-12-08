pub fn main() {
  echo power(2, 52)
  echo power(2, 53) + 1
  echo power(2, 64)
  echo factorial(25)
  echo 7 / 0
  echo 7 % 0
  echo -7 / 2
  echo -7 % 2
  echo 1.0 /. 0.0
  echo 0.1 +. 0.2
}

fn power(base: Int, exponent: Int) -> Int {
  case exponent {
    0 -> 1
    _ -> base * power(base, exponent - 1)
  }
}

fn factorial(n: Int) -> Int {
  case n <= 1 {
    True -> 1
    False -> n * factorial(n - 1)
  }
}
