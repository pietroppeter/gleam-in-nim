pub type Shape {
  Circle(radius: Float)
  Rectangle(width: Float, height: Float)
  Square(side: Float)
}

pub fn main() {
  let shapes = [Circle(1.0), Rectangle(2.0, 3.5), Square(4.0)]
  echo shapes
  echo total_area(shapes, 0.0)
  echo widest(shapes)
}

fn area(shape: Shape) -> Float {
  case shape {
    Circle(radius:) -> 3.14159 *. radius *. radius
    Rectangle(width:, height:) -> width *. height
    Square(side:) -> side *. side
  }
}

fn total_area(shapes: List(Shape), acc: Float) -> Float {
  case shapes {
    [] -> acc
    [first, ..rest] -> total_area(rest, acc +. area(first))
  }
}

fn widest(shapes: List(Shape)) -> Result(Shape, Nil) {
  case shapes {
    [] -> Error(Nil)
    [only] -> Ok(only)
    [first, second, ..rest] ->
      case width(first) >=. width(second) {
        True -> widest([first, ..rest])
        False -> widest([second, ..rest])
      }
  }
}

fn width(shape: Shape) -> Float {
  case shape {
    Circle(radius:) -> 2.0 *. radius
    Rectangle(width:, ..) -> width
    Square(side:) -> side
  }
}
