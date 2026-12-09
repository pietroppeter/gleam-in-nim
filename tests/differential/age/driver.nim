# The Nim half of tests/differential/age: the same commands as src/main.rs,
# answered by src/gleam_in_nim/age.nim.
import std/[strutils]
import gleam_in_nim/age

proc unhex(s: string): seq[byte] =
  for i in countup(1, s.len - 1, 2): result.add byte(parseHexInt(s[i .. i + 1]))

proc hex(b: openArray[byte]): string =
  result = "x"
  for x in b: result.add x.toHex(2).toLowerAscii

proc str(b: seq[byte]): string =
  for x in b: result.add char(x)

const kinds: array[AgeDecryptErrorKind, string] = ["DecryptionFailed",
  "ExcessiveWork", "InvalidHeader", "InvalidMac", "Io", "NoMatchingKeys", "UnknownFormat"]

for line in stdin.lines:
  let parts = line.split(' ')
  let passphrase = str(unhex(parts[3]))
  case parts[0]
  of "enc":
    let armored = encryptAndArmorWithPassphrase(unhex(parts[2]), passphrase, parseInt(parts[1]))
    echo hex(armored.toOpenArrayByte(0, armored.len - 1))
  of "dec":
    try:
      let plain = decryptWithScryptIdentity(unhex(parts[2]), passphrase, parseInt(parts[1]))
      echo "OK ", hex(plain)
    except AgeDecryptError as e:
      echo "ERR ", kinds[e.kind]
  else: quit "unknown command"
  flushFile(stdout)
