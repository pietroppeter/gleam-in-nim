pub fn main() {
  let word = "ciao 🌍"
  echo word
  echo <<word:utf8>>
  echo <<1, 2, 3:size(4)>>
  echo <<300:16, -1:8>>
  echo #(word, 1, 2.5, True, Nil)
  echo first_byte(<<200, 1>>)
  echo [1, 2, 3] == [1, 2, 3]
  echo #(1, "a") == #(1, "b")
}

fn first_byte(bits: BitArray) -> Result(Int, Nil) {
  case bits {
    <<byte, _:bits>> -> Ok(byte)
    _ -> Error(Nil)
  }
}
