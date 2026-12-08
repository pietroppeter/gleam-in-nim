//// A module for `warnings.gleam` to import.

@deprecated("Use new instead")
pub fn old() -> Int {
  1
}

pub type Pet {
  Cat(name: String)
  Dog(name: String, age: Int)
}

pub const zero = 0
