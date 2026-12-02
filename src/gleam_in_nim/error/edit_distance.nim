## port-part-of: compiler-core/src/error.rs
## (the function `edit_distance` of that file)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/error.rs.

## The edit distance of two strings, as upstream measures it to suggest a
## name close to a misspelt one. Upstream copied it from rustc
## (`rustc_span/src/edit_distance.rs`): a Damerau-Levenshtein distance with
## a limit. In a module of its own, like `wrap.nim`, so that the type
## checker can use it without importing the whole error module.

import std/[options, unicode]

proc editDistance*(a, b: string, limit: int): Option[int] =
  ## The distance between `a` and `b` counted in characters (Unicode scalar
  ## values), or `none` if it is above `limit`.
  var a = a.toRunes
  var b = b.toRunes
  if a.len < b.len:
    swap(a, b)

  let minDist = a.len - b.len
  # If we know the limit will be exceeded, we can return early.
  if minDist > limit:
    return none(int)

  # Strip the common suffix (upstream says prefix, and takes `split_last`).
  while b.len > 0 and a.len > 0:
    if b[^1] == a[^1]:
      a.setLen(a.len - 1)
      b.setLen(b.len - 1)
    else:
      break

  # If either string is empty, the distance is the length of the other.
  # We know that `b` is the shorter string, so we don't need to check `a`.
  if b.len == 0:
    return some(minDist)

  const infinity = high(int)
  func plus(x, y: int): int =
    ## `usize::MAX + 1` would panic upstream; it is never reached there,
    ## because `prev_prev` holds MAX only in the first row, where the
    ## transposition is not tried.
    if x == infinity: infinity else: x + y

  var prevPrev = newSeq[int](b.len + 1)
  for x in prevPrev.mitems: x = infinity
  var prev = newSeq[int](b.len + 1)
  for j in 0 .. b.len: prev[j] = j
  var current = newSeq[int](b.len + 1)

  # row by row
  for i in 1 .. a.len:
    current[0] = i
    let aIdx = i - 1
    # column by column
    for j in 1 .. b.len:
      let bIdx = j - 1
      # There is no cost to substitute a character with itself.
      let substitutionCost = if a[aIdx] == b[bIdx]: 0 else: 1
      let insertion = plus(current[j - 1], 1)
      current[j] = min(plus(prev[j], 1), min(insertion, plus(prev[j - 1], substitutionCost)))
      if i > 1 and j > 1 and a[aIdx] == b[bIdx - 1] and a[aIdx - 1] == b[bIdx]:
        # transposition
        current[j] = min(current[j], plus(prevPrev[j - 2], 1))
    # Rotate the buffers, reusing the memory.
    let oldPrevPrev = move prevPrev
    prevPrev = move prev
    prev = move current
    current = oldPrevPrev

  # `prev` because we already rotated the buffers.
  let distance = prev[b.len]
  if distance <= limit: some(distance) else: none(int)
