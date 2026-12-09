## port-of: compiler-core/src/encryption.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors

## Encrypting the local Hex token with a passphrase, in the age format.

import age
from std/unicode import validateUtf8

type
  DecryptErrorKind* = enum
    ## The two ways `decrypt_with_passphrase` fails.
    deDecrypt   ## "unable to decrypt message: {0}"
    deIo        ## "decrypted message is not UTF-8 valid: {0}"
  DecryptError* = object of CatchableError
    kind*: DecryptErrorKind

proc encryptWithPassphrase*(message: openArray[byte], passphrase: string, logN = 0): string =
  ## `logN` 0 measures the work factor (about a second), as upstream does;
  ## tests pass a small one.
  encryptAndArmorWithPassphrase(message, passphrase, logN)

proc decryptWithPassphrase*(encryptedMessage: openArray[byte], passphrase: string,
                            maxWorkFactor = -1): string =
  var decrypted: seq[byte]
  try:
    decrypted = decryptWithScryptIdentity(encryptedMessage, passphrase, maxWorkFactor)
  except AgeDecryptError as e:
    var err = newException(DecryptError, "unable to decrypt message: " & e.msg)
    err.kind = deDecrypt
    raise err
  result = newString(decrypted.len)
  for i in 0 ..< decrypted.len: result[i] = char(decrypted[i])
  if validateUtf8(result) >= 0:
    var err = newException(DecryptError, "decrypted message is not UTF-8 valid")
    err.kind = deIo
    raise err
