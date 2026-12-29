## Without the module this file does not compile. Each check in it was also taken out alone and
## a block here failed: the end of the data and the marker FF AC, 8E and 90 in place of 8F as the
## last byte that is data after FF, each of the three places that count invented bytes, the
## exchange of the two symbols in both parts of the interval, the value out of band, both ends
## of `int32`, a symbol number's length below 0 and above 30, the 9 bits that choose an
## integer's context and the last of its ranges. A wrong next row in rows 43, 44 and 45 of
## table E.1 failed `longRuns`, the only block that gets there.
##
## The arithmetic decoder of JBIG2 (`nimPDFio/images/jbig2arith`): bits, integers and symbol
## numbers, whole and cut. The encoder here follows the flow charts of ITU-T T.88 annex E and
## has its own copy of table E.1, so a slip in one of the two copies shows. Other tests import
## it; the checks run only when this file is the program.

import std/[assertions, options, random, sequtils, strutils]
import nimPDFio/limits
import nimPDFio/images/jbig2arith

type
  EncoderContext* = object ## A row of table E.1 and the more probable symbol.
    row, mps: int

  EncoderContexts* = seq[EncoderContext]

  ArithEncoder* = object ## An encoder with the names of the standard's flow charts.
    a, c: uint32
    ct: int
    shifts: int ## Renormalization shifts so far, so a test can place the decoder.
    bytes: seq[byte] ## The first one is no data: a carry never reaches it.

  Row = tuple[qe: uint32, nmps, nlps, switch: int]

const Rows: array[47, Row] = [
  (0x5601'u32, 1, 1, 1),
  (0x3401'u32, 2, 6, 0),
  (0x1801'u32, 3, 9, 0),
  (0x0AC1'u32, 4, 12, 0),
  (0x0521'u32, 5, 29, 0),
  (0x0221'u32, 38, 33, 0),
  (0x5601'u32, 7, 6, 1),
  (0x5401'u32, 8, 14, 0),
  (0x4801'u32, 9, 14, 0),
  (0x3801'u32, 10, 14, 0),
  (0x3001'u32, 11, 17, 0),
  (0x2401'u32, 12, 18, 0),
  (0x1C01'u32, 13, 20, 0),
  (0x1601'u32, 29, 21, 0),
  (0x5601'u32, 15, 14, 1),
  (0x5401'u32, 16, 14, 0),
  (0x5101'u32, 17, 15, 0),
  (0x4801'u32, 18, 16, 0),
  (0x3801'u32, 19, 17, 0),
  (0x3401'u32, 20, 18, 0),
  (0x3001'u32, 21, 19, 0),
  (0x2801'u32, 22, 19, 0),
  (0x2401'u32, 23, 20, 0),
  (0x2201'u32, 24, 21, 0),
  (0x1C01'u32, 25, 22, 0),
  (0x1801'u32, 26, 23, 0),
  (0x1601'u32, 27, 24, 0),
  (0x1401'u32, 28, 25, 0),
  (0x1201'u32, 29, 26, 0),
  (0x1101'u32, 30, 27, 0),
  (0x0AC1'u32, 31, 28, 0),
  (0x09C1'u32, 32, 29, 0),
  (0x08A1'u32, 33, 30, 0),
  (0x0521'u32, 34, 31, 0),
  (0x0441'u32, 35, 32, 0),
  (0x02A1'u32, 36, 33, 0),
  (0x0221'u32, 37, 34, 0),
  (0x0141'u32, 38, 35, 0),
  (0x0111'u32, 39, 36, 0),
  (0x0085'u32, 40, 37, 0),
  (0x0049'u32, 41, 38, 0),
  (0x0025'u32, 42, 39, 0),
  (0x0015'u32, 43, 40, 0),
  (0x0009'u32, 44, 41, 0),
  (0x0005'u32, 45, 42, 0),
  (0x0001'u32, 45, 43, 0),
  (0x5601'u32, 46, 46, 0),
]

proc learn(context: var EncoderContext, bit: int) =
  let row = Rows[context.row]
  if bit == context.mps:
    context.row = row.nmps
  else:
    context.row = row.nlps
    if row.switch == 1:
      context.mps = 1 - context.mps

proc initArithEncoder*(): ArithEncoder =
  result = ArithEncoder(a: 0x8000, ct: 12, bytes: @[0'u8])

func shiftsTaken*(e: ArithEncoder): int {.inline.} =
  ## Renormalization shifts since the encoder started. A test uses it to see whether the
  ## decoder, reading ahead in the finished bytes, already stands on the marker.
  result = e.shifts

proc byteOut(e: var ArithEncoder) =
  if e.bytes[^1] != 0xff and e.c >= 0x8000000'u32:
    inc e.bytes[^1]
    e.c = e.c and 0x7ffffff
  if e.bytes[^1] == 0xff:
    e.bytes.add byte(e.c shr 20)
    e.c = e.c and 0xfffff
    e.ct = 7
  else:
    e.bytes.add byte(e.c shr 19)
    e.c = e.c and 0x7ffff
    e.ct = 8

proc encodeBit*(
    e: var ArithEncoder, contexts: var openArray[EncoderContext], index, bit: int
) =
  let before = contexts[index]
  let qe = Rows[before.row].qe
  e.a -= qe
  # The upper part of the interval has the size `a`, the lower one `qe`.
  let mpsIsUpper = e.a >= qe
  let renormalizes = bit != before.mps or e.a < 0x8000'u32
  if (bit == before.mps) == mpsIsUpper:
    e.c += qe
  else:
    e.a = qe
  if renormalizes:
    contexts[index].learn(bit)
    while e.a < 0x8000'u32:
      e.a = e.a shl 1
      e.c = e.c shl 1
      dec e.ct
      inc e.shifts
      if e.ct == 0:
        e.byteOut()

proc finish*(e: sink ArithEncoder): seq[byte] =
  ## The coded bytes with the marker FF AC at their end.
  let limit = e.c + e.a
  e.c = e.c or 0xffff
  if e.c >= limit:
    e.c -= 0x8000
  for _ in 1 .. 2:
    e.c = e.c shl e.ct
    e.byteOut()
  if e.bytes[^1] != 0xff:
    e.bytes.add 0xff
  e.bytes.add 0xac
  result = e.bytes[1 .. ^1]

proc initIntegerContexts*(): EncoderContexts =
  result = newSeq[EncoderContext](512)

proc encodeIntegerBits(
    e: var ArithEncoder, contexts: var EncoderContexts, bits: openArray[int]
) =
  var prev = 1
  for bit in bits:
    e.encodeBit(contexts, prev, bit)
    if prev < 256:
      prev = prev * 2 + bit
    else:
      prev = (prev * 2 + bit) mod 512 mod 256 + 256

proc encodeInteger*(e: var ArithEncoder, contexts: var EncoderContexts, value: int64) =
  ## Encodes also what lies past the standard's table, up to 32 bits above 4436.
  var bits = @[ord(value < 0)]
  let size = abs(value)
  var rest = 0'i64
  var width = 0
  if size < 4:
    (rest, width) = (size, 2)
    bits.add [0]
  elif size < 20:
    (rest, width) = (size - 4, 4)
    bits.add [1, 0]
  elif size < 84:
    (rest, width) = (size - 20, 6)
    bits.add [1, 1, 0]
  elif size < 340:
    (rest, width) = (size - 84, 8)
    bits.add [1, 1, 1, 0]
  elif size < 4436:
    (rest, width) = (size - 340, 12)
    bits.add [1, 1, 1, 1, 0]
  else:
    (rest, width) = (size - 4436, 32)
    bits.add [1, 1, 1, 1, 1]
  for i in countdown(width - 1, 0):
    bits.add int(rest shr i and 1)
  e.encodeIntegerBits(contexts, bits)

proc encodeOutOfBand*(e: var ArithEncoder, contexts: var EncoderContexts) =
  ## Encodes a minus sign and the value 0.
  e.encodeIntegerBits(contexts, [1, 0, 0, 0])

proc encodeSymbolNumber*(
    e: var ArithEncoder, contexts: var EncoderContexts, codeLength, number: int
) =
  ## `contexts` holds 2 to the power of `codeLength`.
  var prev = 1
  for i in countdown(codeLength - 1, 0):
    let bit = number shr i and 1
    e.encodeBit(contexts, prev, bit)
    prev = prev * 2 + bit

type Reference = object
  ## The decoder's flow charts step by step, one shift at a time. `asked` counts the bytes
  ## that they fetch.
  data: seq[byte]
  a, c: uint32
  ct, bp, asked: int

proc fetch(r: Reference, at: int): uint32 =
  result =
    if at < r.data.len:
      uint32(r.data[at])
    else:
      0xff

proc byteIn(r: var Reference) =
  inc r.asked
  if r.fetch(r.bp) == 0xff:
    if r.fetch(r.bp + 1) > 0x8f:
      r.c += 0xff00
      r.ct = 8
    else:
      inc r.bp
      r.c += r.fetch(r.bp) * 0x200
      r.ct = 7
  else:
    inc r.bp
    r.c += r.fetch(r.bp) * 0x100
    r.ct = 8

proc initReference(data: seq[byte]): Reference =
  result = Reference(data: data, a: 0x8000, asked: 1)
  result.c = result.fetch(0) * 0x10000
  result.byteIn()
  result.c = result.c * 0x80
  result.ct -= 7

proc decodeBit(r: var Reference, contexts: var EncoderContexts, index: int): int =
  let before = contexts[index]
  let qe = Rows[before.row].qe
  r.a -= qe
  let lower = r.c div 0x10000 < qe
  if not lower:
    r.c -= qe * 0x10000
  if lower or r.a < 0x8000'u32:
    result =
      if lower == (r.a < qe):
        before.mps
      else:
        1 - before.mps
    if lower:
      r.a = qe
    contexts[index].learn(result)
    while r.a < 0x8000'u32:
      if r.ct == 0:
        r.byteIn()
      r.a = r.a * 2
      r.c = r.c * 2
      dec r.ct
  else:
    result = before.mps

proc realBytes(data: openArray[byte]): int =
  ## The bytes up to the end or up to the FF of the first marker, with that FF.
  result = 0
  while result < data.len:
    inc result
    if data[result - 1] == 0xff and result < data.len and data[result] > 0x8f:
      return

proc invented(r: Reference): int =
  result = max(0, r.asked - r.data.realBytes)

proc checkAgainstReference(data: seq[byte], bits, contextCount: int, seed: int64) =
  ## Both decoders tell the same bits and the same number of bytes that are not there.
  var order = initRand(seed)
  var reference = initReference(data)
  var referenceContexts = newSeq[EncoderContext](contextCount)
  var d = initArithDecoder(data)
  var contexts = newSeq[ArithContext](contextCount)
  doAssert d.inventedBytes == reference.invented, "invented at the start of " & $data
  for i in 0 ..< bits:
    let index = order.rand(contextCount - 1)
    let expected = reference.decodeBit(referenceContexts, index)
    doAssert d.decodeBit(data, contexts, index) == expected,
      "bit " & $i & " of " & $data
    doAssert d.inventedBytes == reference.invented, "invented at " & $i & " of " & $data

proc bytes(hex: string): seq[byte] =
  result = parseHexStr(hex.replace(" ", "")).mapIt(byte(it))

const
  # The test sequence of T.88 H.2.
  Coded = "84C73BFCE1A143040220 0000410DBB86F4317FFF 88FF37471ADB6ADFFFAC"
  Plain = "00020051000000C00352872AAAAAAAAA 82C02000FCD79EF6BF7FED904F46A3BF"

proc bitsOf(data: openArray[byte]): seq[int] =
  for value in data:
    for i in countdown(7, 0):
      result.add int(value shr i and 1)

proc standardSequence() =
  let coded = bytes(Coded)
  let plain = bitsOf(bytes(Plain))
  block encodes:
    var e = initArithEncoder()
    var contexts = newSeq[EncoderContext](1)
    for bit in plain:
      e.encodeBit(contexts, 0, bit)
    doAssert e.finish() == coded
  block decodes:
    var d = initArithDecoder(coded)
    var contexts = newSeq[ArithContext](1)
    doAssert sizeof(ArithContext) == 1
    for i, bit in plain:
      doAssert d.decodeBit(coded, contexts, 0) == bit, "bit " & $i

proc randomBits() =
  ## Contexts with every kind of leaning, so that all rows of the table are used.
  var order = initRand(88)
  var e = initArithEncoder()
  var written = newSeq[EncoderContext](64)
  var bits: seq[tuple[index, bit: int]] = @[]
  for _ in 1 .. 10_000:
    let index = order.rand(63)
    let bit = ord(order.rand(64) < index)
    bits.add (index, bit)
    e.encodeBit(written, index, bit)
  let coded = e.finish()
  var d = initArithDecoder(coded)
  var contexts = newSeq[ArithContext](64)
  for i, (index, bit) in bits:
    doAssert d.decodeBit(coded, contexts, index) == bit, "bit " & $i
  doAssert d.inventedBytes <= 2, $d.inventedBytes

proc longRuns() =
  ## The last rows of the table, which only thousands of equal bits reach.
  var e = initArithEncoder()
  var written = newSeq[EncoderContext](1)
  var left: set[uint8] = {}
  let runs = [4000, 6000, 9000, 12_000, 20_000, 60_000, 100, 40_000, 5]
  for length in runs:
    for _ in 1 .. length:
      e.encodeBit(written, 0, 0)
    left.incl uint8(written[0].row)
    e.encodeBit(written, 0, 1)
  doAssert {43'u8, 44, 45} <= left, $left
  let coded = e.finish()
  var d = initArithDecoder(coded)
  var contexts = newSeq[ArithContext](1)
  for length in runs:
    for i in 1 .. length:
      doAssert d.decodeBit(coded, contexts, 0) == 0, $i & " of " & $length
    doAssert d.decodeBit(coded, contexts, 0) == 1, "after " & $length
  doAssert d.inventedBytes <= 2

proc standsOnTheEndMark() =
  ## The decoder stands on FF AC, and on no other end.
  block marked:
    var e = initArithEncoder()
    var contexts = newSeq[EncoderContext](1)
    for bit in [0, 1, 1, 0, 1]:
      e.encodeBit(contexts, 0, bit)
    let coded = e.finish()
    var d = initArithDecoder(coded)
    var decoded = newSeq[ArithContext](1)
    for bit in [0, 1, 1, 0, 1]:
      doAssert d.decodeBit(coded, decoded, 0) == bit
    doAssert d.standsOnEndMark(coded)
  block notAc:
    let data = [0xff'u8, 0x93]
    doAssert initArithDecoder(data).standsOnEndMark(data) == false
  block endsOnFf:
    let data = [0x84'u8, 0xff]
    doAssert initArithDecoder(data).standsOnEndMark(data) == false
  block noRoom:
    doAssert initArithDecoder([]).standsOnEndMark([]) == false
    let only = [0xff'u8]
    doAssert initArithDecoder(only).standsOnEndMark(only) == false
  block junkAfter:
    let data = [0xff'u8, 0xac, 0x01, 0x02, 0x03]
    doAssert initArithDecoder(data).standsOnEndMark(data)

proc startsOfData() =
  ## Two bytes are fetched before the first bit.
  doAssert initArithDecoder([]).inventedBytes == 2
  doAssert initArithDecoder([0x84'u8]).inventedBytes == 1
  doAssert initArithDecoder([0xff'u8]).inventedBytes == 1
  doAssert initArithDecoder([0x84'u8, 0xc7]).inventedBytes == 0
  doAssert initArithDecoder([0x84'u8, 0xff]).inventedBytes == 0
  doAssert initArithDecoder([0xff'u8, 0x8f]).inventedBytes == 0
  doAssert initArithDecoder([0xff'u8, 0x90]).inventedBytes == 1

proc cutData() =
  let coded = bytes(Coded)
  for length in 0 .. coded.len:
    checkAgainstReference(coded[0 ..< length], 600, 1, 0)

proc firstBits(data: openArray[byte]): tuple[bits: seq[int], invented: int] =
  var d = initArithDecoder(data)
  var contexts = newSeq[ArithContext](1)
  result.bits = @[]
  for _ in 1 .. 200:
    result.bits.add d.decodeBit(data, contexts, 0)
  result.invented = d.inventedBytes

proc bytesAfterFf() =
  let start = @[0x31'u8, 0x9e, 0xff]
  let rest = bytes("5a17c3e200b4")
  block marker:
    doAssert firstBits(start & 0x90'u8 & rest) == firstBits(start)
    doAssert firstBits(start & 0xac'u8) == firstBits(start)
  block stuffedBits:
    let stuffed = firstBits(start & 0x8f'u8 & rest)
    doAssert stuffed.bits != firstBits(start).bits
    doAssert stuffed.invented < firstBits(start).invented
  for value in [0x00'u8, 0x7f, 0x80, 0x8f, 0x90, 0xac, 0xff]:
    checkAgainstReference(start & value & rest, 600, 1, 0)
    checkAgainstReference(@[0xff'u8, value] & rest, 600, 1, 0)

proc arbitraryBytes() =
  ## A third of the bytes are the ones around which markers and stuffed bits turn.
  for seed in 1 .. 300:
    var r = initRand(seed)
    var data = newSeqWith(r.rand(60), byte(r.rand(255)))
    for value in data.mitems:
      if r.rand(2) == 0:
        value = r.sample([0xff'u8, 0xff, 0x8f, 0x90, 0x00])
    checkAgainstReference(data, 800, 1 + r.rand(7), seed)

proc partOfABuffer() =
  ## What stands around the data changes nothing.
  let coded = bytes(Coded)[0 .. 11]
  let buffer = bytes("FFFF") & coded & bytes("12345678")
  doAssert firstBits(buffer.toOpenArray(2, 13)) == firstBits(coded)

proc integers() =
  const ends = [
    0'i64, 3, 4, 19, 20, 83, 84, 339, 340, 4435, 4436, 2_000_004_435, int64(int32.high)
  ]
  const tooLarge = [int64(int32.high) + 1, 4436 + int64(uint32.high)]
  var written: seq[Option[int64]] = @[]
  for value in ends:
    written.add [some(value), none(int64)]
    if value > 0:
      written.add some(-value)
  written.add some(int64(int32.low))
  for value in tooLarge:
    written.add [some(value), some(1'i64)]
  written.add [some(int64(int32.low) - 1), some(-4'i64), none(int64)]
  var e = initArithEncoder()
  var encoderContexts = initIntegerContexts()
  for value in written:
    if value.isSome:
      e.encodeInteger(encoderContexts, value.get)
    else:
      e.encodeOutOfBand(encoderContexts)
  let coded = e.finish()
  var d = initArithDecoder(coded)
  var contexts = IntegerContexts()
  for value in written:
    if value.isSome and (value.get > int32.high or value.get < int32.low):
      doAssertRaises PdfSyntaxError:
        discard d.decodeInteger(coded, contexts)
    else:
      let decoded = d.decodeInteger(coded, contexts)
      doAssert decoded.isSome == value.isSome, $value
      if decoded.isSome:
        doAssert int64(decoded.get) == value.get, $value & " read as " & $decoded
  doAssert d.inventedBytes <= 2

proc symbolNumbers() =
  for codeLength in [1, 8, 17]:
    let last = 1 shl codeLength - 1
    var r = initRand(codeLength)
    let numbers =
      @[0, last, last div 2, last div 2 + 1, 0] & newSeqWith(200, r.rand(last))
    var e = initArithEncoder()
    var encoderContexts = newSeq[EncoderContext](last + 1)
    for number in numbers:
      e.encodeSymbolNumber(encoderContexts, codeLength, number)
    let coded = e.finish()
    var d = initArithDecoder(coded)
    var contexts = initSymbolContexts(codeLength)
    for number in numbers:
      doAssert d.decodeSymbolNumber(coded, contexts) == number
    doAssert d.inventedBytes <= 2
  block noBits:
    var d = initArithDecoder([])
    let before = d
    var contexts = initSymbolContexts(0)
    doAssert d.decodeSymbolNumber([], contexts) == 0
    doAssert d == before
  block refusedLengths:
    doAssert MaxSymbolCodeLength == 30
    for codeLength in [low(int), -1, 31, high(int)]:
      doAssertRaises PdfLimitError:
        discard initSymbolContexts(codeLength)

proc numbersFromNothing() =
  ## Integers and symbol numbers of data that is not there end, each one.
  for data in [bytes(""), bytes("84"), bytes("FFAC"), bytes(Coded)[0 .. 8]]:
    var d = initArithDecoder(data)
    var contexts = IntegerContexts()
    var symbols = initSymbolContexts(8)
    var before = 0
    for _ in 1 .. 1000:
      try:
        discard d.decodeInteger(data, contexts)
      except PdfSyntaxError as error:
        doAssert error.offset in 0 .. data.len
      doAssert d.decodeSymbolNumber(data, symbols) in 0 .. 255
      doAssert d.inventedBytes >= before
      before = d.inventedBytes
    doAssert before > 2

when isMainModule:
  standardSequence()
  randomBits()
  longRuns()
  standsOnTheEndMark()
  startsOfData()
  cutData()
  bytesAfterFf()
  arbitraryBytes()
  partOfABuffer()
  integers()
  symbolNumbers()
  numbersFromNothing()
