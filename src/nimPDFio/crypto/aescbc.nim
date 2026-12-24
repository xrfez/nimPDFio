## AES in CBC mode, over the nimcrypto package. A key of 16 bytes means AES-128, one of 32
## AES-256. Padding is the caller's business.
##
## nimcrypto's cipher computes four blocks at a time, yet its own CBC mode uses one of them. On
## 64-bit machines decryption here runs nimcrypto's private steps on all four, which is about
## four times as fast. Encryption cannot: each block needs the one before it.

import std/importutils
import nimcrypto/[bcmode, utils]
import nimcrypto/rijndael {.all.}

const
  AesBlock* = 16 ## Bytes in a block, and in an initialization vector.
  FourBlocks = 4 * AesBlock

type AesIv* = array[AesBlock, byte] ## An initialization vector.

when sizeof(int) == 8:
  func decryptFour[T](cipher: T, input: openArray[byte], output: var openArray[byte]) =
    ## Decrypts four blocks, each on its own: nimcrypto's `decrypt` with every lane in use.
    privateAccess(T)
    var words {.noinit.}: array[16, uint32]
    for i in 0 .. 15:
      words[i] = leLoad32(input, 4 * i)
    var q {.noinit.}: array[8, uint64]
    for i in 0 .. 3:
      interleaveIn(q[i], q[i + 4], words.toOpenArray(4 * i, 4 * i + 3))
    ortho(q)
    addRoundKey(q, cipher.skey, 8 * cipher.nr)
    for round in countdown(cipher.nr - 1, 0):
      invShiftRows(q)
      bitsliceInvSbox(q)
      addRoundKey(q, cipher.skey, 8 * round)
      if round > 0:
        invMixColumns(q)
    ortho(q)
    for i in 0 .. 3:
      interleaveOut(words.toOpenArray(4 * i, 4 * i + 3), q[i], q[i + 4])
    for i in 0 .. 15:
      leStore32(output, 4 * i, words[i])

  func decryptBlocks[T](
      key: openArray[byte], iv: AesIv, data: openArray[byte], output: var string
  ) =
    var cipher: T
    cipher.init(key)
    let fours = data.len - data.len mod FourBlocks
    for at in countup(0, fours - 1, FourBlocks):
      cipher.decryptFour(
        data.toOpenArray(at, at + FourBlocks - 1),
        output.toOpenArrayByte(at, at + FourBlocks - 1),
      )
    if fours < data.len:
      var rest, plain: array[FourBlocks, byte]
      for i in fours ..< data.len:
        rest[i - fours] = data[i]
      cipher.decryptFour(rest, plain)
      for i in fours ..< data.len:
        output[i] = char(plain[i - fours])
    # What chains the blocks: each was mixed with the encrypted one before it.
    for i in 0 ..< AesBlock:
      output[i] = char(byte(output[i]) xor iv[i])
    for i in AesBlock ..< data.len:
      output[i] = char(byte(output[i]) xor data[i - AesBlock])
else:
  func decryptBlocks[T](
      key: openArray[byte], iv: AesIv, data: openArray[byte], output: var string
  ) =
    var mode: CBC[T]
    mode.init(key, iv)
    mode.decrypt(data, output.toOpenArrayByte(0, output.high))

func wholeBlocks(size: int): int =
  ## nimcrypto asserts on a part of a block, and reads past it without assertions.
  size - size mod AesBlock

func decryptWith[T](key: openArray[byte], iv: AesIv, data: openArray[byte]): string =
  let size = wholeBlocks(data.len)
  result = newString(size)
  if size > 0:
    decryptBlocks[T](key, iv, data.toOpenArray(0, size - 1), result)

func encryptWith[T](key: openArray[byte], iv: AesIv, data: openArray[byte]): string =
  let size = wholeBlocks(data.len)
  result = newString(size)
  if size > 0:
    var mode: CBC[T]
    mode.init(key, iv)
    mode.encrypt(data.toOpenArray(0, size - 1), result.toOpenArrayByte(0, size - 1))

func aesCbcDecrypt*(key: array[16, byte], iv: AesIv, data: openArray[byte]): string =
  ## Decrypts the whole blocks of `data`. Bytes after the last of them are left out.
  decryptWith[aes128](key, iv, data)

func aesCbcDecrypt*(key: array[32, byte], iv: AesIv, data: openArray[byte]): string =
  ## The same with AES-256.
  decryptWith[aes256](key, iv, data)

func aesCbcEncrypt*(key: array[16, byte], iv: AesIv, data: openArray[byte]): string =
  ## Encrypts the whole blocks of `data`. Bytes after the last of them are left out.
  encryptWith[aes128](key, iv, data)

func aesCbcEncrypt*(key: array[32, byte], iv: AesIv, data: openArray[byte]): string =
  ## The same with AES-256.
  encryptWith[aes256](key, iv, data)
