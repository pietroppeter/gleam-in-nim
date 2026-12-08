## The trap of the post "The compiler in the browser": an object field named
## `constructor`, copied, on Nim's JavaScript backend.
type
  Kind = enum kA, kB
  Variant = object
    case kind: Kind
    of kA: a: int
    of kB: b: string
  Holder = object
    constructor: Variant   # as `ModuleSelect.constructor` in the typed tree

let first = Holder(constructor: Variant(kind: kB, b: "wibble"))
let second = Holder(constructor: Variant(kind: kA, a: 1))
let (x, y) = (first, second)   # two copies
echo x.constructor.kind, " ", y.constructor.kind
