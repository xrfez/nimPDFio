## The arithmetic decoder of JBIG2 pictures: single bits, integers and symbol numbers.
##
## The decoder holds no data. Every call takes the bytes that the decoder was started on, and
## they must be the same ones each time. Nothing outside them is read, whatever they hold.
##
## Coded data has no length of its own. Where the bytes end, or a marker (FF and a byte above
## 8F) stands, the decoder goes on with bytes of 1 bits for as long as it is asked, and
## `inventedBytes` counts those bytes.

import std/[bitops, options]
import ../limits

const
  MaxSymbolCodeLength* = 30 ## Bits in the longest symbol number that is read.
  Missing = 0xff'u8 ## Stands for each byte after the end. Two of them make a marker.
  LastStuffed = 0x8f'u8 ## After FF, a byte up to this is data and one above it a marker.
  TopBit = 0x8000'u32 ## The interval is kept at this size or above.
  IntegerContextBits = 9

type
  StateNumber = range[0'u8 .. 93'u8]
    ## A row of the standard's table E.1 times 2, plus the more probable symbol.

  State = object
    lpsSize: uint16 ## What the standard calls Qe: the share of the less probable symbol.
    afterMps, afterLps: StateNumber

  ArithContext* = object
    ## What has been learnt about the bits decoded with one context, in one byte. A new one
    ## is as the standard wants it at the start of a segment.
    state: StateNumber

  ArithDecoder* = object ## A place in arithmetically coded data.
    code: uint32 ## The standard's C: 16 bits to compare, then those not yet shifted in.
    interval: uint32 ## The standard's A.
    bitsLeft: uint32 ## Shifts until the next byte is needed.
    pos: int ## The byte read last. It stays on the FF of a marker.
    invented: int

  IntegerContexts* = object ## The contexts of one kind of integer.
    contexts: array[1 shl IntegerContextBits, ArithContext]

  SymbolContexts* = object
    ## The contexts of symbol numbers of one length. A new one has length 0.
    codeLength: int
    contexts: seq[ArithContext]

  IntegerRange = tuple[bits: int, base: int64]

const IntegerRanges: array[6, IntegerRange] =
  [(2, 0'i64), (4, 4'i64), (6, 20'i64), (8, 84'i64), (12, 340'i64), (32, 4436'i64)]
  ## The sizes an integer can have. As many 1 bits as ranges are skipped come before it.

func statesOfBothSymbols(): array[StateNumber, State] =
  ## Table E.1 with a row for each more probable symbol, so that decoding a bit needs no
  ## separate step to swap the symbols.
  const rows: array[47, tuple[lpsSize, afterMps, afterLps: int, swaps: bool]] = [
    (0x5601, 1, 1, true),
    (0x3401, 2, 6, false),
    (0x1801, 3, 9, false),
    (0x0ac1, 4, 12, false),
    (0x0521, 5, 29, false),
    (0x0221, 38, 33, false),
    (0x5601, 7, 6, true),
    (0x5401, 8, 14, false),
    (0x4801, 9, 14, false),
    (0x3801, 10, 14, false),
    (0x3001, 11, 17, false),
    (0x2401, 12, 18, false),
    (0x1c01, 13, 20, false),
    (0x1601, 29, 21, false),
    (0x5601, 15, 14, true),
    (0x5401, 16, 14, false),
    (0x5101, 17, 15, false),
    (0x4801, 18, 16, false),
    (0x3801, 19, 17, false),
    (0x3401, 20, 18, false),
    (0x3001, 21, 19, false),
    (0x2801, 22, 19, false),
    (0x2401, 23, 20, false),
    (0x2201, 24, 21, false),
    (0x1c01, 25, 22, false),
    (0x1801, 26, 23, false),
    (0x1601, 27, 24, false),
    (0x1401, 28, 25, false),
    (0x1201, 29, 26, false),
    (0x1101, 30, 27, false),
    (0x0ac1, 31, 28, false),
    (0x09c1, 32, 29, false),
    (0x08a1, 33, 30, false),
    (0x0521, 34, 31, false),
    (0x0441, 35, 32, false),
    (0x02a1, 36, 33, false),
    (0x0221, 37, 34, false),
    (0x0141, 38, 35, false),
    (0x0111, 39, 36, false),
    (0x0085, 40, 37, false),
    (0x0049, 41, 38, false),
    (0x0025, 42, 39, false),
    (0x0015, 43, 40, false),
    (0x0009, 44, 41, false),
    (0x0005, 45, 42, false),
    (0x0001, 45, 43, false),
    (0x5601, 46, 46, false),
  ]
  for i, row in rows:
    for symbol in 0 .. 1:
      let symbolAfterLps =
        if row.swaps:
          1 - symbol
        else:
          symbol
      result[StateNumber(2 * i + symbol)] = State(
        lpsSize: uint16(row.lpsSize),
        afterMps: StateNumber(2 * row.afterMps + symbol),
        afterLps: StateNumber(2 * row.afterLps + symbolAfterLps),
      )

const States = statesOfBothSymbols()

func byteAt(data: openArray[byte], i: int): byte {.inline.} =
  if i < data.len:
    result = data[i]
  else:
    result = Missing

func readByte(d: var ArithDecoder, data: openArray[byte]) {.noinline.} =
  ## Puts the next byte below the bits that `code` still has.
  let next = data.byteAt(d.pos + 1)
  if data.byteAt(d.pos) != 0xff:
    inc d.pos
    d.code += uint32(next) shl 8
    d.bitsLeft = 8
    if d.pos >= data.len:
      inc d.invented
  elif next <= LastStuffed:
    # The encoder left the top bit free for a carry, so the byte brings 7 new bits.
    inc d.pos
    d.code += uint32(next) shl 9
    d.bitsLeft = 7
  else:
    d.code += 0xff00
    d.bitsLeft = 8
    inc d.invented

func initArithDecoder*(data: openArray[byte]): ArithDecoder =
  ## Starts decoding at the first byte of `data`. Pass a part of a larger buffer with
  ## `toOpenArray`.
  result = ArithDecoder(code: uint32(data.byteAt(0)) shl 16, interval: TopBit)
  if data.len == 0:
    inc result.invented
  result.readByte(data)
  result.code = result.code shl 7
  result.bitsLeft -= 7

func inventedBytes*(d: ArithDecoder): int {.inline.} =
  ## The number of bytes asked for past the end of the data or past a marker. The decoder reads
  ## ahead: once the last bit of whole data is decoded the number is at most 2. A larger one
  ## means that the data was cut or damaged, or that its encoder left out bytes that only
  ## repeat what is invented here.
  result = d.invented

func standsOnEndMark*(d: ArithDecoder, data: openArray[byte]): bool {.inline.} =
  ## The decoder has come to the marker FF AC, which an encoder writes after its last byte.
  ## Coded data holds no FF with a byte above 8F after it, so data that was cut never ends so.
  result = d.pos + 1 < data.len and data[d.pos] == 0xff and data[d.pos + 1] == 0xac

func renormalize(d: var ArithDecoder, data: openArray[byte]) {.inline.} =
  ## Doubles the interval until it has its top bit again.
  var shifts = uint32(countLeadingZeroBits(d.interval)) - 16
  d.interval = d.interval shl shifts
  while shifts > d.bitsLeft:
    d.code = d.code shl d.bitsLeft
    shifts -= d.bitsLeft
    d.readByte(data)
  d.code = d.code shl shifts
  d.bitsLeft -= shifts

func decodeBit*(
    d: var ArithDecoder,
    data: openArray[byte],
    contexts: var openArray[ArithContext],
    index: int,
): int {.inline.} =
  ## Decodes one bit, 0 or 1, with `contexts[index]`, which learns from it.
  let number = contexts[index].state
  let state = States[number]
  let lpsSize = uint32(state.lpsSize)
  let mps = int(number and 1)
  d.interval -= lpsSize
  if d.code shr 16 >= lpsSize:
    d.code -= lpsSize shl 16
    if d.interval >= TopBit:
      result = mps
    else:
      # The larger part belongs to the more probable symbol, whichever part that is.
      if d.interval >= lpsSize:
        result = mps
        contexts[index].state = state.afterMps
      else:
        result = 1 - mps
        contexts[index].state = state.afterLps
      d.renormalize(data)
  else:
    if d.interval >= lpsSize:
      result = 1 - mps
      contexts[index].state = state.afterLps
    else:
      result = mps
      contexts[index].state = state.afterMps
    d.interval = lpsSize
    d.renormalize(data)

func decodeIntegerBit(
    d: var ArithDecoder,
    data: openArray[byte],
    contexts: var IntegerContexts,
    previous: var int,
): int =
  ## `previous` is a 1 and the bits of this integer so far. When it is full, the 1 stays and
  ## the oldest bit goes.
  const top = 1 shl (IntegerContextBits - 1)
  result = d.decodeBit(data, contexts.contexts, previous)
  let grown = previous shl 1 or result
  if previous < top:
    previous = grown
  else:
    previous = grown and (2 * top - 1) or top

func decodeInteger*(
    d: var ArithDecoder, data: openArray[byte], contexts: var IntegerContexts
): Option[int32] =
  ## Decodes one integer, or none for the value that the standard calls out of band (OOB).
  ## Raises `PdfSyntaxError` for one that no `int32` holds: the last range ends at
  ## 4,294,971,731 either way, but no picture needs such a number. The decoder then stands
  ## after that integer.
  var previous = 1
  let negative = d.decodeIntegerBit(data, contexts, previous) == 1
  var size = 0
  while size < IntegerRanges.high and d.decodeIntegerBit(data, contexts, previous) == 1:
    inc size
  var value = 0'i64
  for _ in 1 .. IntegerRanges[size].bits:
    value = value shl 1 or d.decodeIntegerBit(data, contexts, previous)
  value += IntegerRanges[size].base
  if negative and value == 0:
    result = none(int32)
  else:
    if negative:
      value = -value
    if value < int32.low or value > int32.high:
      raise syntaxError(d.pos, "JBIG2 integer out of range")
    result = some(int32(value))

func initSymbolContexts*(codeLength: int): SymbolContexts =
  ## Contexts for symbol numbers of `codeLength` bits. They take 2 to the power of
  ## `codeLength` bytes, so check a length from a file against the symbols there are. Raises
  ## `PdfLimitError` for a length below 0 or above `MaxSymbolCodeLength`.
  if codeLength < 0 or codeLength > MaxSymbolCodeLength:
    raise limitError("MaxSymbolCodeLength")
  result = SymbolContexts(
    codeLength: codeLength, contexts: newSeq[ArithContext](1 shl codeLength)
  )

func decodeSymbolNumber*(
    d: var ArithDecoder, data: openArray[byte], contexts: var SymbolContexts
): int =
  ## Decodes one symbol number (IAID in the standard). With length 0 it is 0 and nothing is
  ## read. It can be larger than the last symbol there is.
  var previous = 1
  for _ in 1 .. contexts.codeLength:
    previous = previous shl 1 or d.decodeBit(data, contexts.contexts, previous)
  result = previous - (1 shl contexts.codeLength)
