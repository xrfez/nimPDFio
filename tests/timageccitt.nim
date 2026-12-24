## Without the module this file does not compile. Each check in it was also taken out alone
## and a block here failed: the limit before reading and at each row; a width below 1; codes
## that run past the data (a cut was called damage) or mean nothing; runs and shifts that
## leave the row or go back; what is left of a line; a row coded against a damaged one; runs
## of no pixels; the 11 zeros and the 1 of an end-of-line code, and the zeros before it that
## are not its own; both patterns, whole, in part and without the bits between; the row count
## without `endOfBlock`; the fill of `encodedByteAlign`; `endOfLine`; the row that stands in
## for a damaged one; damage in Group 4 or behind the last row; and every line that chooses
## the status. Treating one Group 4 end-of-line code as junk left the 8 by 1 picture with
## height 0; requiring a code before every later row, or realigning past one that ends on a
## byte boundary, failed the same block. Swapping two codes of a run or changing a shift
## failed on libtiff's pictures.
##
## Fax pictures (`nimPDFio/images/ccitt`) in every kind of coding and with each parameter:
## whole, cut, damaged and at the limits. The encoder here is plain and writes bits as text.
## It takes the code words of `ccitttables`, which are checked by pictures that libtiff 4.5.0
## encoded: `Faxes` has every code of a mode and `Ladder` every code of a run.

import std/[assertions, random, sequtils, strutils]
import nimPDFio/[limits, objects]
import nimPDFio/images/[ccitt, ccitttables, raw]
import ./fuzz/fccitt

const
  NoLimit = 1 shl 24
  Mark = "000000000001"
  # The columns where each row of `Faxes` changes colour.
  FaxChanges = [
    @[8, 16],
    @[9, 15],
    @[11, 13],
    @[14, 16],
    @[11, 13],
    @[2, 4, 11, 13],
    @[11, 13],
    @[0],
    @[0],
    @[],
  ]
  LadderColumns = 5184
  # Rows alone in Group 3, by libtiff 4.5.0. For each run above 0 that has a code: as many
  # white pixels, as many black ones, and white to the end. The last row begins with a black
  # pixel.
  Ladder =
    "0011d00f80f99800be03e03e96003100f80fad800db01f01f59001c301f01f25001e201f01f55001f180" &
    "f80fa9800cc501f01f0b001a0803e03e0a00270803e03e5a00280a03e03e5600240701f01f290010c100" &
    "7c07c5c00740701f01f15001d43003e03e26003502e03e03e36003583003e03e060029c0801f01f30002" &
    "303380f80f93001101a007c07d4000970d803e03e0c004183701f01f10002101400f80fa70015005c07c" &
    "07ea0015606007c07f40012619403e03e4000a40cb01f01f3800980cc01f01f98008106680f80ff00081" &
    "83400f80fd8008d03480f80fb8008d83500f80f9a8008903580f80f198008986900f80f258008a06980f" &
    "80f2d8008a86a00f80f2c8008b06a80f80f128008b86b00f80f2a8009406b80f80f298009483600f80f0" &
    "58009503680f80f028009586d00f80f168009606d80f80f158009682a00f80f148008202a80f80f0b800" &
    "8282b00f80f0a8008502b80f80f098008583200f80f0d800a903280f80f01800a982900f80f180015405" &
    "301f01e26002aa04803e03ca0004900dc07c07818009281c00f80f080015802701f01e4e002b205003e0" &
    "3d5000ad02c00f80f68002b60b203e03c4000a501580f80f1c0052c0b007c07a6002640b403e03dc0026" &
    "60cc03e03d6002680ce03e03ce003b3503c3701f01e3500191a86406e03e0386a002b9a86486e03e02c6" &
    "a002dcd416c3701f0143500136350330dc07c048d4004dcd40d03701f0186a002c86a06a1b80fa6cd400" &
    "594d40d81b80fa68d4005a0d40da1b80fa60d40059cd40941b80fb68d4005986a04b0dc07db06a002cd3" &
    "502606e03ed635001691a81343701f6a1a800b4cd40e41b80fb48d4005a86a0730dc07d986a002d53503" &
    "a06e03ed06a002d63503a86e03ec86a002d73503b06e03e6c6a002d83503b86e03eb9a800b64d40a41b8" &
    "0fecd4005b46a0530dc078d4005b66a0540dc070d4005306a0550dc058d4005326a05a0dc050d4005346" &
    "a05b0dc048d400583503206e030d4005366a0650dd366a002020d40406e9a350010186a030374c1a8008" &
    "0d3501a1bb68d4004048d4048376c1a8008099a80986ed635001014350140dda86a00202a6a02a1bb48d" &
    "4004058d405837661a80080b9a80b86ed06a0020386a0381bb21a80080e9a80e86e6c6a00203c6a03c1b" &
    "ae6a00203e6a03e1becd4004d500f80f9a00"

type
  Rows = seq[string] ## A `0` for each white pixel and a `1` for each black one.
  Marking = enum ## Where the encoder puts end-of-line codes.
    mkNone
    mkBefore ## before each row
    mkFilled ## the same, with fill so that they end on a whole byte

func toRow(changes: openArray[int], columns: int): string =
  result = repeat('0', columns)
  for i in countup(0, changes.high, 2):
    let last =
      if i < changes.high:
        changes[i + 1]
      else:
        columns
    for column in changes[i] ..< last:
      result[column] = '1'

func toBytes(bits: string): seq[byte] =
  result = newSeq[byte]((bits.len + 7) div 8)
  for i, bit in bits:
    if bit == '1':
      result[i div 8] = result[i div 8] or byte(128 shr (i mod 8))

func toSamples(rows: Rows, blackIs1 = false): string =
  ## Rows as a picture holds them, with white behind the last pixel.
  result = ""
  for row in rows:
    for bits in row.toBytes:
      result.add char(
        if blackIs1:
          bits
        else:
          not bits
      )

func endOf(row: string, start: int, colour: char): int =
  ## Where the pixels of `colour` that begin at `start` end.
  result = start
  while result < row.len and row[result] == colour:
    inc result

func runCode(run: int, colour: char): string =
  let (ends, parts) =
    if colour == '1':
      (BlackEnds, BlackParts)
    else:
      (WhiteEnds, WhiteParts)
  result = ""
  var left = run
  while left >= 2560:
    result.add LongParts[^1]
    left -= 2560
  if left >= 1792:
    result.add LongParts[(left - 1792) div 64]
  elif left >= 64:
    result.add parts[left div 64 - 1]
  result.add ends[left mod 64]

func alone(row: string): string =
  result = ""
  var column = 0
  var colour = '0'
  while column < row.len:
    let stop = row.endOf(column, colour)
    result.add runCode(stop - column, colour)
    column = stop
    colour = if colour == '0': '1' else: '0'

func shiftCode(shift: int): string =
  result = ""
  for (word, code) in ModeCodes:
    if code.mode == mVertical and code.shift == shift:
      result = word

func against(row, above: string): string =
  ## The rules of T.6 taken word by word, on pixels.
  result = ""
  var column = -1 # a0
  var colour = '0'
  while column < row.len:
    let start = max(column, 0)
    let other = if colour == '0': '1' else: '0'
    let change = row.endOf(start, colour) # a1
    var next = column + 1 # b1
    while next < row.len and
        not (above[next] == other and (next == 0 or above[next - 1] == colour)):
      inc next
    let after = above.endOf(next, other) # b2
    if after < change:
      result.add "0001"
      column = after
    elif abs(change - next) <= 3:
      result.add shiftCode(change - next)
      column = change
      colour = other
    else:
      let stop = row.endOf(change, other) # a2
      result.add "001" & runCode(change - start, colour) & runCode(stop - change, other)
      column = stop

func blockEnd(k: int): string =
  if k < 0:
    Mark.repeat(2)
  elif k == 0:
    Mark.repeat(6)
  else:
    (Mark & "1").repeat(6)

func encode(rows: Rows, p: CcittParams, marking = mkNone): string =
  ## Bits of a whole picture. With K above 0 every third row is coded alone.
  result = ""
  var above = repeat('0', p.columns)
  for i, row in rows:
    if marking == mkFilled:
      while (result.len + Mark.len) mod 8 != 0:
        result.add '0'
    elif p.encodedByteAlign:
      while result.len mod 8 != 0:
        result.add '0'
    if marking != mkNone:
      result.add Mark
    let isAlone = p.k == 0 or p.k > 0 and i mod 3 == 0
    if p.k > 0:
      result.add if isAlone: '1' else: '0'
    result.add if isAlone:
      row.alone
    else:
      row.against(above)
    above = row
  if p.endOfBlock:
    result.add blockEnd(p.k)

proc decode(bits: string, p: CcittParams, room = NoLimit): RawImage =
  ccittDecode(bits.toBytes, p, room)

proc check(
    image: RawImage, rows: Rows, status = rsWhole, decoded = -1, blackIs1 = false
) =
  ## `decoded` is the number of rows that were read, when it is not all of them.
  doAssert image.height == rows.len, "height is " & $image.height
  doAssert image.samples == rows.toSamples(blackIs1), "samples differ"
  doAssert image.status == status, $image.status
  doAssert image.decodedRows == (if decoded < 0: rows.len else: decoded),
    "decodedRows is " & $image.decodedRows

proc randomRow(rng: var Rand, columns: int, above: string): string =
  ## Long and short runs, or the row above with some changes moved.
  result = ""
  if rng.rand(3) == 0:
    var colour = rng.sample("01")
    while result.len < columns:
      result.add repeat(colour, 1 + rng.rand(1 shl rng.rand(12)))
      colour = if colour == '0': '1' else: '0'
    result.setLen(columns)
  else:
    result = above
    for column in 1 ..< columns:
      if above[column] != above[column - 1] and rng.rand(1) == 0:
        for i in max(0, column - rng.rand(4)) ..< column:
          result[i] = above[column]

proc randomRows(rng: var Rand, columns, count: int): Rows =
  result = @[]
  var row = repeat('0', columns)
  for _ in 1 .. count:
    row = rng.randomRow(columns, row)
    result.add row

let faxRows = FaxChanges.mapIt(it.toRow(24))
let white = repeat('0', 24)

proc whites(count: int): Rows =
  newSeqWith(count, white)

block picturesOfAnotherEncoder:
  for fax in Faxes:
    let image = ccittDecode(fax.data.toOpenArrayByte(0, fax.data.high), fax.params, 240)
    doAssert image.width == 24 and image.components == 1 and image.bitsPerComponent == 1
    image.check(faxRows)

block everyRunOfAnotherEncoder:
  var rows: Rows = @[]
  for run in toSeq(1 .. 63) & toSeq(countup(64, 2560, 64)):
    rows.add @[run, 2 * run].toRow(LadderColumns)
  rows.add @[0, 1].toRow(LadderColumns)
  let data = parseHexStr(Ladder)
  let p = CcittParams(columns: LadderColumns, endOfBlock: false)
  ccittDecode(data.toOpenArrayByte(0, data.high), p, NoLimit).check(rows)

block roundTrips:
  var rng = initRand(9)
  for columns in [1, 7, 8, 9, 31, 64, 1728, 2600, 5200]:
    for k in [-1, 0, 4]:
      for marking in Marking:
        for flags in 0 .. 7:
          let rows = rng.randomRows(columns, 1 + rng.rand(8))
          let p = CcittParams(
            k: k,
            columns: columns,
            # Needed only for codes in the fill, and allowed wherever there are codes.
            endOfLine: marking != mkNone,
            encodedByteAlign: (flags and 1) != 0,
            endOfBlock: (flags and 2) != 0,
            blackIs1: (flags and 4) != 0,
          )
          rows.encode(p, marking).decode(p).check(rows, blackIs1 = p.blackIs1)

block defaults:
  let p = CcittParams()
  doAssert p.k == 0 and p.columns == 1728 and p.rows == 0 and p.endOfBlock
  doAssert not (p.endOfLine or p.encodedByteAlign or p.blackIs1)
  doAssert p.damagedRowsBeforeError == 0
  let rows = @[@[100, 900].toRow(1728)]
  rows.encode(p).decode(p).check(rows)

block rowsAndEndOfBlock:
  for k in [-1, 0, 4]:
    let whole = CcittParams(k: k, columns: 24)
    let open = CcittParams(k: k, columns: 24, endOfBlock: false)
    var few = whole
    few.rows = 4
    var many = whole
    many.rows = 12
    let bits = faxRows.encode(whole)
    # The pattern decides, not the number of rows.
    bits.decode(few).check(faxRows)
    bits.decode(many).check(faxRows)
    # Without `endOfBlock` it is the other way round.
    few.endOfBlock = false
    many.endOfBlock = false
    bits.decode(few).check(faxRows[0 ..< 4])
    bits.decode(many).check(faxRows & whites(2), rsCut, 10)
    # No pattern: it is missed, unless it was not promised or no row is missing.
    let bare = faxRows.encode(open)
    bare.decode(open).check(faxRows)
    bare.decode(whole).check(faxRows, rsCut)
    # Fill is not a part of the pattern.
    (bare & repeat('0', 40)).decode(whole).check(faxRows, rsCut)
    bare.decode(many).check(faxRows & whites(2), rsCut, 10)
    var exact = whole
    exact.rows = 10
    bare.decode(exact).check(faxRows)
    # What stands behind the last row does not matter then.
    (bare & "00000001").decode(exact).check(faxRows)
    exact.endOfBlock = false
    (bare & bare).decode(exact).check(faxRows)

block noRows:
  for k in [-1, 0, 4]:
    for data in ["", "0000000000000000", blockEnd(k)]:
      for endOfBlock in [false, true]:
        var p = CcittParams(k: k, columns: 24, endOfBlock: endOfBlock)
        data.decode(p).check(@[], rsCut)
        p.rows = 2
        data.decode(p).check(@[white, white], rsCut, 0)

block otherEndsOfBlock:
  # Six codes without the bit that K above 0 puts after each, and patterns cut short.
  for (k, patterns) in {
    0: @[Mark.repeat(2), Mark.repeat(5)],
    4: @[(Mark & "1").repeat(2), Mark.repeat(6), Mark.repeat(2)],
  }:
    let p = CcittParams(k: k, columns: 24)
    let bits = faxRows.encode(CcittParams(k: k, columns: 24, endOfBlock: false))
    for pattern in patterns:
      (bits & pattern).decode(p).check(faxRows)
  # What follows the pattern is not read.
  for k in [-1, 0, 4]:
    let p = CcittParams(k: k, columns: 24)
    (faxRows.encode(p) & faxRows.encode(p)).decode(p).check(faxRows)
  # Fewer codes than the pattern of Group 3 has do not end a picture that goes on.
  let p = CcittParams(columns: 24)
  (Mark.repeat(3) & faxRows.encode(p, mkBefore)).decode(p).check(faxRows)

block endOfLineCodes:
  # Fill of any length can stand before a code.
  let p = CcittParams(columns: 24)
  var bits = ""
  for row in faxRows:
    bits.add repeat('0', 1000) & Mark & row.alone
  bits.add blockEnd(0)
  bits.decode(p).check(faxRows)

block byteAlign:
  # The fill and the seven zeros that begin this run look like an end-of-line code.
  let rows = @[@[1, 2].toRow(1800), @[1792].toRow(1800), @[1792, 1799].toRow(1800)]
  for k in [-1, 0, 4]:
    let p = CcittParams(k: k, columns: 1800, encodedByteAlign: true)
    rows.encode(p).decode(p).check(rows)
  # Codes in the fill, but none before the first row, are found with `endOfLine` only.
  var p = CcittParams(columns: 24, encodedByteAlign: true, endOfLine: true)
  let some = faxRows[5 ..^ 1]
  let bits = some.encode(p, mkFilled)[16 ..^ 1]
  bits.decode(p).check(some)
  p.endOfLine = false
  doAssert bits.decode(p).status == rsDamaged
  # Without any codes `endOfLine` does no harm.
  p.endOfLine = true
  faxRows.encode(p).decode(p).check(faxRows)
  # The pattern of Group 4 need not start on a whole byte.
  p = CcittParams(k: -1, columns: 24, encodedByteAlign: true)
  for count in 1 .. faxRows.len:
    faxRows[0 ..< count].encode(p).decode(p).check(faxRows[0 ..< count])

func lines(rows: Rows, p: CcittParams): seq[string] =
  ## The bits of each row with the end-of-line code before it.
  var open = p
  open.endOfBlock = false
  let bits = rows.encode(open, mkBefore)
  result = bits.split(Mark)[1 ..^ 1].mapIt(Mark & it)

block damagedLines:
  # A damaged row is as the one above it, or white after another damaged one.
  let good = @[@[2, 4], @[6, 8], @[10, 12], @[14, 16], @[18, 20]].mapIt(it.toRow(24))
  let p = CcittParams(columns: 24, endOfBlock: false)
  let faults = {
    "no such code": "0000000011",
    "uncompressed mode": "0000000011111",
    "a short row": runCode(3, '0') & runCode(4, '1'),
    "a long run": runCode(3, '0') & runCode(22, '1'),
    "a long run in two codes": runCode(3, '0') & runCode(64, '1'),
    "a run too many": good[1].alone & runCode(5, '1'),
    "nothing": "1",
  }
  for (what, fault) in faults:
    var parts = good.lines(p)
    parts[1] = Mark & fault
    var expected = good
    expected[1] = good[0]
    parts.join.decode(p).check(expected, rsDamaged)
    parts[2] = Mark & fault
    expected[2] = white
    parts.join.decode(p).check(expected, rsDamaged)
    # A first row has nothing above it.
    parts = good.lines(p)
    parts[0] = Mark & fault
    expected = good
    expected[0] = white
    parts.join.decode(p).check(expected, rsDamaged)
  # A damaged last row that no code ends is not there.
  var parts = good.lines(p)
  parts[4] = Mark & "0000000011"
  parts.join.decode(p).check(good[0 .. 3], rsDamaged)
  # How many damaged rows a file allows changes nothing.
  parts = good.lines(p)
  parts[1] = Mark & "0000000011"
  for allowed in [0, 1, 5]:
    var q = p
    q.damagedRowsBeforeError = allowed
    parts.join.decode(q).check(@[good[0], good[0]] & good[2 .. 4], rsDamaged)

block damageAndRows:
  let good = @[@[2, 4], @[6, 8], @[10, 12]].mapIt(it.toRow(24))
  var p = CcittParams(columns: 24, rows: 3)
  var parts = good.lines(p)
  # All rows are there, so damage behind them is not the picture's.
  (parts.join & Mark & "0000000011" & Mark & good[0].alone).decode(p).check(good)
  # With an unknown number of rows it is, and a row without its code is not taken.
  p.rows = 0
  (parts.join & good[0].alone).decode(p).check(good, rsDamaged)
  p.rows = 3
  # Only the last good row counts as decoded.
  parts[2] = Mark & "0000000011" & Mark
  parts.join.decode(p).check(@[good[0], good[1], good[1]], rsDamaged, 2)
  p.rows = 5
  parts.join.decode(p).check(@[good[0], good[1], good[1], white, white], rsDamaged, 2)

block damageWithoutCodes:
  # `endOfLine` says that there are codes when the first row has none before it.
  let good = @[@[2, 4], @[6, 8], @[10, 12]].mapIt(it.toRow(24))
  var p = CcittParams(columns: 24, endOfBlock: false, endOfLine: true)
  let rest = good.lines(p)[1 ..^ 1].join
  ("0000000011" & rest).decode(p).check(@[white, good[1], good[2]], rsDamaged)
  p.endOfLine = false
  ("0000000011" & rest).decode(p).check(@[], rsDamaged)
  # The zeros that end the first row are not a part of the next code.
  p.endOfLine = true
  let zeros = @[2, 21].toRow(24)
  doAssert zeros.alone.endsWith("1000")
  (zeros.alone & "0000000011" & rest).decode(p).check(
    @[zeros, zeros, good[1], good[2]], rsDamaged
  )
  p.endOfLine = false
  # No codes at all: the picture ends at the damage.
  (good[0].alone & "0000000011" & good[1].alone).decode(p).check(@[good[0]], rsDamaged)

block damageInMixedCoding:
  # Rows 0, 3 and 6 are coded alone; those after a damaged row need the next such row.
  let p = CcittParams(k: 4, columns: 24, endOfBlock: false)
  let good = (0 .. 7).mapIt(@[it + 1, it + 9].toRow(24))
  var parts = good.lines(p)
  parts[3] = Mark & "1" & "0000000011"
  var expected = good
  expected[3] = good[2]
  expected[4] = white
  expected[5] = white
  parts.join.decode(p).check(expected, rsDamaged)
  parts = good.lines(p)
  parts[1] = Mark & "0" & "0000001111" # uncompressed mode
  expected = good
  expected[1] = good[0]
  expected[2] = white
  parts.join.decode(p).check(expected, rsDamaged)

block damageInGroup4:
  let above = @[8, 16].toRow(24)
  let start = above.against(white)
  # Damage still ends a Group 4 picture. An end-of-line code does not: it is passed over.
  let p = CcittParams(k: -1, columns: 24, rows: 3, endOfLine: true)
  for (what, fault) in {
    "uncompressed mode": "0000001111",
    "no such code": "0000000111",
    "a change left of the last one":
      "001" & runCode(3, '0') & runCode(4, '1') & "0000010",
    "a change right of the row": "11" & "011",
    "a long run": "001" & runCode(20, '0') & runCode(5, '1'),
    "a run after a full row": "001" & runCode(24, '0') & runCode(1, '1'),
  }:
    let bits = start & fault & repeat('1', 40) & blockEnd(-1)
    doAssert bits.decode(p) ==
      RawImage(
        width: 24,
        height: 3,
        components: 1,
        bitsPerComponent: 1,
        samples: @[above, white, white].toSamples,
        status: rsDamaged,
        decodedRows: 1,
      ), what

func withMarks(
    rows: Rows, which: openArray[bool], p: CcittParams, filled: bool
): string =
  ## Group 4 bits. `which` says which rows have an end-of-line code before them.
  result = ""
  var above = repeat('0', p.columns)
  for i, row in rows:
    if filled and which[i]:
      while (result.len + Mark.len) mod 8 != 0:
        result.add '0'
    elif p.encodedByteAlign:
      while result.len mod 8 != 0:
        result.add '0'
    if which[i]:
      result.add Mark
    result.add row.against(above)
    above = row
  if p.endOfBlock:
    if filled:
      while (result.len + Mark.len) mod 8 != 0:
        result.add '0'
    result.add blockEnd(p.k)

block group4EndOfLine:
  # 8 x 1, one end-of-line code, 3 white and 5 black, the end pattern. With the refusal
  # of that code put back, the picture stays white (height 0).
  let one = @[@[3].toRow(8)]
  for endOfLine in [false, true]:
    let p = CcittParams(k: -1, columns: 8, endOfLine: endOfLine)
    one.encode(p, mkBefore).decode(p).check(one)
    var asked = p
    asked.rows = 1
    one.encode(p, mkBefore).decode(asked).check(one)
  # Before every row, and before the first only: later rows need no code of their own.
  let rows = faxRows
  for endOfLine in [false, true]:
    var p = CcittParams(k: -1, columns: 24, endOfLine: endOfLine)
    rows.encode(p, mkBefore).decode(p).check(rows)
    let firstOnly = rows.withMarks(@[true] & newSeq[bool](rows.len - 1), p, false)
    firstOnly.decode(p).check(rows)
    # A code before some rows, not all, and not only the first.
    var which = newSeq[bool](rows.len)
    for i in countup(1, rows.high, 3):
      which[i] = true
    rows.withMarks(which, p, false).decode(p).check(rows)
  # Fill so the code ends on a byte boundary, with and without `encodedByteAlign`.
  # Realigning past that code reads the row from the middle of it.
  let whites2 = @[white, white]
  for endOfLine in [false, true]:
    for align in [false, true]:
      let p =
        CcittParams(k: -1, columns: 24, endOfLine: endOfLine, encodedByteAlign: align)
      whites2.withMarks(@[true, true], p, true).decode(p).check(whites2)
      rows.withMarks(newSeqWith(rows.len, true), p, true).decode(p).check(rows)
  # The fill and the zeros that begin a vertical code can look like one code. The row
  # still starts on the byte boundary.
  let falseRow = @[4].toRow(8)
  let falseNext = @[7].toRow(8)
  let falseRows = @[falseRow, falseNext]
  let aligned = CcittParams(k: -1, columns: 8, encodedByteAlign: true)
  doAssert falseRows.withMarks(@[false, false], aligned, false).decode(aligned).samples ==
    falseRows.toSamples
  # Two codes in a row end the picture. What follows them is not read. One at the end
  # of the data is not the pattern: the row it stood before may be missing.
  let p = CcittParams(k: -1, columns: 24)
  let head =
    rows[0 .. 2].encode(CcittParams(k: -1, columns: 24, endOfBlock: false), mkBefore)
  (head & blockEnd(-1) & rows.encode(p)).decode(p).check(rows[0 .. 2])
  (head & Mark).decode(p).check(rows[0 .. 2], rsCut)
  # A damaged row is not passed, even when a code stands after it and a good row follows.
  var q = p
  q.rows = 3
  let junk = rows[0].against(white) & "0000001111" & Mark & rows[1].against(rows[0])
  (Mark & junk & blockEnd(-1)).decode(q).check(@[rows[0], white, white], rsDamaged, 1)
  # `endOfLine` without any code changes nothing.
  rows.encode(p).decode(CcittParams(k: -1, columns: 24, endOfLine: true)).check(rows)

block oddButClear:
  # Runs of no pixels, a pass to the end of the row, and a shift that makes no run.
  let p = CcittParams(k: -1, columns: 24)
  let above = @[8, 16].toRow(24)
  let start = above.against(white)
  let none = runCode(0, '0') & runCode(0, '1')
  let odd =
    "001" & none & "001" & runCode(0, '0') & runCode(3, '1') & "001" & none & "001" &
    runCode(21, '0') & runCode(0, '1')
  (start & odd & blockEnd(-1)).decode(p).check(@[above, @[0, 3].toRow(24)])
  (white.against(white) & "0001" & blockEnd(-1)).decode(p).check(@[white, white])
  let split = "001" & runCode(5, '0') & runCode(0, '1') & "111"
  # The next row sees the pixels, not the run that is none.
  (start & split & "111" & blockEnd(-1)).decode(p).check(@[above, above, above])
  # In a row alone: 4 white, no black, 4 white, 16 black.
  let alone = CcittParams(columns: 24)
  let runs = runCode(4, '0') & runCode(0, '1') & runCode(4, '0') & runCode(16, '1')
  (runs & blockEnd(0)).decode(alone).check(@[@[8].toRow(24)])

proc checkCuts(data: seq[byte], p: CcittParams) =
  ## Every part of `data` from its start is cut, and keeps the rows that are whole.
  var last = 0
  for stop in 0 ..< data.len:
    let image = ccittDecode(data.toOpenArray(0, stop - 1), p, NoLimit)
    doAssert image.status == rsCut, $image.status & " at " & $stop
    let read = image.decodedRows
    doAssert read in last .. 9
    last = read
    image.check(faxRows[0 ..< read] & whites(max(p.rows - read, 0)), rsCut, read)
  doAssert last >= 8

block cutAnywhere:
  # The rows that are whole stay; a cut is never taken for damage or for a whole picture.
  for k in [-1, 0, 4]:
    for marking in Marking:
      for rows in [0, 10]:
        var p = CcittParams(k: k, columns: 24, rows: rows)
        p.encodedByteAlign = marking == mkFilled
        p.endOfLine = marking == mkFilled
        var bare = p
        bare.endOfBlock = false
        faxRows.encode(bare, marking).toBytes.checkCuts(p)
  # Group 4 with a code before some rows, the first of them not before the first row.
  for marked in [@[1, 4, 7], @[1, 2, 3, 4, 5, 6, 7, 8, 9], @[9]]:
    for filled in [false, true]:
      for rows in [0, 10]:
        let p = CcittParams(k: -1, columns: 24, rows: rows)
        let bare = CcittParams(k: -1, columns: 24, endOfBlock: false)
        let which = toSeq(0 .. 9).mapIt(it in marked)
        faxRows.withMarks(which, bare, filled).toBytes.checkCuts(p)

block cutInACode:
  # Six of the seven bits of "3 to the right", then nothing: with a 0 it would be "3 to the
  # left", and that change would lie before the last one.
  let above = @[8, 16].toRow(24)
  let bits = above.against(white) & "001" & runCode(2, '0') & runCode(5, '1') & "000001"
  doAssert bits.len == 32
  bits.decode(CcittParams(k: -1, columns: 24)).check(@[above], rsCut)

template limitAt(bits: string, p: CcittParams, room: int) =
  block:
    try:
      discard bits.decode(p, room)
      doAssert false, "passed the limit"
    except PdfLimitError as e:
      doAssert e.limit == "maxPixels"

block limits:
  for k in [-1, 0, 4]:
    var p = CcittParams(k: k, columns: 24)
    let bits = faxRows.encode(p)
    bits.decode(p, 240).check(faxRows)
    bits.limitAt(p, 239)
    # The rows that are claimed count, before any is read.
    p.rows = 10
    "".decode(p, 240).check(whites(10), rsCut, 0)
    "".limitAt(p, 239)
    p.rows = high(int)
    "".limitAt(p, high(int))
    # So does one row of a picture whose rows are not known.
    p.rows = 0
    "".limitAt(p, 23)
    # A width costs nothing until a row of it was read.
    p.columns = high(int)
    "".decode(p, high(int)).check(@[], rsCut)
    "".limitAt(p, high(int) - 1)
    # Rows that stand in for damaged ones count as well.
  let damaged = (Mark & "0000000011").repeat(3) & Mark
  let p = CcittParams(columns: 24)
  damaged.decode(p, 72).check(whites(3), rsDamaged, 0)
  damaged.limitAt(p, 71)

block hugeRows:
  # Sums of columns near the largest number are refused, not passed on.
  let p = CcittParams(k: -1, columns: high(int))
  for bits in ["011", "010" & "001" & runCode(2, '1') & runCode(0, '0')]:
    let image = (bits & "11111111").decode(p, high(int))
    doAssert image.height == 0 and image.status == rsDamaged, $image.status

block impossibleParameters:
  for columns in [0, -1, low(int)]:
    try:
      discard "1".decode(CcittParams(k: -1, columns: columns))
      doAssert false, "columns " & $columns
    except PdfLimitError:
      doAssert false, "not a limit"
    except PdfError as e:
      doAssert $columns in e.msg
  # Rows below 0 are not known.
  let p = CcittParams(k: -1, columns: 24, rows: low(int))
  faxRows.encode(p).decode(p).check(faxRows)

block fuzzTwin:
  var rng = initRand(4)
  for seed in ccittSeeds():
    for stop in 0 .. seed.len:
      checkCcitt(seed.toOpenArrayByte(0, stop - 1))
    for _ in 1 .. 2000:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] = rng.rand(char)
      checkCcitt(damaged.toOpenArrayByte(0, damaged.high))
