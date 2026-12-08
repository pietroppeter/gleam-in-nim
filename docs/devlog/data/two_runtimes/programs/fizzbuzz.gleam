pub fn main() {
  count(1, 15)
}

fn count(from: Int, to: Int) -> Nil {
  case from > to {
    True -> Nil
    False -> {
      echo fizzbuzz(from)
      count(from + 1, to)
    }
  }
}

fn fizzbuzz(n: Int) -> String {
  case n % 3, n % 5 {
    0, 0 -> "FizzBuzz"
    0, _ -> "Fizz"
    _, 0 -> "Buzz"
    _, _ -> int_to_string(n)
  }
}

fn int_to_string(n: Int) -> String {
  case n < 10 {
    True -> digit(n)
    False -> int_to_string(n / 10) <> digit(n % 10)
  }
}

fn digit(n: Int) -> String {
  case n {
    0 -> "0"
    1 -> "1"
    2 -> "2"
    3 -> "3"
    4 -> "4"
    5 -> "5"
    6 -> "6"
    7 -> "7"
    8 -> "8"
    _ -> "9"
  }
}
