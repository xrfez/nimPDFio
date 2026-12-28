## Tells whether a signature is right: RSA (PKCS #1 v1.5 and PSS) and ECDSA (P-256, P-384 and
## P-521) over a SHA-1, SHA-256, SHA-384 or SHA-512 digest that the caller has made.
##
## `readPublicKey` takes the key as it stands in a certificate, and the `verify` calls answer
## true or false. False says only that the key did not sign the digest this way: a damaged
## signature, another key and a changed file look the same. Whether a key or SHA-1 is strong
## enough to be trusted is for the caller to judge.
##
## `import nimPDFio` leaves this module out. A program that imports it also compiles the RSA,
## elliptic curve and hash parts of BearSSL, which are C.
## nimPDFio does not install nim-bearssl: add
## `requires "https://github.com/status-im/nim-bearssl >= 0.3.1"` to your `.nimble` file.

import std/bitops
import bearssl/[ec, hash, rsa]
import ../[limits, objects]
import ./der

type
  DigestKind* = enum ## The hash function that made a digest.
    dkSha1 = "SHA-1"
    dkSha256 = "SHA-256"
    dkSha384 = "SHA-384"
    dkSha512 = "SHA-512"

  KeyKind* = enum ## What a public key can check.
    kkRsa = "RSA"
    kkEcdsa = "ECDSA"

  PublicKey* = object
    ## A key from `readPublicKey`. One that was never read makes every answer false.
    kind: KeyKind
    modulus, exponent: string ## RSA: the highest byte first, without zeros before it.
    curve: cint ## ECDSA: BearSSL's number of the curve.
    point: string ## ECDSA: 4 and the two coordinates.

const
  DigestLen: array[DigestKind, int] = [20, 32, 48, 64]
  DigestOid: array[DigestKind, string] =
    [HASH_OID_SHA1, HASH_OID_SHA256, HASH_OID_SHA384, HASH_OID_SHA512]
    ## Each with its length before it, as BearSSL wants them.
  MaxDigestLen = 64
  MaxModulusLen = 512 ## BearSSL has room for 4,096 bits.
  RsaKeyOid = "1.2.840.113549.1.1.1"
  EcKeyOid = "1.2.840.10045.2.1"
  P256Oid = "1.2.840.10045.3.1.7"
  P384Oid = "1.3.132.0.34"
  P521Oid = "1.3.132.0.35"
  Uncompressed = '\x04'
    ## The first byte of a point that is written with both coordinates.
  Compressed = {'\x02', '\x03'}

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

func unsupported(feature: string): ref PdfUnsupportedError =
  result = newException(PdfUnsupportedError, "unsupported public key: " & feature)
  result.feature = feature

# Keys

func readRsaKey(bits: string): PublicKey =
  ## Reads an RSAPublicKey: the modulus and the exponent.
  var whole = initDerCursor(bits.bytes)
  var numbers = whole.expect(bits.bytes, DerSequence).enter
  whole.expectEnd()
  let modulus = numbers.expect(bits.bytes, DerInteger).readUnsigned(bits.bytes)
  let exponentValue = numbers.expect(bits.bytes, DerInteger)
  let exponent = exponentValue.readUnsigned(bits.bytes)
  numbers.expectEnd()
  if modulus.len > MaxModulusLen:
    raise unsupported("RSA with more than " & $(MaxModulusLen * 8) & " bits")
  if exponent == "\x01" or exponent.len > modulus.len:
    # With the exponent 1 anybody can write a signature. A long one only costs time.
    raise syntaxError(exponentValue.whole.a, "an RSA exponent out of range")
  result = PublicKey(kind: kkRsa, modulus: modulus, exponent: exponent)

func readEcKey(curveOid, point: string): PublicKey =
  var curve, coordinateLen: int
  case curveOid
  of P256Oid:
    curve = EC_secp256r1
    coordinateLen = 32
  of P384Oid:
    curve = EC_secp384r1
    coordinateLen = 48
  of P521Oid:
    curve = EC_secp521r1
    coordinateLen = 66
  else:
    raise unsupported("the elliptic curve " & curveOid)
  if point.len == 1 + coordinateLen and point[0] in Compressed:
    raise unsupported("an elliptic curve point in compressed form")
  if point.len != 1 + 2 * coordinateLen or point[0] != Uncompressed:
    raise syntaxError(0, "not a point of the key's elliptic curve")
  result = PublicKey(kind: kkEcdsa, curve: cint(curve), point: point)

func readPublicKey*(der: openArray[byte], limits = PdfLimits()): PublicKey =
  ## Reads the SubjectPublicKeyInfo of a certificate: an RSA key of up to 4,096 bits, or a point
  ## on one of the three curves. Whether the point lies on its curve shows only when a signature
  ## is checked: if not, every answer is false.
  ##
  ## Raises `PdfUnsupportedError` for any other kind of key, size, curve or way to write a
  ## point, and `PdfSyntaxError` for a damaged key. The offset of damage inside the BIT STRING
  ## that holds the key counts from the start of its content.
  var whole = initDerCursor(der, limits)
  var parts = whole.expect(der, DerSequence).enter
  whole.expectEnd()
  var algorithm = parts.expect(der, DerSequence).enter
  let key = parts.expect(der, DerBitString).readBitBytes(der)
  parts.expectEnd()
  let oid = algorithm.expect(der, DerOid).readOid(der)
  case oid
  of RsaKeyOid:
    result = readRsaKey(key)
  of EcKeyOid:
    let curve = algorithm.next(der)
    if curve.tag != DerOid:
      # Parameters written out can describe a curve on which signatures are easy to forge.
      raise unsupported("an elliptic curve without a name")
    result = readEcKey(curve.readOid(der), key)
  else:
    raise unsupported("the algorithm " & oid)

func kind*(key: PublicKey): KeyKind {.inline.} =
  ## Which kind of signature this key can check.
  key.kind

func modulusBits*(key: PublicKey): int =
  ## The size of an RSA key, or 0 for any other.
  result = 0
  if key.modulus.len > 0:
    result = 8 * (key.modulus.len - 1) + fastLog2(ord(key.modulus[0])) + 1

# Signatures

func checkDigest(kind: DigestKind, digest: openArray[byte]) =
  if digest.len != DigestLen[kind]:
    raise newException(
      PdfValueError, "a " & $kind & " digest cannot have " & $digest.len & " bytes"
    )

func hashClass(kind: DigestKind): ptr HashClass =
  {.cast(noSideEffect).}: # The tables are constants of the C code.
    result =
      case kind
      of dkSha1:
        addr sha1Vtable
      of dkSha256:
        addr sha256Vtable
      of dkSha384:
        addr sha384Vtable
      of dkSha512:
        addr sha512Vtable

func toBear(key: PublicKey): RsaPublicKey =
  ## Points into `key`, which must hold an RSA key and outlive the result.
  RsaPublicKey(
    n: cast[ptr byte](addr key.modulus[0]),
    nlen: csize_t(key.modulus.len),
    e: cast[ptr byte](addr key.exponent[0]),
    elen: csize_t(key.exponent.len),
  )

func fits(key: PublicKey, signature: openArray[byte]): bool =
  ## Whether this is an RSA key, and the signature as long as it wants, and so not empty.
  key.modulus.len > 0 and signature.len == key.modulus.len

func verifyPkcs1*(
    key: PublicKey, kind: DigestKind, digest, signature: openArray[byte]
): bool =
  ## Whether `signature` is the RSA signature (PKCS #1 v1.5) of `digest`. False for a key that is
  ## not RSA. A signature that names the hash function without the NULL behind it is right too, as
  ## RFC 4055 asks of a reader. openssl refuses it.
  ##
  ## Raises `PdfValueError` when `digest` does not have the length of its kind.
  checkDigest(kind, digest)
  result = false
  if key.fits(signature):
    let rsaKey = key.toBear
    let oid = DigestOid[kind]
    var signed: array[MaxDigestLen, byte]
    if rsaPkcs1VrfyGetDefault()(
      addr signature[0],
      csize_t(signature.len),
      addr oid[0],
      csize_t(digest.len),
      addr rsaKey,
      addr signed[0],
    ) == 1:
      result = signed.toOpenArray(0, digest.high) == digest

func verifyPss*(
    key: PublicKey,
    kind, maskKind: DigestKind,
    saltLen: int,
    digest, signature: openArray[byte],
): bool =
  ## Whether `signature` is the RSA signature (PSS) of `digest`. The signature's algorithm says
  ## which hash function made the mask (`maskKind`) and how many bytes of salt there are: another
  ## `saltLen`, or one that cannot be, gives false. So does a key that is not RSA.
  ##
  ## Raises `PdfValueError` when `digest` does not have the length of its kind.
  checkDigest(kind, digest)
  result = false
  if key.fits(signature):
    let rsaKey = key.toBear
    result =
      rsaPssVrfyGetDefault()(
        addr signature[0],
        csize_t(signature.len),
        hashClass(kind),
        hashClass(maskKind),
        addr digest[0],
        csize_t(saltLen),
          # A negative one is far too large here, and BearSSL refuses it.
        addr rsaKey,
      ) == 1

func isStrictPair(signature: openArray[byte]): bool =
  ## Whether an ECDSA signature is written in the one way that DER allows, with no number below 1.
  ## BearSSL also takes needless zeros and long lengths, and reads a negative number as a positive
  ## one, so that one signature would have several spellings. It takes a first number of 0 for a
  ## digest of zeros, by any key. How many numbers there are BearSSL checks itself.
  try:
    var whole = initDerCursor(signature)
    let pair = whole.next(signature)
    result = pair.isStrictDer(signature, DerSequence)
    var numbers = pair.enter
    while result and numbers.hasMore:
      result = numbers.next(signature).readUnsigned(signature) != "\0"
  except PdfError:
    result = false

func verifyEcdsa*(
    key: PublicKey, kind: DigestKind, digest, signature: openArray[byte]
): bool =
  ## Whether `signature`, a SEQUENCE of two INTEGERs in strict DER, is the ECDSA signature of
  ## `digest`. False for a key that is not on an elliptic curve. A digest longer than the numbers
  ## of the curve is cut, as the standard says.
  ##
  ## Raises `PdfValueError` when `digest` does not have the length of its kind.
  checkDigest(kind, digest)
  result = false
  if key.kind == kkEcdsa and isStrictPair(signature):
    let ecKey = EcPublicKey(
      curve: key.curve,
      q: cast[ptr byte](addr key.point[0]),
      qlen: csize_t(key.point.len),
    )
    result =
      ecdsaVrfyAsn1GetDefault()(
        ecGetDefault(),
        addr digest[0],
        csize_t(digest.len),
        addr ecKey,
        addr signature[0],
        csize_t(signature.len),
      ) == 1
