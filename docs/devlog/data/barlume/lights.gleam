type Light {
  On
  Off
}

type Pair {
  Pair(Light, Light)
}

fn count(pair) {
  case pair {
    Pair(On, On) -> 2
    Pair(Off, other) -> lit(other)
    Pair(_, _) -> 1
  }
}

fn lit(light) {
  case light {
    On -> 1
    Off -> 0
  }
}

fn word(n) {
  case n {
    0 -> "dark"
    1 -> "dim"
    _ -> "bright"
  }
}

fn share(lamps, rooms) {
  let lamps = lamps * 100
  let lamps = lamps / rooms
  let rounded = case lamps {
    0 -> 1
    other -> other + 1
  }
  rounded / 2
}

pub fn dim(lamps) {
  lamps < 2 == { share(lamps, 2) > 0 }
}

pub fn main() {
  // one room, two lamps
  let pair = Pair(On, Off)
  let n = count(pair) + share(3, 2)
  word(n)
}
