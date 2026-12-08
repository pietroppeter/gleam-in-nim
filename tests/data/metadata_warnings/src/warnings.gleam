//// One module that makes the reference compiler warn in many ways, so that
//// its `.cache` file keeps many kinds of `Warning` (tools/metadatacheck.nim).

import other.{type Pet, Cat, Dog, zero}
import other as again

pub fn unused_variable() -> Int {
  let x = 1
  2
}

pub fn a_todo() -> Int {
  todo as "later"
}

pub fn unused_literal() -> Int {
  1
  2
}

pub fn double_negations(a: Bool, b: Int) -> #(Bool, Int) {
  #(!!a, - -b)
}

pub fn deprecated() -> Int {
  other.old()
}

pub fn literal_collection() -> Int {
  case [1, 2] {
    [] -> 0
    _ -> 1
  }
}

pub fn literal_value() -> Int {
  case 1 {
    1 -> 1
    _ -> 2
  }
}

pub fn unreachable_pattern(n: Int) -> Int {
  case n {
    _ -> 1
    1 -> 2
  }
}

pub fn after_panic() -> Int {
  panic
  1
}

pub fn redundant_assert() -> Int {
  let assert x = 1
  x
}

pub fn todo_as_function() -> Int {
  todo(1)
}

pub fn pipe_capture(x: Int) -> Int {
  x |> add(_, 1)
}

fn add(a: Int, b: Int) -> Int {
  a + b
}

pub fn assert_bool() -> Nil {
  assert True
}

pub fn comparison(x: Int) -> Bool {
  x == x
}

pub fn record_update(pet: Pet) -> Pet {
  case pet {
    Dog(..) as dog -> Dog(..dog)
    _ -> pet
  }
}

pub fn discarded() -> Nil {
  Ok(1)
  Nil
}

fn unused_private() -> Int {
  1
}

const unused_constant = 1

type Unused {
  Unused
}

pub fn shadowing(zero: Int) -> Int {
  zero
}

pub fn bits() -> BitArray {
  <<256:size(8), "":utf8>>
}
