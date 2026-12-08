## Reinterpreting bits and bytes on both of Nim's backends.
##
## Rust's `f64::to_bits`, `f64::from_bits` and `String::from_utf8_unchecked`
## are written in the port as `cast`s, which the C backend compiles to nothing.
## Nim's JavaScript backend has no memory to reinterpret: a float is a JS
## number, a `uint64` is a `BigInt`, a `string` and a `seq[byte]` are arrays.
## These procs are the casts on C and the conversions that mean the same on
## JavaScript, so the compiler also runs in a browser (step *The compiler in
## the browser*).

when defined(js):
  proc floatToBitsJs(x: float64): uint64 {.importjs: """
    (() => { const v = new DataView(new ArrayBuffer(8)); v.setFloat64(0, #);
             return v.getBigUint64(0); })()""".}
  proc floatFromBitsJs(x: uint64): float64 {.importjs: """
    (() => { const v = new DataView(new ArrayBuffer(8)); v.setBigUint64(0, #);
             return v.getFloat64(0); })()""".}

func toBits*(x: float64): uint64 {.inline.} =
  ## Rust's `f64::to_bits`.
  when defined(js): floatToBitsJs(x)
  else: cast[uint64](x)

func fromBits*(x: uint64): float64 {.inline.} =
  ## Rust's `f64::from_bits`.
  when defined(js): floatFromBitsJs(x)
  else: cast[float64](x)

func asBytes*(s: string): seq[byte] {.inline.} =
  ## The bytes of a string, as Rust's `String::into_bytes`.
  when defined(js):
    result = newSeq[byte](s.len)
    for i in 0 ..< s.len: result[i] = byte(s[i])
  else: cast[seq[byte]](s)

func asString*(b: openArray[byte]): string {.inline.} =
  ## A string of the given bytes, as Rust's `String::from_utf8_unchecked`.
  when defined(js):
    result = newString(b.len)
    for i in 0 ..< b.len: result[i] = char(b[i])
  else:
    result = newString(b.len)
    if b.len > 0: copyMem(addr result[0], unsafeAddr b[0], b.len)

when defined(js):
  type Borrowed*[T] = ref T
    ## A borrow, as upstream's `&'a T` kept in a struct. On JavaScript a copy
    ## behind a `ref`: the backend cannot take the address of a parameter.
  proc borrow*[T](x: T): Borrowed[T] =
    new result
    result[] = x
else:
  type Borrowed*[T] = ptr T
    ## A borrow, as upstream's `&'a T` kept in a struct: the address of a
    ## value that outlives the struct.
  template borrow*[T](x: T): Borrowed[T] = x.unsafeAddr

template moveOut*(location: untyped): untyped =
  ## `move location`, for a location reached through a call that returns
  ## `var T` (`opt.get`, a `Deque`'s `[]`). Nim's JavaScript backend resets a
  ## moved location by assigning to it, and `get(opt) = ...` is not
  ## JavaScript: there it copies.
  when defined(js): location
  else: move(location)
