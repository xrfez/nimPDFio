## Decodes LZW stream data: LZWDecode.

import ../limits
import ./decoded

const
  ClearTable = 256
  EndOfData = 257
  FirstEntry = 258
  TableSize = 4096
  MinWidth = 9
  MaxWidth = 12

type
  CodeReader = object ## Takes codes from the input, high bit first.
    pos: int # next byte of the input
    held: uint32 # the last bytes taken, of which the low `bits` are unread
    bits: int

  CodeTable = object
    ## The meaning of the codes. Every entry's bytes are already in the output, so an entry
    ## is only the place where they are.
    spans: array[FirstEntry .. TableSize - 1, Slice[int]]
    next: int # first free entry
    width: int # bits of the next code
    last: Slice[int] # bytes of the last code; empty when there is none since a clear

proc clear(table: var CodeTable) =
  table.next = FirstEntry
  table.width = MinWidth
  table.last = 0 .. -1

proc read(reader: var CodeReader, src: openArray[byte], width: int): int =
  ## The next code, or -1 when the input has no whole code left.
  while reader.bits < width and reader.pos < src.len:
    reader.held = (reader.held shl 8) or uint32(src[reader.pos])
    reader.bits += 8
    inc reader.pos
  if reader.bits < width:
    result = -1
  else:
    reader.bits -= width
    result = int((reader.held shr reader.bits) and ((1'u32 shl width) - 1))

proc addCopy(output: var string, span: Slice[int], maxOut: int) =
  ## Appends the bytes of `output` at `span`. The last of them may be the first one appended.
  let start = output.len
  if span.len > maxOut - start:
    raise limitError("maxDecodedStreamBytes")
  output.setLen(start + span.len)
  # A block copy is several times as fast on long entries, but may not overlap.
  if span.b < start:
    copyMem(addr output[start], addr output[span.a], span.len)
  else:
    for i in 0 ..< span.len:
      output[start + i] = output[span.a + i]

proc expand(
    table: var CodeTable, code: int, early: bool, output: var string, maxOut: int
): bool =
  ## Appends the bytes of `code`, a byte value or an entry, and makes the entry that follows
  ## from it. False, with nothing done, when the code has no meaning yet.
  result = code < table.next or (code == table.next and table.last.len > 0)
  if result:
    # The new entry is the last code's bytes and the first byte of this one, which comes
    # right after them in the output. It is made first, as `code` may be that very entry.
    if table.last.len > 0 and table.next < TableSize:
      table.spans[table.next] = table.last.a .. table.last.b + 1
      inc table.next
    let start = output.len
    if code >= FirstEntry:
      output.addCopy(table.spans[code], maxOut)
    elif start < maxOut:
      output.add char(code)
    else:
      raise limitError("maxDecodedStreamBytes")
    table.last = start .. output.high
    if table.width < MaxWidth and table.next + ord(early) >= 1 shl table.width:
      inc table.width

proc lzwDecode*(src: openArray[byte], earlyChange: bool, maxOut: Natural): Decoded =
  ## Decodes codes of 9 to 12 bits, high bit first, up to the end code, 257, and ignores what
  ## follows it. Code 256 clears the table; data that does not start with it is read all the
  ## same. With `earlyChange`, the /EarlyChange of the stream and 1 in PDF unless it says
  ## otherwise, the codes widen one entry before the table needs it. Codes that follow a
  ## full table without a clear code are read at 12 bits and add no entry.
  ##
  ## Data without its end code is cut. A code with no meaning yet is damage, and `offset` is
  ## the byte in which it starts.
  ##
  ## Raises `PdfLimitError` when the output would pass `maxOut` bytes.
  result = Decoded(status: dsCut, offset: src.len) # until an end code or a fault is met
  var reader = CodeReader()
  var table = CodeTable()
  table.clear()
  var code = reader.read(src, table.width)
  while result.status != dsDamaged and code >= 0 and code != EndOfData:
    if code == ClearTable:
      table.clear()
      code = reader.read(src, table.width)
    elif table.expand(code, earlyChange, result.data, maxOut):
      code = reader.read(src, table.width)
    else:
      result.status = dsDamaged
      result.offset = (reader.pos * 8 - reader.bits - table.width) div 8
  if result.status != dsDamaged and code == EndOfData:
    result.status = dsWhole
    result.offset = 0
