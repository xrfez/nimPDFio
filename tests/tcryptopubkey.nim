## Checks answers about signatures against Wycheproof's vectors in tests/data/wycheproof and, for
## what those lack, against the ones in tests/data/signatures, made with openssl or by hand; and
## odd keys and arguments against what `pubkey` says of them.
##
## Each of these was removed alone, and the block named failed:
## the limit of 4,096 bits, an unknown algorithm or curve, a curve without a name, a compressed
## point: `unsupportedKeys`; the end of the key, of its two parts, of the RSA key inside and of its
## numbers, an exponent of 1 or longer than the modulus: `damagedKeys`; the length and the first
## byte of a point: `damagedPoints`; comparing the digest that PKCS #1 gives, strict DER and
## refusing negative numbers in an ECDSA signature: `vectors`; the length of an RSA signature:
## `vectors`, at the empty one; that a key is RSA or on a curve at all: `otherKindOfKey`; the length
## of a digest: `digestLengths`; the bits of a modulus in its first byte, and that only RSA has one:
## `sizes`; refusing a number 0: `zeroDigest`. `noCWithoutTheModule` failed when
## the root imported the module. BearSSL itself refuses lengths of salt that cannot be, and RSA
## signatures of another wrong length.

import std/[assertions, json, os, osproc, strutils, tables, tempfiles]
import checksums/[sha1, sha2]
import nimPDFio/[limits, objects]
import nimPDFio/crypto/pubkey
import ./fuzz/[fpubkey, fsignder]

const
  Root = currentSourcePath().parentDir.parentDir
  Data = Root / "tests/data"
  Files = {
    "signatures/rsa_pkcs1.json": scPkcs1,
    "signatures/rsa_pss.json": scPss,
    "signatures/ecdsa.json": scEcdsa,
    "wycheproof/rsa_signature_2048_sha256_test.json": scPkcs1,
    "wycheproof/rsa_signature_3072_sha384_test.json": scPkcs1,
    "wycheproof/rsa_signature_4096_sha512_test.json": scPkcs1,
    "wycheproof/rsa_pss_2048_sha1_mgf1_20_test.json": scPss,
    "wycheproof/rsa_pss_2048_sha256_mgf1_32_test.json": scPss,
    "wycheproof/rsa_pss_3072_sha256_mgf1_32_test.json": scPss,
    "wycheproof/rsa_pss_4096_sha512_mgf1_32_test.json": scPss,
    "wycheproof/rsa_pss_misc_test.json": scPss,
    "wycheproof/ecdsa_secp256r1_sha256_test.json": scEcdsa,
    "wycheproof/ecdsa_secp384r1_sha384_test.json": scEcdsa,
    "wycheproof/ecdsa_secp521r1_sha512_test.json": scEcdsa,
  }

type Vector = object ## One signature of a file, with what the file says of it.
  file, comment, expected: string
  id: int
  call: Case

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc digestOf(kind: DigestKind, message: string): string =
  result = ""
  case kind
  of dkSha1:
    for b in Sha1Digest(secureHash(message)):
      result.add char(b)
  of dkSha256:
    for c in Sha_256.secureHash(message):
      result.add c
  of dkSha384:
    for c in Sha_384.secureHash(message):
      result.add c
  of dkSha512:
    for c in Sha_512.secureHash(message):
      result.add c

proc readVectors(file: string, scheme: Scheme): seq[Vector] =
  result = @[]
  for group in parseFile(Data / file)["testGroups"]:
    let kind = parseEnum[DigestKind](group["sha"].getStr)
    var call =
      Case(scheme: scheme, kind: kind, key: parseHexStr(group["publicKeyDer"].getStr))
    if scheme == scPss:
      call.maskKind = parseEnum[DigestKind](group["mgfSha"].getStr)
      call.saltLen = group["sLen"].getInt
    for test in group["tests"]:
      call.digest = kind.digestOf(parseHexStr(test["msg"].getStr))
      call.signature = parseHexStr(test["sig"].getStr)
      result.add Vector(
        file: file,
        id: test["tcId"].getInt,
        comment: test["comment"].getStr,
        expected: test["result"].getStr,
        call: call,
      )

proc allVectors(): seq[Vector] =
  result = @[]
  for (file, scheme) in Files:
    result.add readVectors(file, scheme)

proc firstValid(scheme: Scheme, keyPart = ""): Case =
  ## The first right signature by a key that holds these bytes.
  result = Case()
  for v in allVectors():
    if v.call.scheme == scheme and v.expected == "valid" and keyPart in v.call.key:
      return v.call
  doAssert false, "no such vector"

proc answer(c: Case): bool =
  c.verify(readPublicKey(c.key.bytes))

template refusedKey(words: string, key: string, error: typedesc = PdfSyntaxError) =
  ## The key raises this error, with these words.
  var said = ""
  try:
    discard readPublicKey(key.bytes)
  except error as e:
    said = e.msg
  doAssert said.len > 0, "accepted: " & key.toHex
  doAssert words in said, "expected '" & words & "', got '" & said & "'"

func rsaKey(numbers: varargs[string]): string =
  ## A SubjectPublicKeyInfo of an RSA key that holds these INTEGERs.
  let algorithm = tlv(0x30, hex"06 09 2a 86 48 86 f7 0d 01 01 01", hex"05 00")
  tlv(0x30, algorithm, tlv(0x03, "\0", tlv(0x30, numbers)))

func ecKey(curve, point: string): string =
  ## A SubjectPublicKeyInfo of a key on a curve, whose parameters are given as DER.
  tlv(0x30, tlv(0x30, hex"06 07 2a 86 48 ce 3d 02 01", curve), tlv(0x03, "\0", point))

const
  P256 = hex"06 08 2a 86 48 ce 3d 03 01 07"
  Modulus = "\0\xc1" & repeat('\x11', 127)
  E65537 = hex"02 03 01 00 01"

block vectors:
  var count = initCountTable[string]()
  for v in allVectors():
    let right = v.call.answer
    let name = v.file & " " & $v.id & ", " & v.comment
    count.inc v.expected
    case v.expected
    of "valid":
      doAssert right, "refused: " & name
    of "invalid":
      doAssert not right, "accepted: " & name
    else:
      # Only the hash function named without a NULL: right here, refused by openssl.
      doAssert v.comment == "Missing NULL in the ASN encoding", "not known: " & name
      doAssert right, "refused: " & name
  doAssert count["valid"] == 108 and count["invalid"] == 277 and count["acceptable"] == 3,
    "vectors are missing: " & $count

block unsupportedKeys:
  let keys = parseFile(Data / "signatures/refused_keys.json")
  for (name, words) in {
    "rsa4097": "RSA with more than 4096 bits",
    "secp256k1": "the elliptic curve 1.3.132.0.10",
    "explicitP256": "an elliptic curve without a name",
    "compressedP256": "in compressed form",
    "ed25519": "the algorithm 1.3.101.112",
    "rsaPss": "the algorithm 1.2.840.113549.1.1.10",
  }:
    refusedKey words, parseHexStr(keys[name].getStr), PdfUnsupportedError

block damagedKeys:
  for size in 0 ..< 60:
    refusedKey "", firstValid(scEcdsa).key.substr(0, size - 1)
  let good = rsaKey(tlv(2, Modulus), E65537)
  doAssert readPublicKey(good.bytes).kind == kkRsa
  refusedKey "", good & "\0"
  refusedKey "", tlv(0x30, good.substr(3), hex"05 00")
  refusedKey "", rsaKey(tlv(2, Modulus), E65537, E65537)
  let algorithm = tlv(0x30, hex"06 09 2a 86 48 86 f7 0d 01 01 01", hex"05 00")
  refusedKey "",
    tlv(0x30, algorithm, tlv(0x03, "\0", tlv(0x30, tlv(2, Modulus), E65537), "\0"))
  refusedKey "negative", rsaKey(tlv(2, Modulus.substr(1)), E65537)
  refusedKey "exponent", rsaKey(tlv(2, Modulus), hex"02 01 01")
  refusedKey "exponent", rsaKey(tlv(2, Modulus), tlv(2, "\1" & Modulus.substr(1)))

block sizes:
  for (first, bits) in {"\0\xc1": 1024, "\0\x80": 1024, "\x7f": 1023, "\x01": 1017}:
    let key = rsaKey(tlv(2, first & repeat('\x11', 127)), E65537)
    doAssert readPublicKey(key.bytes).modulusBits == bits
  doAssert readPublicKey(firstValid(scEcdsa).key.bytes).modulusBits == 0
  doAssert PublicKey().modulusBits == 0

block damagedPoints:
  let point = firstValid(scEcdsa, P256).key[^65 ..^ 1]
  doAssert readPublicKey(ecKey(P256, point).bytes).kind == kkEcdsa
  refusedKey "not a point", ecKey(P256, "")
  refusedKey "not a point", ecKey(P256, "\0")
  refusedKey "not a point", ecKey(P256, point.substr(0, 63))
  refusedKey "not a point", ecKey(P256, point & "\0")
  refusedKey "not a point", ecKey(P256, "\x06" & point.substr(1))

block pointOffTheCurve:
  var call = firstValid(scEcdsa)
  doAssert call.answer
  call.key[^1] = char(ord(call.key[^1]) xor 1)
  doAssert not call.answer

block exponentOne:
  # With this exponent the padded digest is its own signature.
  let digest = dkSha256.digestOf("nimPDFio")
  let named = hex"30 31 30 0d 06 09 60 86 48 01 65 03 04 02 01 05 00 04 20" & digest
  let forged = "\0\1" & repeat('\xff', 128 - 3 - named.len) & "\0" & named
  refusedKey "exponent", rsaKey(tlv(2, Modulus), hex"02 01 01")
  let key = readPublicKey(rsaKey(tlv(2, Modulus), E65537).bytes)
  doAssert not key.verifyPkcs1(dkSha256, digest.bytes, forged.bytes)

block otherKindOfKey:
  let rsa = firstValid(scPkcs1)
  let ec = firstValid(scEcdsa)
  for scheme in Scheme:
    for c in [rsa, ec]:
      var call = c
      call.scheme = scheme
      doAssert call.answer == (c.scheme == scheme)
      doAssert not call.verify(PublicKey()), "a key that was never read"
      call.signature = ""
      doAssert not call.verify(PublicKey())

block saltLengths:
  var call = firstValid(scPss)
  let right = call.saltLen
  for salt in [right, -1, int.low, int.high, right + 1, 4096]:
    call.saltLen = salt
    doAssert call.answer == (salt == right), $salt

block digestLengths:
  for (_, scheme) in Files:
    var call = firstValid(scheme)
    let digest = call.digest
    for wrong in ["", digest.substr(1), digest & "\0"]:
      call.digest = wrong
      doAssertRaises PdfValueError:
        discard call.answer

block zeroDigest:
  # A digest of zeros is the one that r = 0 could fit.
  var call = firstValid(scEcdsa)
  call.digest = repeat('\0', call.digest.len)
  for (r, s) in {"\0": "\1", "\0": "\0", "\1": "\1"}:
    call.signature = tlv(0x30, tlv(2, r), tlv(2, s))
    doAssert not call.answer

block fuzzInputs:
  for v in allVectors():
    checkPubkey(v.call.toInput)
  for input in ["", "\0\0\0\0\0", "\0\0\0\0\0\0", "\2\3\1\xff\xff\xff\x30"]:
    checkPubkey(input)

proc compiledFiles(module: string): string =
  ## The C files that a program compiles which imports only this module of src/.
  let cache = createTempDir("pubkey", "")
  defer:
    removeDir(cache)
  let command = [
    getCurrentCompilerExe(),
    "c",
    "--compileOnly",
    "--hints:off",
    "--warnings:off",
    "--nimcache:" & cache,
    Root / "src" / module & ".nim",
  ]
  let (output, code) = execCmdEx(quoteShellCommand(command))
  doAssert code == 0, output
  result = ""
  for entry in parseFile(cache / module.extractFilename & ".json")["compile"]:
    result.add entry[0].getStr & "\n"

block noCWithoutTheModule:
  doAssert "bearssl" in compiledFiles("nimPDFio/crypto/pubkey")
  for module in ["nimPDFio", "nimPDFio/reader"]:
    let files = compiledFiles(module)
    doAssert "system.nim" in files, "no list of files"
    doAssert "bearssl" notin files, module & " compiles BearSSL:\n" & files

when defined(fuzzSeeds):
  import std/syncio
  createDir(paramStr(1))
  for v in allVectors():
    writeFile(paramStr(1) / v.file.splitFile.name & "-" & $v.id, v.call.toInput)
