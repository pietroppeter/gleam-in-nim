//// A lamp, on or off.

import lamp/wiring

/// The state of a lamp.
pub type Lamp {
  On(brightness: Int)
  Off
}

/// Flip the switch.
pub fn toggle(lamp: Lamp) -> Lamp {
  case lamp {
    On(..) -> Off
    Off -> On(wiring.full)
  }
}

@deprecated("Use toggle")
pub fn switch(lamp) {
  toggle(lamp)
}

fn unused() {
  Nil
}

/// The first of two.
pub fn first(pair: #(a, b)) -> a {
  pair.0
}
