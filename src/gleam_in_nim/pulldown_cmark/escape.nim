# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate
# pulldown-cmark-escape 0.11.0, src/lib.rs (MIT, decision 0014;
# LICENSES/MIT-pulldown-cmark.txt). The writers are a `var string`: the
# compiler only ever renders Markdown into a string. The SIMD scanner of the
# crate finds the same bytes as the scalar one, so only the scalar one is here.

## Escaping text for HTML: in an attribute, in body text, and in a URL.

const hrefSafe: array[128, uint8] = [
  0'u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 1, 0, 1, 1, 1, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1,
  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 1,
  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 1,
  0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 0,
]

const hexChars = "0123456789ABCDEF"

proc addSlice(w: var string, s: string, a, e: int) {.inline.} =
  ## `w.push_str(&s[a..e])`
  let start = w.len
  w.setLen start + (e - a)
  if e > a:
    copyMem(addr w[start], unsafeAddr s[a], e - a)

proc escapeHref*(w: var string, s: string) =
  ## Writes `s` as a URL: bytes that are not safe in one become `%XX`, `&`
  ## and `'` become entities.
  var mark = 0
  for i in 0 ..< s.len:
    let c = s[i].uint8
    if c >= 0x80 or hrefSafe[c] == 0:
      if mark < i:
        w.addSlice(s, mark, i)
      case s[i]
      of '&': w.add "&amp;"
      of '\'': w.add "&#x27;"
      else:
        w.add '%'
        w.add hexChars[(c.int shr 4) and 0xF]
        w.add hexChars[c.int and 0xF]
      mark = i + 1
  if mark < s.len:
    w.addSlice(s, mark, s.len)

proc escapeHtmlScalar(w: var string, s: string, body: bool) =
  var mark = 0
  for i in 0 ..< s.len:
    let esc =
      case s[i]
      of '&': "&amp;"
      of '<': "&lt;"
      of '>': "&gt;"
      of '"': (if body: "" else: "&quot;")
      of '\'': (if body: "" else: "&#39;")
      else: ""
    if esc.len > 0:
      if mark < i:
        w.addSlice(s, mark, i)
      w.add esc
      mark = i + 1
  if mark < s.len:
    w.addSlice(s, mark, s.len)

proc escapeHtml*(w: var string, s: string) =
  ## Escapes `&`, `<`, `>`, `"` and `'`, for text inside an attribute.
  escapeHtmlScalar(w, s, body = false)

proc escapeHtmlBodyText*(w: var string, s: string) =
  ## Escapes `&`, `<` and `>`, for text between tags.
  escapeHtmlScalar(w, s, body = true)
