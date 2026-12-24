## The arithmetic of PDF files protected by a password (the standard security handler): from a
## password to the key of the file, and with it from encrypted strings and streams to plain ones
## and back. Everything here works on bytes: reading the /Encrypt dictionary, and leaving alone
## what is never encrypted in a file, is up to the caller.

import std/[options, sequtils, strutils, unicode]
from std/strbasics import add
import checksums/[md5, sha2]
import nimcrypto/[bcmode, rijndael]
import ../[limits, objects, textstring]
import ../codecs/decoded
import ./rc4

const AesBlock* = 16 ## Bytes in an AES block, and in an initialization vector.

type
  AesIv* = array[AesBlock, byte] ## An initialization vector of AES.

  CryptMethod* = enum ## How a string or a stream is encrypted.
    cmIdentity ## Not at all.
    cmRc4 ## /V2, and everything in a file whose /V is below 4.
    cmAesV2 ## AES with 128 bits.
    cmAesV3 ## AES with 256 bits.

  EncryptParams* = object ## The /Encrypt dictionary and the first /ID as plain values.
    v*, r*: int ## /V and /R. Revisions 2 to 6 are known.
    keyBits*: int
      ## /Length. Only read when `r` is 3 and `v` is 2 or 3: elsewhere the other two say it.
    p*: int32 ## /P, see `permissions`.
    o*, u*, oe*, ue*, perms*: string ## The entries of these names, decoded.
    id0*: string ## The first string of /ID in the trailer, empty without one.
    encryptMetadata*: bool = true ## /EncryptMetadata, which is true when it is missing.

  PasswordKind* = enum ## What a password that opened a file is in it.
    pkUser ## Opens the file, within its `permissions`.
    pkOwner ## Opens the file without restrictions.

  FileKey* = object ## The key of a file, from `fileKey`.
    bytes: string ## 5 to 16 bytes, or 32 for revisions 5 and 6.
    password*: PasswordKind ## `pkOwner` when the password is both.
    permsAgree*: bool
      ## Whether /P and /EncryptMetadata are what the file was protected with. False means that
      ## /Perms is missing, damaged or says something else, or that these entries were changed.
      ## Always true for revisions 2 to 4, where a change would make every password fail.

  Permission* = enum
    ## What the owner of a file allows those who open it with the user password. The library
    ## tells it and enforces nothing.
    pmPrint
    pmModify ## Changes that no other permission names.
    pmCopy ## Taking out text and graphics.
    pmAnnotate ## Annotations, and filling in form fields.
    pmFillForms ## Filling in form fields, also without `pmAnnotate`.
    pmAccessibility ## Taking out text for accessibility.
    pmAssemble ## Inserting, rotating and deleting pages, also without `pmModify`.
    pmPrintFine ## Printing at full quality. `pmPrint` alone allows a coarse print.

const
  PermissionBits: array[Permission, int] = [2, 3, 4, 5, 8, 9, 10, 11]
  PasswordPadding =
    "\x28\xBF\x4E\x5E\x4E\x75\x8A\x41\x64\x00\x4E\x56\xFF\xFA\x01\x08" &
    "\x2E\x2E\x00\xB6\xD0\x68\x3E\x80\x2F\x0C\xA9\xFE\x64\x53\x69\x7A"
  OldEntryLen = 32 ## /O and /U up to revision 4.
  EntryLen = 48 ## /O and /U from revision 5: a hash and the two salts below.
  HashLen = 32
  CheckSalt = 32 .. 39 ## Goes into the hash that tells whether a password fits.
  KeySalt = 40 .. 47 ## Goes into the hash that unlocks the file key.
  WrappedKeyLen = 32 ## /OE and /UE: the file key, encrypted.
  MaxPasswordLen = 127 ## Bytes of a password used from revision 5 on.

func permissions*(e: EncryptParams): set[Permission] =
  ## The flags of /P as they stand. Revision 2 defines only the first four: there `pmPrint`
  ## stands for `pmPrintFine` too, `pmModify` for `pmAssemble`, `pmCopy` for `pmAccessibility`
  ## and `pmAnnotate` for `pmFillForms`, whatever the flags of those say.
  result = {}
  for permission, bit in PermissionBits:
    if ((e.p shr bit) and 1) == 1:
      result.incl permission

func unsupported(feature: string): ref PdfUnsupportedError =
  result = newException(PdfUnsupportedError, "unsupported PDF encryption: " & feature)
  result.feature = feature

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

func bytesAt[N: static int](
    s: string, start: int, size: typedesc[array[N, byte]]
): size =
  ## The `N` bytes of `s` from `start` on, which it must have.
  for i in 0 ..< N:
    result[i] = byte(s[start + i])

func addBytes(s: var string, data: openArray[byte]) =
  if data.len > 0:
    s.add data.toOpenArrayChar(0, data.high)

# AES in CBC mode, padding left to the callers. A key of 16 bytes means AES-128, one of 32
# AES-256.

func aesDecrypt[N: static int](
    key: array[N, byte], iv: AesIv, data: openArray[byte]
): string =
  ## Decrypts the whole blocks of `data`. Bytes after the last of them are left out.
  # nimcrypto's CBC mode, one block at a time. Release build, 100 MB, AES-128/256: 36/26 MB/s
  # decrypting and 45/28 encrypting. Its block calls (40/27) and ECB mode (39/28) also run
  # one block at a time and are not clearly faster.
  when N == 16:
    var mode: CBC[aes128]
  else:
    var mode: CBC[aes256]
  mode.init(key, iv)
  # nimcrypto asserts on a part of a block, and reads past it without assertions.
  let size = data.len - data.len mod AesBlock
  result = newString(size)
  mode.decrypt(data.toOpenArray(0, size - 1), result.toOpenArrayByte(0, size - 1))

func aesEncrypt[N: static int](
    key: array[N, byte], iv: AesIv, data: openArray[byte]
): string =
  ## Encrypts `data`, which must be whole blocks.
  when N == 16:
    var mode: CBC[aes128]
  else:
    var mode: CBC[aes256]
  mode.init(key, iv)
  result = newString(data.len)
  mode.encrypt(data, result.toOpenArrayByte(0, data.high))

func addLittle(s: var string, value: uint32, size: int) =
  for i in 0 ..< size:
    s.add char((value shr (8 * i)) and 0xff)

proc md5(data: string): string =
  result = newStringOfCap(16)
  result.addBytes toMD5(data)

proc sha(instance: ShaInstance, data: string): string =
  result = newStringOfCap(instance.digestLength)
  result.add secureHash(instance, data)

# Revisions 2 to 4: RC4 and MD5.

func padded(password: string): string =
  (password & PasswordPadding).substr(0, OldEntryLen - 1)

func rc4Rounds(key: string, data: string, rounds: openArray[int]): string =
  ## Applies RC4 once for each of `rounds`, with every byte of the key changed by its number.
  result = data
  for round in rounds:
    var changed = key
    for c in changed.mitems:
      c = char(ord(c) xor round)
    result = rc4(changed.bytes, result.bytes)

const
  LockRounds = toSeq(0 .. 19)
  UnlockRounds = toSeq(countdown(19, 0))

proc userKey(e: EncryptParams, password: string, keyLen: int): string =
  ## The file key, if `password` is the user's.
  var data = padded(password)
  data.add e.o.substr(0, OldEntryLen - 1)
  data.addLittle(cast[uint32](e.p), 4)
  data.add e.id0
  if e.r >= 4 and not e.encryptMetadata:
    data.add "\xff\xff\xff\xff"
  result = md5(data).substr(0, keyLen - 1)
  if e.r >= 3:
    for _ in 1 .. 50:
      result = md5(result).substr(0, keyLen - 1)

proc fits(e: EncryptParams, key: string): bool =
  ## Whether `key` is the file key, which /U tells.
  if e.r == 2:
    result = e.u.substr(0, OldEntryLen - 1) == rc4(key.bytes, PasswordPadding.bytes)
  else:
    # The second half of /U is arbitrary.
    result =
      e.u.substr(0, 15) == rc4Rounds(key, md5(PasswordPadding & e.id0), LockRounds)

proc userPassword(e: EncryptParams, owner: string, keyLen, hashed: int): string =
  ## The user password that /O holds, if `owner` is the owner's. `hashed` is how many bytes of a
  ## hash go into the next.
  var key = md5(padded(owner))
  if e.r >= 3:
    for _ in 1 .. 50:
      key = md5(key.substr(0, hashed - 1))
  key.setLen keyLen
  let locked = e.o.substr(0, OldEntryLen - 1)
  result =
    if e.r == 2:
      rc4(key.bytes, locked.bytes)
    else:
      rc4Rounds(key, locked, UnlockRounds)

proc unlockOld(e: EncryptParams, password: string, keyLen: int): Option[FileKey] =
  ## For revisions 2 to 4.
  result = none(FileKey)
  # The standard hashes all 16 bytes; qpdf and files made like its own hash as many as the key
  # has. Both are tried, as /U tells whether the outcome is right.
  for hashed in [16, keyLen]:
    if result.isNone:
      let key = e.userKey(e.userPassword(password, keyLen, hashed), keyLen)
      if e.fits(key):
        result = some(FileKey(bytes: key, password: pkOwner, permsAgree: true))
  if result.isNone:
    let key = e.userKey(password, keyLen)
    if e.fits(key):
      result = some(FileKey(bytes: key, password: pkUser, permsAgree: true))

# Revisions 5 and 6: AES-256 and SHA-2.

proc hardenedHash(password, salt, user: string): string =
  ## The hash of revision 6: at least 64 rounds, and at most 287, as no byte is above 255.
  result = sha(Sha_256, password & salt & user)
  var round = 0
  var last = 0
  while round < 64 or last > round - 32:
    let mixed = aesEncrypt(
      result.bytesAt(0, array[16, byte]),
      result.bytesAt(16, AesIv),
      repeat(password & result & user, 64).bytes,
    )
    # The first 16 bytes as one number, modulo 3: 256 leaves 1, so their sum will do.
    var sum = 0
    for i in 0 ..< 16:
      sum += ord(mixed[i])
    result = sha([Sha_256, Sha_384, Sha_512][sum mod 3], mixed)
    last = ord(mixed[^1])
    inc round
  result.setLen HashLen

proc hash(e: EncryptParams, password, salt, user: string): string =
  if e.r == 5:
    result = sha(Sha_256, password & salt & user)
  else:
    result = hardenedHash(password, salt, user)

proc unwrap(e: EncryptParams, password, entry, wrapped, user: string): string =
  ## The file key out of `wrapped` (/OE or /UE), if `password` fits `entry` (/O or /U). Empty if
  ## it does not, or if one of them is too short.
  result = ""
  if entry.len >= EntryLen and wrapped.len >= WrappedKeyLen:
    let check = e.hash(password, entry[CheckSalt], user)
    if check == entry.substr(0, HashLen - 1):
      let key = e.hash(password, entry[KeySalt], user)
      result = aesDecrypt(
        key.bytesAt(0, array[32, byte]),
        default(AesIv),
        wrapped.toOpenArrayByte(0, WrappedKeyLen - 1),
      )

func permsAgree(e: EncryptParams, key: string): bool =
  ## Whether /Perms holds the same /P and /EncryptMetadata as the dictionary.
  let plain = aesDecrypt(key.bytesAt(0, array[32, byte]), default(AesIv), e.perms.bytes)
  var expected = ""
  expected.addLittle(cast[uint32](e.p), 4)
  expected.add "\xff\xff\xff\xff"
  expected.add(if e.encryptMetadata: 'T' else: 'F')
  expected.add "adb"
  result = plain.startsWith(expected)

proc unlockNew(e: EncryptParams, password: string): Option[FileKey] =
  ## For revisions 5 and 6.
  result = none(FileKey)
  let used = password.substr(0, MaxPasswordLen - 1)
  var kind = pkOwner
  var key = e.unwrap(used, e.o, e.oe, e.u.substr(0, EntryLen - 1))
  if key.len == 0:
    kind = pkUser
    key = e.unwrap(used, e.u, e.ue, "")
  if key.len > 0:
    result = some(FileKey(bytes: key, password: kind, permsAgree: e.permsAgree(key)))

# Both.

func inDocEncoding(password: string): string =
  ## `password` in PDFDocEncoding. Text that encoding lacks becomes UTF-16, which fits no file,
  ## and what cannot be PDF text at all stays as it is.
  try:
    result = encodeTextString(password)
  except PdfValueError:
    result = password

func prepared(password: string): string =
  ## The two mappings of SASLprep (RFC 4013): any space becomes U+0020, and characters that show
  ## nothing go. Its normalization (NFKC) and its refusals are left out.
  result = ""
  for r in password.runes:
    case int(r)
    of 0xa0, 0x1680, 0x2000 .. 0x200b, 0x202f, 0x205f, 0x3000:
      result.add ' '
    of 0xad,
        0x34f,
        0x1806,
        0x180b .. 0x180d,
        0x200c,
        0x200d,
        0x2060,
        0xfe00 .. 0xfe0f,
        0xfeff:
      discard
    else:
      result.add r

func keyLength(e: EncryptParams): int =
  ## The bytes of the file key.
  case e.r
  of 2:
    result = 5
  of 3, 4:
    let bits =
      case e.v
      of 1: 40
      of 4: 128
      else: e.keyBits
    if bits notin 40 .. 128 or bits mod 8 != 0:
      raise unsupported("a key of " & $bits & " bits")
    result = bits div 8
  of 5, 6:
    result = 32
  else:
    raise unsupported("revision " & $e.r)

func shortEntry(e: EncryptParams): string =
  ## The first entry with too few bytes to try a password on, or an empty string.
  result = ""
  let (entryLen, userLen, wrappedLen) =
    case e.r
    of 2:
      (OldEntryLen, OldEntryLen, 0)
    of 3, 4:
      (OldEntryLen, 16, 0)
    else:
      (EntryLen, EntryLen, WrappedKeyLen)
  for (name, have, need) in [
    ("/O", e.o.len, entryLen),
    ("/U", e.u.len, userLen),
    ("/OE", e.oe.len, wrappedLen),
    ("/UE", e.ue.len, wrappedLen),
  ]:
    if result.len == 0 and have < need:
      result = name

proc fileKey*(e: EncryptParams, password: string): Option[FileKey] =
  ## The key of a file that `password` opens, as its owner's or its user's password, or none
  ## when it is neither. Many files open with the empty password.
  ##
  ## Give the password as UTF-8. It is tried the way the revision asks for: in PDFDocEncoding up
  ## to revision 4 (32 bytes count), from revision 5 on as UTF-8 (127 bytes count) with spaces of
  ## every kind made plain and invisible characters taken out. Then its bytes are tried as they
  ## are. From revision 5 on, characters with more than one spelling in Unicode must be spelled
  ## as they were when the file was made: nothing is normalized.
  ##
  ## Raises `PdfUnsupportedError` for an unknown revision or an impossible key length, and
  ## `PdfError` when the password does not fit and an entry is too short to be sure of that.
  let keyLen = e.keyLength
  let usual =
    if e.r <= 4:
      inDocEncoding(password)
    else:
      prepared(password)
  var spellings = @[usual]
  if password != usual:
    spellings.add password
  result = none(FileKey)
  for spelling in spellings:
    if result.isNone:
      result =
        if e.r <= 4:
          e.unlockOld(spelling, keyLen)
        else:
          e.unlockNew(spelling)
  if result.isNone:
    let short = e.shortEntry
    if short.len > 0:
      raise newException(PdfError, "damaged PDF encryption: " & short & " is too short")

# Strings and streams.

proc objectKey(k: FileKey, m: CryptMethod, num: int32, gen: uint16): string =
  ## The key for one object. Raises `PdfUnsupportedError` when the method cannot work with a file
  ## key of this length.
  if m == cmAesV3:
    if k.bytes.len != 32:
      raise unsupported("AES-256 with a key of " & $(8 * k.bytes.len) & " bits")
    result = k.bytes
  else:
    let size = min(k.bytes.len + 5, 16)
    if m == cmAesV2 and size < 16:
      raise unsupported("AES-128 with a key of " & $(8 * k.bytes.len) & " bits")
    var data = k.bytes
    data.addLittle(cast[uint32](num), 3)
    data.addLittle(gen, 2)
    if m == cmAesV2:
      data.add "sAlT"
    result = md5(data).substr(0, size - 1)

func paddingLen(data: string): int =
  ## The bytes of padding at the end of `data`, each of which holds their number. 0 if they do
  ## not.
  result = ord(data[^1])
  if result > AesBlock:
    result = 0
  for i in 1 .. result:
    if ord(data[^i]) != result:
      return 0

func decryptAes[N: static int](key: array[N, byte], data: openArray[byte]): Decoded =
  result = Decoded(status: dsCut, offset: data.len)
  if data.len == 0:
    result = Decoded()
  elif data.len >= 2 * AesBlock:
    var iv: AesIv
    for i in 0 ..< AesBlock:
      iv[i] = data[i]
    result.data = aesDecrypt(key, iv, data.toOpenArray(AesBlock, data.high))
    if data.len mod AesBlock == 0:
      let padding = paddingLen(result.data)
      if padding > 0:
        result = Decoded(data: move(result.data))
        result.data.setLen(result.data.len - padding)
      else:
        result.status = dsDamaged
        result.offset = data.len - AesBlock

proc decryptChecked*(
    k: FileKey, m: CryptMethod, num: int32, gen: uint16, data: openArray[byte]
): Decoded =
  ## Decrypts a string or a stream of object `num` `gen`, and tells what was wrong with it. Only
  ## AES can show a fault. Data that does not end with a whole block is cut: its whole blocks
  ## are given, without looking for padding. When the last block does not end with padding, the
  ## data is damaged there, and all of it is given. No bytes at all are an empty string.
  ##
  ## Raises `PdfUnsupportedError` when the key of the file is too short or too long for `m`.
  case m
  of cmIdentity:
    result = Decoded()
    result.data.addBytes data
  of cmRc4:
    result = Decoded(data: rc4(k.objectKey(m, num, gen).bytes, data))
  of cmAesV2:
    result = decryptAes(k.objectKey(m, num, gen).bytesAt(0, array[16, byte]), data)
  of cmAesV3:
    result = decryptAes(k.objectKey(m, num, gen).bytesAt(0, array[32, byte]), data)

proc decrypt*(
    k: FileKey, m: CryptMethod, num: int32, gen: uint16, data: openArray[byte]
): string =
  ## The data of `decryptChecked`, without a word on what was wrong.
  result = decryptChecked(k, m, num, gen, data).data

func encryptAes[N: static int](
    key: array[N, byte], iv: AesIv, data: openArray[byte]
): string =
  let padding = AesBlock - data.len mod AesBlock
  var plain = newStringOfCap(data.len + padding)
  plain.addBytes data
  for _ in 1 .. padding:
    plain.add char(padding)
  result = newStringOfCap(AesBlock + plain.len)
  result.addBytes iv
  result.add aesEncrypt(key, iv, plain.bytes)

proc encrypt*(
    k: FileKey,
    m: CryptMethod,
    num: int32,
    gen: uint16,
    data: openArray[byte],
    iv: array[16, byte],
): string =
  ## Encrypts a string or a stream of object `num` `gen`. AES starts from `iv` and writes it in
  ## front of the data: give 16 random bytes, new ones for each call. The other methods ignore
  ## them.
  ##
  ## Raises `PdfUnsupportedError` when the key of the file is too short or too long for `m`.
  case m
  of cmIdentity:
    result = ""
    result.addBytes data
  of cmRc4:
    result = rc4(k.objectKey(m, num, gen).bytes, data)
  of cmAesV2:
    result = encryptAes(k.objectKey(m, num, gen).bytesAt(0, array[16, byte]), iv, data)
  of cmAesV3:
    result = encryptAes(k.objectKey(m, num, gen).bytesAt(0, array[32, byte]), iv, data)
