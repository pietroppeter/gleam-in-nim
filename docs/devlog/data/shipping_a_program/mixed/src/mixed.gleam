pub type Json

@external(erlang, "thoas", "encode")
fn encode(value: List(Int)) -> String

@external(erlang, "Elixir.Decimal", "new")
fn decimal(text: String) -> Json

@external(erlang, "Elixir.Decimal", "to_string")
fn decimal_to_string(value: Json) -> String

pub fn main() -> Nil {
  echo encode([1, 2, 3])
  echo decimal_to_string(decimal("1.50"))
  Nil
}
