## Checks that any bytes, taken as a public key and a signature, are refused with a `PdfError` or
## answered with true or false, that a signature which is right for one digest is wrong for
## another, and that a right ECDSA signature has one spelling only.
##
## Build and run it with `nim fuzz fpubkey`. The seeds are the signatures of
## tests/tcryptopubkey.nim.
##
## Fuzz settings: max_len=2048

import std/assertions
import nimPDFio/crypto/[der, pubkey]
import nimPDFio/objects
import ./fsignder

type
  Scheme* = enum
    scPkcs1
    scPss
    scEcdsa

  Case* = object ## One call: what an input of the fuzzer stands for.
    scheme*: Scheme
    kind*, maskKind*: DigestKind
    saltLen*: int ## 0 to 255 in an input.
    key*, digest*, signature*: string

const
  DigestLen*: array[DigestKind, int] = [20, 32, 48, 64]
  HeadLen = 6 ## The scheme, both kinds, the salt and the length of the key in two bytes.

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

func toInput*(c: Case): string =
  ## The input that stands for `c`.
  for value in [
    ord(c.scheme),
    ord(c.kind),
    ord(c.maskKind),
    c.saltLen,
    c.key.len shr 8,
    c.key.len and 0xff,
  ]:
    result.add char(value)
  result.add c.key & c.digest & c.signature

func toCase(input: string): Case =
  ## Reads an input of at least `HeadLen` bytes. A digest that is cut off is filled up.
  result = Case(
    scheme: Scheme(ord(input[0]) mod 3),
    kind: DigestKind(ord(input[1]) mod 4),
    maskKind: DigestKind(ord(input[2]) mod 4),
    saltLen: ord(input[3]),
  )
  let keyEnd = HeadLen + (ord(input[4]) shl 8 or ord(input[5]))
  let digestEnd = keyEnd + DigestLen[result.kind]
  result.key = input.substr(HeadLen, keyEnd - 1)
  result.digest = input.substr(keyEnd, digestEnd - 1)
  result.digest.setLen DigestLen[result.kind]
  result.signature = input.substr(digestEnd)

proc verify*(c: Case, key: PublicKey): bool =
  case c.scheme
  of scPkcs1:
    key.verifyPkcs1(c.kind, c.digest.bytes, c.signature.bytes)
  of scPss:
    key.verifyPss(c.kind, c.maskKind, c.saltLen, c.digest.bytes, c.signature.bytes)
  of scEcdsa:
    key.verifyEcdsa(c.kind, c.digest.bytes, c.signature.bytes)

proc checkPubkey*(input: string) {.raises: [].} =
  if input.len >= HeadLen:
    var c = toCase(input)
    try:
      let key = readPublicKey(c.key.bytes)
      if c.verify(key):
        c.digest[0] = char(ord(c.digest[0]) xor 1)
        doAssert not c.verify(key), "a signature is right for two digests"
        if c.scheme == scEcdsa:
          var whole = initDerCursor(c.signature.bytes)
          let pair = whole.next(c.signature.bytes)
          doAssert pair.rewrite(c.signature) == c.signature,
            "a right signature has another spelling"
    except PdfError:
      discard
    except ValueError:
      doAssert false, "a right signature holds more than numbers"

when isMainModule:
  proc initialize(
      argc: ptr cint, argv: ptr cstringArray
  ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
    {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
    result = 0

  proc testOneInput(
      data: ptr UncheckedArray[byte], len: csize_t
  ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
    var input = newString(int(len))
    if len > 0:
      copyMem(addr input[0], data, len)
    checkPubkey(input)
    result = 0
