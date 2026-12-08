That one is not the port's mistake. `gleam_parser` depends on `ieee_float`, which has a
`case` with both `Finite(-0.0)` and `Finite(0.0)`. Upstream's case compiler keeps the
values it has seen in a hash map where `0.0` and `-0.0` are equal but hash differently, so
whether the `-0.0` clause counts as unreachable depends on the map's random seed: in about 2
runs in 300 the reference warns, otherwise it does not
([divergences](../../decisions/#divergences), and the post [Every case, covered](../exhaustiveness/)).
The golden run happened to be one of the 2. The port always gives the common answer.
