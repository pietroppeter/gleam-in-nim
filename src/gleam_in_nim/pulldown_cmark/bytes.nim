# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Part of the translation of the Rust crate
# pulldown-cmark 0.13.4 (MIT, decision 0014; LICENSES/MIT-pulldown-cmark.txt):
# the crate slices `&[u8]` and `&str` everywhere, and this is the Nim for it.

## A view into the bytes of a string: what `&text.as_bytes()[a..b]` is in the
## crate. It does not own the bytes, so the string must outlive it and not
## change; the parser keeps its text for its whole life.

type
  Bytes* = object
    p: ptr UncheckedArray[char]
    len*: int

func view*(s: string): Bytes =
  if s.len == 0: Bytes(p: nil, len: 0)
  else: Bytes(p: cast[ptr UncheckedArray[char]](unsafeAddr s[0]), len: s.len)

template `[]`*(b: Bytes, i: int): char =
  let j = i
  assert j >= 0 and j < b.len, "Bytes index " & $j & " out of " & $b.len
  b.p[j]

func sub*(b: Bytes, a: int): Bytes =
  ## `&b[a..]`
  assert a >= 0 and a <= b.len
  if a == b.len: Bytes(p: nil, len: 0)
  else: Bytes(p: cast[ptr UncheckedArray[char]](addr b.p[a]), len: b.len - a)

func sub*(b: Bytes, a, e: int): Bytes =
  ## `&b[a..e]`
  assert a >= 0 and a <= e and e <= b.len
  if a == e: Bytes(p: nil, len: 0)
  else: Bytes(p: cast[ptr UncheckedArray[char]](addr b.p[a]), len: e - a)

func isEmpty*(b: Bytes): bool = b.len == 0

func isAt*(b: Bytes, i: int, c: char): bool =
  ## `b.get(i) == Some(&c)`
  i >= 0 and i < b.len and b.p[i] == c

func get*(b: Bytes, i: int): int =
  ## The byte at `i`, or -1 past the end: `b.get(i)`.
  if i >= 0 and i < b.len: b.p[i].int else: -1

func first*(b: Bytes): int = b.get(0)

func last*(b: Bytes): int = b.get(b.len - 1)

func toStr*(b: Bytes): string =
  result = newString(b.len)
  for i in 0 ..< b.len: result[i] = b.p[i]

func startsWith*(b: Bytes, s: string): bool =
  if b.len < s.len: return false
  for i in 0 ..< s.len:
    if b.p[i] != s[i]: return false
  true

func find*(b: Bytes, c: char): int =
  ## memchr: the index of the first `c`, or -1.
  for i in 0 ..< b.len:
    if b.p[i] == c: return i
  -1

iterator items*(b: Bytes): char =
  for i in 0 ..< b.len: yield b.p[i]
