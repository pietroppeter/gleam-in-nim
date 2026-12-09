## port-part-of: age 0.12.1 src/native/scrypt.rs, src/format.rs, src/keys.rs, src/protocol.rs, src/simple.rs, src/primitives.rs, src/primitives/armor.rs, src/primitives/stream.rs, src/util.rs; age-core 0.12.0 src/format.rs, src/primitives.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Jack Grigg and the age contributors
#
# Ported to Nim from the Rust crates age 0.12.1 and age-core 0.12.0 (MIT OR
# Apache-2.0, taken here under Apache-2.0), the versions gleam v1.19.2 locks
# in its Cargo.lock: https://github.com/str4d/rage/tree/v0.12.1
#
# Not a file of the Gleam repository: Gleam keeps the Hex refresh token on
# disk encrypted with age and a passphrase (compiler-core/src/encryption.rs),
# so the format is part of the specification. Only what that file uses is
# here: the scrypt recipient and identity, the armored writer, and a reader
# for armored or binary files. Other recipients (X25519, SSH, plugins) are
# not: a file that names one fails to decrypt with a passphrase anyway.
# Primitives come from crypto/ (decision 0018).

## The age file format, with a passphrase: encrypt and armor, decrypt.

import std/[base64, monotimes, strutils, sysrand, times]
from std/unicode import validateUtf8
import crypto/[chacha20poly1305, hmac, scrypt]

type
  AgeDecryptErrorKind* = enum
    ## The variants of age's DecryptError that a passphrase can meet.
    adDecryptionFailed, adExcessiveWork, adInvalidHeader, adInvalidMac,
    adIo, adNoMatchingKeys, adUnknownFormat
  AgeDecryptError* = object of CatchableError
    kind*: AgeDecryptErrorKind

const
  ageMagic = "age-encryption.org/"
  v1Magic = "v1"
  macTag = "---"
  encodedMacLength = 43
  stanzaTag = "-> "
  scryptRecipientTag = "scrypt"
  scryptSaltLabel = "age-encryption.org/v1/scrypt"
  saltLen = 16
  fileKeyBytes = 16
  encryptedFileKeyBytes = fileKeyBytes + 16
  chunkSize = 64 * 1024
  tagSize = 16
  encryptedChunkSize = chunkSize + tagSize
  armoredColumnsPerLine = 64
  armoredBeginMarker = "-----BEGIN AGE ENCRYPTED FILE-----"
  armoredEndMarker = "-----END AGE ENCRYPTED FILE-----"
  minArmorLen = armoredBeginMarker.len + 2
  lineEnding = "\n"  # age writes "\r\n" on Windows only

proc fail(kind: AgeDecryptErrorKind, msg = "") {.noreturn.} =
  var e = newException(AgeDecryptError, if msg.len > 0: msg else: $kind)
  e.kind = kind
  raise e

func bytesOf(s: string): seq[byte] = @(s.toOpenArrayByte(0, s.len - 1))

func stringOf(b: openArray[byte]): string =
  result = newString(b.len)
  for i in 0 ..< b.len: result[i] = char(b[i])

# --- Base64 the way the crate base64 0.22 decodes it: strict, canonical ---

func base64Value(c: char): int =
  case c
  of 'A'..'Z': ord(c) - ord('A')
  of 'a'..'z': ord(c) - ord('a') + 26
  of '0'..'9': ord(c) - ord('0') + 52
  of '+': 62
  of '/': 63
  else: -1

func isBase64Char(c: char): bool = base64Value(c) >= 0

func decodeBase64(s: string, padded: bool, output: var seq[byte]): bool =
  ## BASE64_STANDARD (`padded`: canonical padding required) or
  ## BASE64_STANDARD_NO_PAD (no padding allowed); trailing bits must be zero.
  var body = s
  var pads = 0
  if padded:
    while body.len > 0 and body[^1] == '=' and pads < 3:
      body.setLen(body.len - 1)
      inc pads
    if pads > 0:
      if s.len mod 4 != 0: return false
      if pads > 2: return false
      if (pads == 1 and body.len mod 4 != 3) or (pads == 2 and body.len mod 4 != 2):
        return false
    elif body.len mod 4 != 0:
      return false
  if body.len mod 4 == 1: return false
  output.setLen(0)
  var acc = 0'u32
  var bits = 0
  for c in body:
    let v = base64Value(c)
    if v < 0: return false
    acc = (acc shl 6) or uint32(v)
    bits += 6
    if bits >= 8:
      bits -= 8
      output.add byte((acc shr bits) and 0xff)
  # The bits left over must be zero (decode_allow_trailing_bits is false).
  if bits > 0 and (acc and ((1'u32 shl bits) - 1)) != 0: return false
  true

func encodeNoPad(data: openArray[byte]): string =
  result = base64.encode(data)
  while result.len > 0 and result[^1] == '=': result.setLen(result.len - 1)

func base64Arg(arg: string, n: int): (bool, seq[byte]) =
  ## util::read::base64_arg: unpadded, exactly `n` bytes.
  var output: seq[byte]
  if decodeBase64(arg, padded = false, output) and output.len == n:
    (true, output)
  else:
    (false, @[])

func decimalDigitArg(arg: string): (bool, int) =
  ## util::read::decimal_digit_arg for a u8: digits, no leading zero.
  if arg.len == 0 or arg[0] == '0': return (false, 0)
  for c in arg:
    if c notin '0'..'9': return (false, 0)
  if arg.len > 3: return (false, 0)
  let n = parseInt(arg)
  if n > 255: return (false, 0)
  (true, n)

# --- Primitives (age-core primitives.rs, age primitives.rs, keys.rs) ---

const zeroNonce: array[12, byte] = default(array[12, byte])

proc aeadEncrypt(key, plaintext: openArray[byte]): seq[byte] =
  seal(key, zeroNonce, plaintext)

proc aeadDecrypt(key: openArray[byte], size: int, ciphertext: openArray[byte],
                 plaintext: var seq[byte]): bool =
  if ciphertext.len != size + tagSize: return false
  open(key, zeroNonce, ciphertext, plaintext)

proc hkdf(salt, label, ikm: openArray[byte]): seq[byte] =
  hkdfSha256(salt, ikm, label, 32)

proc ageScrypt(salt: openArray[byte], logN: int, password: string): seq[byte] =
  scrypt(bytesOf(password), salt, logN, 8, 32)

proc macKey(fileKey: openArray[byte]): seq[byte] =
  hkdf([], bytesOf("header"), fileKey)

proc payloadKey(fileKey, nonce: openArray[byte]): seq[byte] =
  hkdf(nonce, bytesOf("payload"), fileKey)

proc targetScryptWorkFactor*(): int =
  ## The work factor that takes about a second on this machine: time
  ## log N = 10, then double until a second is reached (native/scrypt.rs).
  proc measure(logN: int): Duration =
    let start = getMonoTime()
    discard ageScrypt([], logN, "")
    getMonoTime() - start
  var logN = 10
  var duration = measure(logN)
  while duration == DurationZero:
    inc logN
    duration = measure(logN)
  while duration < initDuration(seconds = 1) and logN < 63:
    inc logN
    duration = duration * 2
  logN

# --- Writing: the header, the STREAM payload, the armor ---

func wrappedEncodedData(data: openArray[byte]): string =
  ## age-core format::write: lines of 64 characters, the last one short
  ## (empty if need be).
  var s = encodeNoPad(data)
  while s.len >= 64:
    result.add s[0 ..< 64]
    result.add "\n"
    s = s[64 .. ^1]
  result.add s
  result.add "\n"

func ageStanza(tag: string, args: openArray[string], body: openArray[byte]): string =
  result = stanzaTag & tag
  for a in args: result.add " " & a
  result.add "\n"
  result.add wrappedEncodedData(body)

proc streamNonce(counter: uint64, last: bool): array[12, byte] =
  ## 11 bytes of big-endian counter, then the last-chunk flag.
  var c = counter
  for i in countdown(10, 3):
    result[i] = byte(c and 0xff)
    c = c shr 8
  result[11] = if last: 1 else: 0

proc streamEncrypt(key, plaintext: openArray[byte]): seq[byte] =
  ## STREAM: chunks of 64 KiB; a chunk is written only once more data or the
  ## end is known, so the last chunk is full when the length is a multiple
  ## of the chunk size, and empty only for an empty plaintext.
  var counter = 0'u64
  var offset = 0
  while true:
    let take = min(chunkSize, plaintext.len - offset)
    let last = offset + take >= plaintext.len
    let nonce = streamNonce(counter, last)
    result.add seal(key, nonce, plaintext.toOpenArray(offset, offset + take - 1))
    offset += take
    inc counter
    if last: break

func armor(binary: openArray[byte]): string =
  ## ArmoredWriter: the begin marker, padded Base64 in lines of 64, the end
  ## marker, each line ended.
  result = armoredBeginMarker & lineEnding
  let encoded = base64.encode(binary)
  var i = 0
  while i < encoded.len:
    if i > 0: result.add lineEnding
    result.add encoded[i ..< min(i + armoredColumnsPerLine, encoded.len)]
    i += armoredColumnsPerLine
  result.add lineEnding
  result.add armoredEndMarker
  result.add lineEnding

proc encryptAndArmorWithPassphrase*(plaintext: openArray[byte], passphrase: string,
                                    logN = 0): string =
  ## `encrypt_and_armor` with an scrypt::Recipient: `logN` 0 measures the
  ## work factor as Recipient::new does.
  let workFactor = if logN == 0: targetScryptWorkFactor() else: logN
  let fileKey = urandom(fileKeyBytes)
  let salt = urandom(saltLen)
  let innerSalt = bytesOf(scryptSaltLabel) & salt
  let encKey = ageScrypt(innerSalt, workFactor, passphrase)
  let encryptedFileKey = aeadEncrypt(encKey, fileKey)
  var header = ageMagic & v1Magic & "\n"
  header.add ageStanza(scryptRecipientTag, [encodeNoPad(salt), $workFactor], encryptedFileKey)
  header.add macTag
  let mac = hmacSha256(macKey(fileKey), bytesOf(header))
  header.add " " & encodeNoPad(mac) & "\n"
  let nonce = urandom(16)
  var binary = bytesOf(header)
  binary.add nonce
  binary.add streamEncrypt(payloadKey(fileKey, nonce), plaintext)
  armor(binary)

# --- Reading: the armor, the header, the payload ---

func isAsciiWhitespace(b: byte): bool =
  b in [byte(' '), byte('\t'), byte('\n'), byte('\x0C'), byte('\r')]

proc dearmor(input: openArray[byte]): seq[byte] =
  ## ArmoredReader: armored input is decoded, anything else passes through.
  if input.len < minArmorLen:
    fail(adIo, "failed to fill whole buffer")
  const markerLen = minArmorLen - 2
  if stringOf(input.toOpenArray(0, markerLen - 1)) != armoredBeginMarker:
    return @input
  var pos: int
  if input[markerLen] == byte('\n'):
    if input[markerLen + 1] >= 0x80: fail(adIo, "invalid UTF-8")
    pos = markerLen + 1
  elif input[markerLen] == byte('\r') and input[markerLen + 1] == byte('\n'):
    pos = minArmorLen
  else:
    fail(adIo, "invalid armor begin marker")
  var foundShortLine = false
  while true:
    var stop = pos
    while stop < input.len and input[stop] != byte('\n'): inc stop
    let lineEnd = if stop < input.len: stop + 1 else: stop
    var line = stringOf(input.toOpenArray(pos, lineEnd - 1))
    if validateUtf8(line) >= 0: fail(adIo, "invalid UTF-8")
    pos = lineEnd
    if line.endsWith("\r\n"): line.setLen(line.len - 2)
    elif line.endsWith("\n"): line.setLen(line.len - 1)
    if '\r' in line: fail(adIo, "line contains CR")
    if line == armoredEndMarker:
      for i in pos ..< input.len:
        if not isAsciiWhitespace(input[i]): fail(adIo, "trailing garbage")
      return
    let n = line.len
    if not foundShortLine and n == armoredColumnsPerLine:
      discard
    elif not foundShortLine and n mod 4 != 0:
      fail(adIo, "missing padding")
    elif not foundShortLine and n > 0 and n < armoredColumnsPerLine:
      foundShortLine = true
    elif foundShortLine and n == armoredColumnsPerLine:
      fail(adIo, "short line in middle")
    else:
      fail(adIo, "not wrapped at 64 chars")
    var decoded: seq[byte]
    if not decodeBase64(line, padded = true, decoded): fail(adIo, "base64")
    result.add decoded

# The header is parsed the way age parses it: with nom's streaming parsers,
# on the lines read so far. A parser that reaches the end of what was read
# answers Incomplete (here an exception, which no combinator below catches,
# as in nom), and the reader reads one more line and parses again; any other
# failure is an Error, which `alt`, `opt` and the repetitions backtrack from.

type
  Stanza = object
    tag: string
    args: seq[string]
    body: seq[byte]
  Incomplete = object of CatchableError
  Parser = object
    data: seq[byte]
    pos: int

proc incomplete() {.noreturn.} = raise newException(Incomplete, "incomplete")

proc tag(p: var Parser, s: string): bool =
  ## bytes::streaming::tag.
  let avail = p.data.len - p.pos
  for i in 0 ..< min(avail, s.len):
    if p.data[p.pos + i] != byte(s[i]): return false
  if avail < s.len: incomplete()
  p.pos += s.len
  true

proc newline(p: var Parser): bool =
  ## character::streaming::newline.
  if p.pos >= p.data.len: incomplete()
  if p.data[p.pos] != byte('\n'): return false
  inc p.pos
  true

proc takeWhile1(p: var Parser, pred: proc (b: byte): bool {.nimcall.}): (bool, string) =
  ## bytes::streaming::take_while1: Incomplete when the input runs out.
  var i = p.pos
  while i < p.data.len and pred(p.data[i]): inc i
  if i == p.data.len: incomplete()
  if i == p.pos: return (false, "")
  result = (true, stringOf(p.data.toOpenArray(p.pos, i - 1)))
  p.pos = i

proc takeWhileMN(p: var Parser, m, n: int, pred: proc (b: byte): bool {.nimcall.}): (bool, string) =
  ## bytes::streaming::take_while_m_n.
  var i = 0
  while i < n and p.pos + i < p.data.len and pred(p.data[p.pos + i]): inc i
  if i < n and p.pos + i == p.data.len: incomplete()
  if i < m: return (false, "")
  result = (true, stringOf(p.data.toOpenArray(p.pos, p.pos + i - 1)))
  p.pos += i

proc printable(b: byte): bool = b in 33'u8 .. 126'u8
proc base64Byte(b: byte): bool = isBase64Char(char(b))

proc arbitraryString(p: var Parser): (bool, string) = p.takeWhile1(printable)

proc stanzaArgs(p: var Parser, args: var seq[string]): bool =
  ## preceded(tag("-> "), separated_list1(tag(" "), arbitrary_string)).
  if not p.tag(stanzaTag): return false
  let (ok, first) = p.arbitraryString
  if not ok: return false
  args = @[first]
  while true:
    let save = p.pos
    if not p.tag(" "): break
    let (more, s) = p.arbitraryString
    if not more:
      p.pos = save
      break
    args.add s
  true

func lastLineOk(line: string): bool =
  ## A short last line: a valid Base64 length and no trailing bits.
  case line.len mod 4
  of 0: true
  of 1: false
  of 2: line[^1] in {'A', 'Q', 'g', 'w'}
  else: line[^1] in {'A', 'E', 'I', 'M', 'Q', 'U', 'Y', 'c', 'g', 'k', 'o', 's', 'w', '0', '4', '8'}

proc wrappedEncodedData(p: var Parser, lines: var seq[string]): bool =
  ## many_till(full line, short last line).
  lines = @[]
  while true:
    let save = p.pos
    let (_, short) = p.takeWhileMN(0, 63, base64Byte)
    if p.newline and lastLineOk(short):
      lines.add short
      return true
    p.pos = save
    let (full, line) = p.takeWhileMN(64, 64, base64Byte)
    if full and p.newline:
      lines.add line
    else:
      p.pos = save
      return false

proc legacyWrappedEncodedData(p: var Parser, lines: var seq[string]): bool =
  ## map_opt(separated_list1(newline, take_while1(base64)), check).
  let (ok, first) = p.takeWhile1(base64Byte)
  if not ok: return false
  lines = @[first]
  while true:
    let save = p.pos
    if not p.newline: break
    let (more, next) = p.takeWhile1(base64Byte)
    if not more:
      p.pos = save
      break
    lines.add next
  for i in 0 ..< lines.len - 1:
    if lines[i].len != 64: return false
  lines[^1].len <= 64 and lastLineOk(lines[^1])

func decodeLines(lines: seq[string]): seq[byte] =
  var joined = ""
  for l in lines: joined.add l
  discard decodeBase64(joined, padded = false, result)

proc legacyAgeStanza(p: var Parser, stanza: var Stanza): bool =
  ## alt((age_stanza, legacy_age_stanza_inner)).
  let start = p.pos
  var args: seq[string]
  var lines: seq[string]
  if p.stanzaArgs(args) and p.newline and p.wrappedEncodedData(lines):
    stanza = Stanza(tag: args[0], args: args[1 .. ^1], body: decodeLines(lines))
    return true
  p.pos = start
  if not p.stanzaArgs(args): return false
  let afterArgs = p.pos
  var body: seq[byte]
  if p.newline and p.legacyWrappedEncodedData(lines):
    body = decodeLines(lines)
  else:
    p.pos = afterArgs
  if not p.newline:
    p.pos = start
    return false
  stanza = Stanza(tag: args[0], args: args[1 .. ^1], body: body)
  true

type HeaderResult = enum hrV1, hrUnknown, hrError

proc headerV1(p: var Parser, stanzas: var seq[Stanza], mac: var seq[byte]): bool =
  if not (p.tag(v1Magic) and p.newline): return false
  var stanza: Stanza
  while p.legacyAgeStanza(stanza): stanzas.add stanza
  if stanzas.len == 0: return false
  if not (p.tag(macTag) and p.tag(" ")): return false
  if p.data.len - p.pos < encodedMacLength: incomplete()
  let (ok, decoded) = base64Arg(stringOf(p.data.toOpenArray(p.pos, p.pos + encodedMacLength - 1)), 32)
  if not ok: return false
  p.pos += encodedMacLength
  if not p.newline: return false
  mac = decoded
  true

proc header(data: seq[byte], stanzas: var seq[Stanza], mac: var seq[byte]): HeaderResult =
  ## read::header: the magic, then alt((header_v1, unknown version line)).
  var p = Parser(data: data, pos: 0)
  if not p.tag(ageMagic): return hrError
  let start = p.pos
  stanzas = @[]
  if p.headerV1(stanzas, mac): return hrV1
  p.pos = start
  let (ok, _) = p.arbitraryString
  if ok and p.newline: hrUnknown else: hrError

proc readHeader(data: seq[byte], stanzas: var seq[Stanza], mac: var seq[byte]): int =
  ## Header::read_buffered: parse the lines read so far, read one more line
  ## while the parse is incomplete. Returns the length of the header.
  var length = 0
  while true:
    try:
      case header(data[0 ..< length], stanzas, mac)
      of hrV1: return length
      of hrUnknown: fail(adUnknownFormat)
      of hrError: fail(adInvalidHeader)
    except Incomplete:
      if length == data.len: fail(adIo, "Incomplete header")
      while length < data.len and data[length] != byte('\n'): inc length
      if length < data.len: inc length

proc unwrapScryptStanza(stanza: Stanza, passphrase: string, targetWorkFactor,
                        maxWorkFactor: int): seq[byte] =
  ## scrypt::Identity::unwrap_stanza.
  if stanza.args.len != 2: fail(adInvalidHeader)
  let (saltOk, salt) = base64Arg(stanza.args[0], saltLen)
  let (logNOk, logN) = decimalDigitArg(stanza.args[1])
  if not (saltOk and logNOk): fail(adInvalidHeader)
  if stanza.body.len != encryptedFileKeyBytes: fail(adInvalidHeader)
  if logN > maxWorkFactor:
    fail(adExcessiveWork, "excessive work: " & $logN & " > " & $targetWorkFactor)
  let innerSalt = bytesOf(scryptSaltLabel) & salt
  let encKey = ageScrypt(innerSalt, logN, passphrase)
  if not aeadDecrypt(encKey, fileKeyBytes, stanza.body, result):
    fail(adDecryptionFailed)

proc streamDecrypt(key, ciphertext: openArray[byte]): seq[byte] =
  ## StreamReader: chunks of 64 KiB plus tag; a short chunk is the last; a
  ## full chunk that fails as a middle chunk is tried again as the last.
  var counter = 0'u64
  var complete = false
  var offset = 0
  while true:
    let take = min(encryptedChunkSize, ciphertext.len - offset)
    if take == 0:
      if not complete: fail(adIo, "age file is truncated")
      return
    if complete: fail(adIo, "last chunk has been processed")
    let last = take < encryptedChunkSize
    var plain: seq[byte]
    template chunk: untyped = ciphertext.toOpenArray(offset, offset + take - 1)
    if open(key, streamNonce(counter, last), chunk, plain):
      if plain.len == 0 and result.len > 0:
        fail(adIo, "last chunk is empty")
      complete = last
    elif not last and open(key, streamNonce(counter, true), chunk, plain):
      complete = true
    else:
      fail(adIo, "decryption error")
    result.add plain
    inc counter
    offset += take

proc decryptWithScryptIdentity*(ciphertext: openArray[byte], passphrase: string,
                            maxWorkFactor = -1): seq[byte] =
  ## `age::decrypt` with an scrypt::Identity, armored or binary input.
  ## `maxWorkFactor` -1 measures as Identity::new does (target + 4).
  let data = dearmor(ciphertext)
  var stanzas: seq[Stanza]
  var mac: seq[byte]
  let headerLen = readHeader(data, stanzas, mac)
  if data.len < headerLen + 16: fail(adIo, "failed to fill whole buffer")
  let nonce = data[headerLen ..< headerLen + 16]
  var anyScrypt = false
  for s in stanzas:
    if s.tag == scryptRecipientTag: anyScrypt = true
  if anyScrypt and stanzas.len != 1: fail(adInvalidHeader)
  var fileKey: seq[byte]
  var found = false
  for s in stanzas:
    if s.tag == scryptRecipientTag:
      var target, maximum: int
      if maxWorkFactor < 0:
        target = targetScryptWorkFactor()
        maximum = target + 4
      else:
        target = maxWorkFactor - 4
        maximum = maxWorkFactor
      fileKey = unwrapScryptStanza(s, passphrase, target, maximum)
      found = true
      break
  if not found: fail(adNoMatchingKeys)
  let expected = hmacSha256(macKey(fileKey), data.toOpenArray(0, headerLen - encodedMacLength - 3))
  if not constantTimeEqual(expected, mac): fail(adInvalidMac)
  streamDecrypt(payloadKey(fileKey, nonce), data.toOpenArray(headerLen + 16, data.len - 1))
