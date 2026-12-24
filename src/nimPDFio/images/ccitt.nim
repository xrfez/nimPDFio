## Fax pictures (PDF's CCITTFaxDecode) as PDF image samples: Group 3 with rows coded alone or
## against the row above, and Group 4.
##
## The rules are written from memory of ITU-T T.4 and T.6 and of ISO 32000.

from std/algorithm import fill
import std/bitops
import ../[limits, objects]
import ./[ccitttables, raw]

type CcittParams* = object
  ## The entries of a CCITTFaxDecode parameter dictionary, with PDF's defaults.
  k*: int
    ## below 0 Group 4; 0 Group 3 with every row coded alone; above 0 Group 3 with a bit
    ## before each row that says whether it is coded against the row above
  endOfLine*: bool
    ## a code marks the end of each line. Such codes are found without this too. In Group 4
    ## one before a row is passed over whatever this says; two in a row end the picture. In
    ## Group 3 it matters when the first row has none before it: they are then looked for in
    ## the fill bits of `encodedByteAlign`, and after damage.
  encodedByteAlign*: bool ## each row starts on a whole byte
  columns*: int = 1728 ## pixels in a row
  rows*: int ## below 1: not known
  endOfBlock*: bool = true
    ## a pattern ends the picture, whatever `rows` says; otherwise it ends after `rows`
    ## rows or with the data
  blackIs1*: bool ## black pixels are 1 bits, not 0
  damagedRowsBeforeError*: int
    ## changes nothing: every damaged row that can be passed is, and `status` tells

const
  MarkZeros = 11 ## An end-of-line code is this many 0 bits, or more, and a 1.
  Group3BlockMarks = 6 ## End-of-line codes in a row that end a Group 3 picture.
  Group4BlockMarks = 2
  WindowBits = 25 ## Bits that `window` gives from any position.
  EndChanges = 3 ## So that reading a row never looks past the changes of the one above.

type
  RowEnd {.pure.} = enum ## How the decoding of one row ended.
    Whole
    Cut ## the data ran out
    Damaged

  Next {.pure.} = enum ## What follows the rows read so far.
    Row
    BlockEnd ## the pattern that ends the picture, or the last row asked for
    DataEnd
    CutRow
    Junk

  Changes = seq[int]
    ## The columns where a row changes colour, rising, the first from white to black. A
    ## finished row has `EndChanges` more, all at the end of the row.

  Decoder = object
    params: CcittParams
    pos, stop: int64 ## Bits: the next one, and the end of the row's or of all data.
    hasMarks: bool
      ## Group 3: an end-of-line code was read, so each row has one before it.
    twoDim: bool ## The next row is coded against the row above.
    above: Changes ## The last row that was not damaged.
    aboveIsGood: bool ## `above` is the row just above, or there is none and it is white.
    row: Changes ## The row being decoded.
    rowBytes, maxRows, rows: int
    decodedRows: int
    samples: string

func bitLen(src: openArray[byte]): int64 =
  int64(src.len) * 8

func window(src: openArray[byte], pos: int64): uint32 {.inline.} =
  ## The bits from `pos` on, the first one highest, with zeros after the end of the data.
  ## At least `WindowBits` of them are there.
  let first = int(pos shr 3)
  var word = 0'u32
  if first <= src.len - 4:
    word =
      uint32(src[first]) shl 24 or uint32(src[first + 1]) shl 16 or
      uint32(src[first + 2]) shl 8 or uint32(src[first + 3])
  else:
    for i in first ..< src.len:
      word = word or uint32(src[i]) shl (24 - 8 * (i - first))
  result = word shl (pos and 7)

func nextOne(src: openArray[byte], start: int64): int64 =
  ## The position of the first 1 bit from `start` on, or the end of the data.
  result = start
  while result < src.bitLen:
    let word = src.window(result)
    if word != 0:
      return result + countLeadingZeroBits(word)
    result += WindowBits
  result = src.bitLen

func markEnd(src: openArray[byte], pos: int64): int64 =
  ## Where the end-of-line code at `pos`, with any fill before it, ends; -1 without one.
  let one = src.nextOne(pos)
  if one < src.bitLen and one - pos >= MarkZeros:
    result = one + 1
  else:
    result = -1

func findMark(src: openArray[byte], start: int64): int64 =
  ## The first bit of the next end-of-line code from `start` on, or the end of the data.
  ## No row holds as many zeros as the code does.
  result = src.bitLen
  var zeros = 0
  for i in int(start shr 3) ..< src.len:
    var bits = src[i]
    if i == int(start shr 3):
      bits = bits or not (0xff'u8 shr (start and 7)) # what stands before `start`
    if bits == 0:
      zeros += 8
    else:
      let one = countLeadingZeroBits(bits)
      if zeros + one >= MarkZeros:
        return int64(i) * 8 + one - MarkZeros
      zeros = countTrailingZeroBits(bits)

func addChange(row: var Changes, column: int) {.inline.} =
  ## Adds the end of a run. A run of no pixels joins its neighbours.
  if row.len > 0 and row[^1] == column:
    row.setLen(row.len - 1)
  else:
    row.add column

func readRun(
    d: var Decoder, src: openArray[byte], black: bool, column: var int
): RowEnd {.inline.} =
  ## Reads the codes of a run and moves `column` to its end.
  result = RowEnd.Whole
  var more = true
  while more:
    let index = src.window(d.pos) shr (32 - RunBits)
    let code =
      if black:
        BlackCodes[index]
      else:
        WhiteCodes[index]
    let left = d.stop - d.pos
    if code.bits > left or code.bits == 0 and left < RunBits:
      return RowEnd.Cut
    if code.bits == 0 or code.run > d.params.columns - column:
      return RowEnd.Damaged
    d.pos += code.bits
    column += code.run
    more = code.run >= 64

func readAlone(d: var Decoder, src: openArray[byte]): RowEnd =
  ## Reads a row coded as runs of white and black by turns.
  result = RowEnd.Whole
  var column = 0
  var black = false
  while column < d.params.columns and result == RowEnd.Whole:
    result = d.readRun(src, black, column)
    if column < d.params.columns:
      d.row.addChange(column)
    black = not black

func readTwoRuns(d: var Decoder, src: openArray[byte], column: var int): RowEnd =
  ## Reads a run of the row's present colour and one of the other. Both are there even when
  ## the first one fills the row.
  let black = d.row.len mod 2 == 1
  result = d.readRun(src, black, column)
  if result == RowEnd.Whole:
    if column < d.params.columns:
      d.row.addChange(column)
    result = d.readRun(src, not black, column)
    if column < d.params.columns:
      d.row.addChange(column)

func readAgainst(d: var Decoder, src: openArray[byte]): RowEnd =
  ## Reads a row coded by where its changes lie from those of the row above.
  let columns = d.params.columns
  result = RowEnd.Whole
  var column = 0
  # The first change above that is right of `column` and to the colour the row does not have
  # there. At the start of the row it can also be at column 0.
  var next = 0
  while column < columns and result == RowEnd.Whole:
    let code = Modes[src.window(d.pos) shr (32 - ModeBits)]
    let left = d.stop - d.pos
    if code.bits > left or code.mode == mNone and left < ModeBits:
      return RowEnd.Cut
    d.pos += code.bits
    case code.mode
    of mNone:
      result = RowEnd.Damaged
    of mPass:
      column = d.above[next + 1]
    of mHorizontal:
      result = d.readTwoRuns(src, column)
    of mVertical:
      let change = d.above[next]
      if code.shift > columns - change or change + code.shift < column:
        return RowEnd.Damaged
      column = change + code.shift
      if column < columns:
        d.row.addChange(column)
      # A shift to the left can leave the change before this one right of `column`.
      next =
        if next > 0:
          next - 1
        else:
          1
    if column < columns:
      while d.above[next] <= column:
        next += 2

func readRow(d: var Decoder, src: openArray[byte]): RowEnd =
  ## Reads one row into `d.row`. Between end-of-line codes it has to fit exactly.
  d.row.setLen(0)
  d.stop =
    if d.hasMarks:
      src.findMark(d.pos)
    else:
      src.bitLen
  if not d.twoDim:
    result = d.readAlone(src)
  elif d.aboveIsGood:
    result = d.readAgainst(src)
  else:
    result = RowEnd.Damaged
  if result == RowEnd.Whole and d.stop < src.bitLen and src.nextOne(d.pos) < d.stop:
    result = RowEnd.Damaged

func expectsMarks(d: Decoder): bool =
  d.params.k >= 0 and (d.hasMarks or d.params.endOfLine)

func hasAllRows(d: Decoder): bool =
  d.params.rows > 0 and d.rows >= d.params.rows

func skipMarks(
    d: Decoder, src: openArray[byte], start: int64
): tuple[pos: int64, marks: int] =
  ## Passes the end-of-line codes at `start`. When K is above 0 each has a bit after it that
  ## belongs to a row; one with another code after it, as in the pattern that ends the
  ## picture, is passed too.
  result = (start, 0)
  var stop = src.markEnd(start)
  while stop >= 0:
    result = (stop, result.marks + 1)
    stop = src.markEnd(result.pos)
    if stop < 0 and d.params.k > 0 and src.nextOne(result.pos) == result.pos:
      stop = src.markEnd(result.pos + 1)

func isOver(d: Decoder, src: openArray[byte]): bool =
  ## Only fill is left: no row, with the bit before it when K is above 0, is all zeros.
  var one = src.nextOne(d.pos)
  if d.params.k > 0 and one == d.pos:
    one = src.nextOne(one + 1)
  result = one == src.bitLen

func toNextRow(d: var Decoder, src: openArray[byte]): Next =
  ## Moves to the first code of the next row, if there is one, and sets how it is coded.
  ## Group 4 passes over one end-of-line code before a row and does not then require one.
  ## Two in a row are the pattern that ends the picture.
  if not d.params.endOfBlock and d.hasAllRows:
    return Next.BlockEnd
  let group4 = d.params.k < 0
  var (pos, marks) = d.skipMarks(src, d.pos)
  if d.params.encodedByteAlign and marks < (if d.expectsMarks: 1 else: 2):
    # The fill before a row and the zeros that begin its first code can look like one
    # end-of-line code, never like two. A Group 4 code that ends on a byte boundary is a
    # real one: the row starts there, which is what `encodedByteAlign` asks for.
    let rowStartsThere = group4 and marks == 1 and (pos and 7'i64) == 0
    if not rowStartsThere:
      (pos, marks) = d.skipMarks(src, (d.pos + 7) and not 7'i64)
  d.pos = pos
  let over = d.isOver(src)
  let blockMarks = if group4: Group4BlockMarks else: Group3BlockMarks
  # At the end of the data two codes will do for Group 3's six: no row has two. One code
  # is no part of a pattern: in Group 4 the row it stood before may be cut off.
  if marks >= blockMarks or over and marks >= 2:
    result = Next.BlockEnd
  elif over:
    result = Next.DataEnd
  elif d.hasMarks and marks == 0:
    result = Next.Junk
  else:
    result = Next.Row
    if not group4:
      d.hasMarks = marks > 0
    d.twoDim = group4
    if d.params.k > 0:
      d.twoDim = src.nextOne(d.pos) != d.pos
      inc d.pos

func flip(row: var openArray[char], first, last: int, inside: char) =
  ## Changes the pixels from column `first` to before `last`, which all have one colour.
  ## `inside` is a byte of the other colour.
  let firstByte = first shr 3
  let lastByte = last shr 3
  let head = 0xff'u8 shr (first and 7)
  let tail = not (0xff'u8 shr (last and 7))
  if firstByte == lastByte:
    row[firstByte] = char(uint8(row[firstByte]) xor (head and tail))
  else:
    row[firstByte] = char(uint8(row[firstByte]) xor head)
    row.toOpenArray(firstByte + 1, lastByte - 1).fill(inside)
    if tail != 0:
      row[lastByte] = char(uint8(row[lastByte]) xor tail)

func addWhite(d: var Decoder, rows: int) =
  let start = d.samples.len
  let white = if d.params.blackIs1: '\x00' else: '\xff'
  d.samples.setLen(start + rows * d.rowBytes)
  d.samples.toOpenArray(start, d.samples.high).fill(white)

func paintRuns(row: var openArray[char], changes: Changes, columns: int, black: char) =
  ## Blackens the black runs of a white row.
  var i = 0
  while changes[i] < columns:
    row.flip(changes[i], changes[i + 1], black)
    i += 2

proc paint(d: var Decoder, changes: Changes) =
  ## Adds a finished row to the picture.
  if d.rows >= d.maxRows:
    raise limitError("maxPixels")
  let start = d.samples.len
  let black = if d.params.blackIs1: '\xff' else: '\x00'
  d.addWhite(1)
  d.samples.toOpenArray(start, d.samples.high).paintRuns(
    changes, d.params.columns, black
  )
  inc d.rows

proc keepRow(d: var Decoder) =
  for _ in 1 .. EndChanges:
    d.row.add d.params.columns
  swap(d.above, d.row)
  d.aboveIsGood = true
  d.paint(d.above)
  d.decodedRows = d.rows

proc passDamage(d: var Decoder, src: openArray[byte], rowStart: int64): bool =
  ## Goes on at the end-of-line code after a damaged row, if there is one. As ISO 32000 has
  ## it, the row above stands in for the row, or a white one when that was damaged too.
  result = false
  if d.expectsMarks and not d.hasAllRows:
    let mark = src.findMark(rowStart)
    if mark < src.bitLen:
      d.pos = mark
      d.paint(
        if d.aboveIsGood:
          d.above
        else:
          @[d.params.columns]
      )
      d.aboveIsGood = false
      result = true

proc readRows(d: var Decoder, src: openArray[byte]): DecodeStatus =
  ## Reads rows until the picture ends or cannot go on.
  var passed = false
  var next = d.toNextRow(src)
  while next == Next.Row:
    let start = d.pos
    let rowEnd = d.readRow(src)
    if rowEnd == RowEnd.Whole:
      d.keepRow()
      next = d.toNextRow(src)
    elif d.passDamage(src, start):
      passed = true
      next = d.toNextRow(src)
    elif rowEnd == RowEnd.Cut:
      next = Next.CutRow
    else:
      next = Next.Junk
  let anyHeight = d.params.rows < 1
  if passed:
    result = dsDamaged
  elif d.hasAllRows:
    result = dsWhole # whatever follows them
  elif next == Next.Junk:
    result = dsDamaged
  elif d.rows > 0 and (
    next == Next.BlockEnd and (anyHeight or d.params.endOfBlock) or
    next == Next.DataEnd and anyHeight and not d.params.endOfBlock
  ):
    result = dsWhole
  else:
    result = dsCut

proc ccittDecode*(
    src: openArray[byte], params: CcittParams, maxPixels: Natural
): RawImage =
  ## Decodes fax data into samples of one component of one bit.
  ##
  ## The height is the number of rows read. When the data is cut or damaged before `rows`
  ## rows, it is `rows`, and the rest is white. With `endOfBlock` there can be more rows than
  ## `rows`, and also fewer in a picture that is `dsWhole`.
  ##
  ## In Group 4, one end-of-line code before a row is passed over, whatever `endOfLine`
  ## says. Two in a row end the picture. Damage ends the picture, except in Group 3 data
  ## with end-of-line codes: there reading goes on at the next line. The row above stands in
  ## for a damaged row, or a white one when that was damaged too. A row coded against a
  ## damaged one counts as damaged. The status is then `dsDamaged`, and `decodedRows` counts
  ## up to the last good row. Uncompressed mode and other extensions are not supported and
  ## count as damage.
  ##
  ## The status says how the picture ends. `dsWhole`: every one of `rows` was read without
  ## damage, or the pattern ended a picture that has a row, or, with `rows` unknown and
  ## `endOfBlock` false, the data ended between rows. `dsCut`: the data ended inside a row or
  ## before `rows` rows, or no row was read; the rest up to `rows` is white. `dsDamaged`: a
  ## row could not be read, and the picture ended there or went on past it. Pass the image's
  ## height as `rows` when it is known: with `rows` unknown and `endOfBlock` false, a picture
  ## that was cut between two rows is `dsWhole` with the rows read.
  ##
  ## Raises `PdfLimitError` when the picture would pass `maxPixels` pixels: for `rows` rows,
  ## or one if they are not known, before anything is read, and otherwise before the row that
  ## would pass it. Raises `PdfError` when `columns` is below 1.
  let columns = params.columns
  if columns < 1:
    raise newException(PdfError, "CCITTFaxDecode: /Columns is " & $columns)
  let maxRows = maxPixels div columns
  if max(params.rows, 1) > maxRows:
    raise limitError("maxPixels")
  var d = Decoder(
    params: params,
    above: @[columns, columns, columns],
    aboveIsGood: true,
    rowBytes: columns div 8 + ord(columns mod 8 > 0),
    maxRows: maxRows,
  )
  let status = d.readRows(src)
  if status != dsWhole and d.rows < params.rows:
    d.addWhite(params.rows - d.rows)
    d.rows = params.rows
  result = RawImage(
    width: columns,
    height: d.rows,
    components: 1,
    bitsPerComponent: 1,
    samples: move(d.samples),
    status: status,
    decodedRows: d.decodedRows,
  )
