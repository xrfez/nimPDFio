## Checks the arithmetic of protected files on arbitrary bytes: only the errors it documents, a
## status that agrees with the input, and data that survives being encrypted and decrypted.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## The seeds are the files of tests/tcryptostandard.nim: build that with -d:fuzzSeeds and run it
## with a corpus directory.

import std/[assertions, hashes, importutils, options]
import nimPDFio/[limits, objects]
import nimPDFio/codecs/decoded
import nimPDFio/crypto/standard

type Reader = object
  ## Takes values off the front of the fuzzer's bytes; zeros past their end.
  data: string
  pos: int

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc number(r: var Reader): int =
  result = 0
  if r.pos < r.data.len:
    result = ord(r.data[r.pos])
    inc r.pos

proc text(r: var Reader): string =
  ## A length byte and as many bytes, or those there are.
  let size = min(r.number, r.data.len - r.pos)
  result = r.data.substr(r.pos, r.pos + size - 1)
  r.pos += size

proc seedOf*(e: EncryptParams, password, data: string): string =
  ## Bytes that `checkCrypto` reads back as these parameters, this password and this data.
  result = ""
  for n in [e.r, e.v, e.keyBits and 255, ord(e.encryptMetadata)]:
    result.add char(n)
  for shift in [0, 8, 16, 24]:
    result.add char((e.p shr shift) and 0xff)
  for s in [e.o, e.u, e.oe, e.ue, e.perms, e.id0, password]:
    result.add char(s.len)
    result.add s
  result.add data

proc checkFault(output: Decoded, size: int) =
  ## The status fits an input of `size` bytes encrypted with AES.
  case output.status
  of dsWhole:
    doAssert output.offset == 0
    doAssert size == 0 or size mod 16 == 0 and size - 16 - output.data.len in 1 .. 16
  of dsCut:
    doAssert output.offset == size and (size == 16 or size mod 16 != 0)
    doAssert output.data.len == max(0, size div 16 - 1) * 16
  of dsDamaged:
    doAssert output.offset == size - 16 and output.data.len == size - 16

proc checkCiphers(key: FileKey, keyLen: int, data: string) {.raises: [].} =
  ## Each method gives a result, or refuses a key of the wrong length, whatever `data` holds.
  let num = int32(data.len * 7919)
  let gen = uint16(data.len)
  var iv: array[16, byte]
  for i in 0 ..< min(iv.len, data.len):
    iv[i] = byte(data[i])
  for m in CryptMethod:
    let works =
      case m
      of cmIdentity, cmRc4:
        true
      of cmAesV2:
        keyLen >= 11
      of cmAesV3:
        keyLen == 32
    try:
      let output = key.decryptChecked(m, num, gen, data.bytes)
      doAssert works, $m & " took a key of " & $keyLen
      doAssert key.decrypt(m, num, gen, data.bytes) == output.data
      if m in {cmAesV2, cmAesV3}:
        output.checkFault(data.len)
      else:
        doAssert output.status == dsWhole and output.data.len == data.len
      let again = key.encrypt(m, num, gen, data.bytes, iv)
      doAssert key.decryptChecked(m, num, gen, again.bytes) == Decoded(data: data), $m
    except PdfUnsupportedError:
      doAssert not works, $m & " refused a key of " & $keyLen

proc checkCrypto*(input: string) {.raises: [].} =
  ## Reads parameters, a password and data off `input`, and tries all of them.
  privateAccess(FileKey)
  var r = Reader(data: input)
  var e = EncryptParams(r: r.number, v: r.number, keyBits: r.number)
  e.encryptMetadata = r.number mod 2 == 1
  var p = 0'u32
  for shift in [0, 8, 16, 24]:
    p = p or (uint32(r.number) shl shift)
  e.p = cast[int32](p)
  e.o = r.text
  e.u = r.text
  e.oe = r.text
  e.ue = r.text
  e.perms = r.text
  e.id0 = r.text
  let password = r.text
  let data = r.data.substr(r.pos)
  discard e.permissions
  # The hash of revision 6 takes a thousand times as long as everything else. All but one in 32
  # of its inputs go through revision 5, which differs in nothing but the hash.
  if e.r == 6 and hash(input) mod 32 != 0:
    e.r = 5
  try:
    let key = e.fileKey(password)
    if key.isSome:
      key.get.checkCiphers(key.get.bytes.len, data)
  except PdfError:
    discard
  # A key no password leads to, so that the ciphers run whatever the parameters are.
  const KeyLens = [5, 8, 10, 11, 16, 32]
  let keyLen = KeyLens[data.len mod KeyLens.len]
  var key = FileKey(bytes: password)
  key.bytes.setLen keyLen
  key.checkCiphers(keyLen, data)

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
    checkCrypto(input)
    result = 0
