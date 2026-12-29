## Without the module this file does not compile, and every text region was refused by name.
## Each check in it was also taken out alone and a proc here failed: the end of the data, with
## 3 in place of 2 bytes behind the marker, and 2 and 4 in place of 3 without it; a number out
## of band; a symbol number past the dictionary; an instance too many; the letters after the
## marker of a region that claims too many, and that only the first strip there ends it; a last
## strip that begins on the marker, drawn and not whole; the marker of a whole region; the
## offsets that only strips of more than one row have; the
## numbers of a single symbol; each edge of the region, and that a symbol beside it costs
## nothing; the pixels pasted and the instances, both counted; a region that claims none; the
## rows shown of a cut one. In jbig2.nim: the sign of the gap; both refusals by name; an
## intermediate region; a header that is cut, for the region and for `certainRows`; a region
## without data; an operator that does not exist; a region without a dictionary, and one whose
## dictionary is missing; the faults and the status of both kinds of loss; the end of the input
## inside a region; a region before the page; the pixels of a region. In jbig2symbols.nim: the
## limit of pasted pixels, and that 8 times a large one does not overflow.
##
## The text regions of JBIG2 (`nimPDFio/images/jbig2text`) as `nimPDFio/images/jbig2` puts them
## on a page. The encoder follows the steps of ITU-T T.88 6.4.5, corner by corner, from the
## places of the letters; the pictures are painted from the same places pixel by pixel.

import std/[algorithm, assertions, math, random, strutils, times]
import nimPDFio/[limits, objects]
import nimPDFio/images/[jbig2, raw]
import ./timagejbig2arith
from ./timagejbig2generic import
  Pixels, blank, bytes, check, info, put, region, stripeEnd
from ./timagejbig2symbols import
  Letter, dictionary, encode, header, letters, segment, usual, word

type
  Layout* = object ## How a text region is coded, in the numbers of the file.
    logRows*: range[0 .. 3] ## Of the rows in a strip.
    corner*: range[0 .. 3] ## Bottom left, top left, bottom right, top right.
    isTransposed*: bool
    operator*: range[0 .. 3]
    isBlack*: bool
    gap*: range[-16 .. 15]

  Placed* = tuple[number, x, y: int] ## A symbol and where its top left pixel is.

  Encoding = object ## A region while it is encoded.
    e: ArithEncoder
    strips, starts, steps, offsets, numbers: EncoderContexts
    codeLength: int

const
  NoLimit = 1 shl 24
  Unknown = 0xFFFF_FFFF'i64
  Upright = Layout(corner: 1) ## Every number of the flags but the corner is 0.

let globals = dictionary(1, word) ## What most tests use as the globals.

func sizeOf(symbols: openArray[Letter], number: int): tuple[width, height: int] =
  ## A number that no symbol has moves the next one by nothing.
  if number < symbols.len:
    result = (symbols[number].width, symbols[number].height)
  else:
    result = (1, 1)

proc start(count: int): Encoding =
  ## For numbers of as many symbols.
  result = Encoding(
    e: initArithEncoder(),
    strips: initIntegerContexts(),
    starts: initIntegerContexts(),
    steps: initIntegerContexts(),
    offsets: initIntegerContexts(),
  )
  while 1 shl result.codeLength < count:
    inc result.codeLength
  result.numbers = newSeq[EncoderContext](1 shl result.codeLength)

proc finish(s: sink Encoding): string =
  result = ""
  for value in s.e.finish():
    result.add char(value)

func coordinates(
    layout: Layout, symbols: openArray[Letter], placed: Placed
): tuple[s, t: int] =
  ## Those of the corner that the layout names, along the strip and across it.
  let (width, height) = symbols.sizeOf(placed.number)
  let x = placed.x + (if layout.corner >= 2: width - 1 else: 0)
  let y = placed.y + (if layout.corner in [0, 2]: height - 1
  else: 0)
  result =
    if layout.isTransposed:
      (y, x)
    else:
      (x, y)

proc standsOnMark(data: string, shifts: int): bool =
  ## After `shifts` renormalizations the decoder has FF AC under it. The encoder's shift
  ## count and the finished bytes say so: the decoder reads two bytes ahead, and is not asked.
  var pos = 0
  var bitsLeft = 0
  proc takeByte() =
    let cur =
      if pos < data.len:
        uint8(data[pos])
      else:
        0xFF'u8
    let next =
      if pos + 1 < data.len:
        uint8(data[pos + 1])
      else:
        0xFF'u8
    if cur != 0xFF:
      inc pos
      bitsLeft = 8
    elif next <= 0x8F:
      inc pos
      bitsLeft = 7
    else:
      bitsLeft = 8

  if data.len > 0:
    takeByte()
    bitsLeft -= 7
    for _ in 1 .. shifts:
      if bitsLeft == 0:
        takeByte()
      dec bitsLeft
    if pos + 1 < data.len:
      let here = uint8(data[pos])
      let next = uint8(data[pos + 1])
      result = here == 0xFF and next == 0xAC

proc encodeCoded(
    layout: Layout, symbols: openArray[Letter], placed: openArray[Placed]
): tuple[data: string, lastOnMark: bool] =
  ## The coded data, and whether its last strip begins with the decoder on the marker.
  let rows = 1 shl layout.logRows
  var order: seq[tuple[strip, index: int]] = @[]
  for i, p in placed:
    order.add (floorDiv(layout.coordinates(symbols, p).t, rows), i)
  order.sort()
  var s = start(symbols.len)
  # The first strip is told twice, as a number to go back and one to go on.
  var strip = -3
  s.e.encodeInteger(s.strips, 3)
  var first, current = 0
  var shiftsBefore = 0
  var noted = false
  let lastStrip =
    if placed.len > 0:
      order[^1].strip
    else:
      0
  for i, (own, index) in order:
    let p = placed[index]
    let (along, across) = layout.coordinates(symbols, p)
    let (width, height) = symbols.sizeOf(p.number)
    let length = (if layout.isTransposed: height else: width) - 1
    let isLate =
      if layout.isTransposed:
        layout.corner in [0, 2]
      else:
        layout.corner >= 2
    let begin =
      if isLate:
        along - length
      else:
        along
    if i == 0 or own != strip:
      if i > 0:
        s.e.encodeOutOfBand(s.steps)
      if own == lastStrip and not noted:
        shiftsBefore = s.e.shiftsTaken
        noted = true
      s.e.encodeInteger(s.strips, own - strip)
      strip = own
      s.e.encodeInteger(s.starts, begin - first)
      first = begin
    else:
      s.e.encodeInteger(s.steps, begin - current - layout.gap)
    if rows > 1:
      s.e.encodeInteger(s.offsets, across - strip * rows)
    s.e.encodeSymbolNumber(s.numbers, s.codeLength, p.number)
    current = begin + length
  if placed.len > 0:
    s.e.encodeOutOfBand(s.steps)
  for value in s.e.finish():
    result.data.add char(value)
  result.lastOnMark = noted and standsOnMark(result.data, shiftsBefore)

proc encodeText*(
    layout: Layout, symbols: openArray[Letter], placed: openArray[Placed]
): string =
  ## The coded data by the steps of the standard. Those of one strip keep their order.
  result = layout.encodeCoded(symbols, placed).data

proc lastStripBeginsOnMark(
    layout: Layout, symbols: openArray[Letter], placed: openArray[Placed]
): bool =
  ## The decoder already has the marker before the last strip. Worked out by the encoder, so
  ## a region told cut is one the rule names, not any region the decoder happens to doubt.
  result = placed.len > 0 and layout.encodeCoded(symbols, placed).lastOnMark

func textHeader*(
    layout: Layout,
    width, height, count: int64,
    x = 0'i64,
    y = 0'i64,
    operator = 0,
    flags = 0,
): string =
  ## `operator` is that of the region, `flags` are more bits than the layout has.
  let bits =
    flags or layout.logRows shl 2 or layout.corner shl 4 or
    ord(layout.isTransposed) shl 6 or layout.operator shl 7 or ord(layout.isBlack) shl 9 or
    (layout.gap and 31) shl 10
  result =
    bytes(width, 4) & bytes(height, 4) & bytes(x, 4) & bytes(y, 4) & char(operator) &
    bytes(bits, 2) & bytes(count, 4)

func paint*(
    layout: Layout,
    symbols: openArray[Letter],
    placed: openArray[Placed],
    width, height: int,
): Pixels =
  ## The region pixel by pixel.
  result = blank(width, height, ord(layout.isBlack))
  for p in placed:
    if p.number < symbols.len and symbols[p.number].pixels.len > 0:
      result.put(symbols[p.number].pixels, p.x, p.y, layout.operator)

proc decode(data: string, room = NoLimit, globals = globals): Jbig2Picture =
  jbig2Decode(
    data.toOpenArrayByte(0, data.high),
    room,
    readGlobals(globals.toOpenArrayByte(0, globals.high), max(room, 1 shl 20)),
  )

proc text(
    placed: openArray[Placed],
    layout = Upright,
    width = 60,
    height = 40,
    x = 0'i64,
    y = 0'i64,
    operator = 0,
    claimed = -1'i64,
): string =
  ## The data of a text region's segment with the letters of `word`.
  layout.textHeader(
    width, height, if claimed < 0: placed.len.int64 else: claimed, x, y, operator
  ) & layout.encodeText(word, placed)

const line = [(0, 1, 2), (1, 7, 2), (2, 17, 2), (3, 27, 2), (4, 29, 16), (0, 3, 30)]
  ## Six letters on three strips.

proc lined(count = line.len): Pixels =
  Upright.paint(word, line[0 ..< count], 60, 40)

let page = info(60, 40)

template errorOf(body: untyped): ref PdfError =
  block:
    var error: ref PdfError = nil
    try:
      discard body
    except PdfError as e:
      error = e
    doAssert error != nil, "nothing was raised"
    error

template lacks(what: string, body: untyped) =
  let error = errorOf(body)
  doAssert error of PdfUnsupportedError, error.msg
  doAssert (ref PdfUnsupportedError)(error).feature == "JBIG2Decode: " & what, error.msg

template passesLimit(body: untyped) =
  let error = errorOf(body)
  doAssert error of PdfLimitError, error.msg
  doAssert (ref PdfLimitError)(error).limit == "maxPixels"

proc scannedBook() =
  ## Letters in the globals, and pages with a text region, whose own letters come after them.
  for kind in [6, 7]:
    (page & segment(kind, 2, text(line), @[1])).decode.check(lined())
  let more = letters(2, [(3, 3), (12, 9)])
  let every = more & word
  for i in 1 .. 2:
    let placed = [(0, 1, 1), (1, 5, 1), (2, 20, 3), (7, 30, 0), (3, 2, 25)]
    let data =
      page & dictionary(2, more) &
      segment(
        6,
        3,
        Upright.textHeader(60, 40, placed.len) & Upright.encodeText(every, placed),
        @[2, 1],
      )
    data.decode.check(Upright.paint(every, placed, 60, 40))
  # One dictionary for two regions, the second of which goes on the first.
  let second = segment(6, 4, text([(4, 30, 2)], x = 2, y = 20), @[1])
  var both = lined()
  both.put(Upright.paint(word, [(4, 30, 2)], 60, 40), 2, 20, 0)
  (page & segment(6, 2, text(line), @[1]) & second).decode.check(both)

proc checkText(
    picture: Jbig2Picture,
    shown: Pixels,
    layout: Layout,
    symbols: openArray[Letter],
    placed: openArray[Placed],
    what = "",
    faults: set[Jbig2Fault] = {},
    status = dsWhole,
    decoded = -1,
    certain = -1,
) =
  ## A region at the top of the page whose last strip begins on the marker keeps its letters
  ## and is told cut. A caller that already names a status keeps it, and the cut joins it.
  let rows = if decoded < 0: shown.len else: decoded
  var noted = faults
  var ending = status
  var known = if certain < 0: rows else: certain
  if layout.lastStripBeginsOnMark(symbols, placed):
    noted.incl jfRegionCut
    if ending == dsWhole:
      ending = dsCut
      known = 0
  picture.check(shown, noted, ending, rows, what = what, certain = known)

proc everyLayout() =
  ## Each corner, transposed or not, with each height of a strip and with each operator,
  ## letters over each other, over the edges and out of order. A tiny last strip that begins
  ## on the marker is told cut; the letters are the same.
  var rng = initRand(3)
  for corner in 0 .. 3:
    for isTransposed in [false, true]:
      for logRows in 0 .. 3:
        for round in 0 .. 9:
          let layout = Layout(
            logRows: logRows,
            corner: corner,
            isTransposed: isTransposed,
            operator: round mod 4,
            isBlack: round div 4 == 1,
            gap: [0, -16, 15, -1, 1, rng.rand(-16 .. 15)][round mod 6],
          )
          var placed: seq[Placed] = @[]
          for _ in 0 .. rng.rand(12):
            placed.add (rng.rand(word.high), rng.rand(-20 .. 60), rng.rand(-20 .. 45))
          let data = layout.textHeader(60, 40, placed.len)
          # The order in which they are put matters for no operator but among equal strips.
          let picture =
            (page & segment(6, 2, data & layout.encodeText(word, placed), @[1])).decode
          picture.checkText(
            layout.paint(word, placed, 60, 40), layout, word, placed, $layout
          )

proc combining() =
  ## Each operator of symbols with each of regions, on a white and on a black page.
  let two = [(4, 3, 4), (5, 10, 1), (5, 20, 9)]
  for color in 0 .. 1:
    for operator in 0 .. 4:
      for own in 0 .. 3:
        for isBlack in [false, true]:
          let layout = Layout(corner: 1, operator: own, isBlack: isBlack)
          var shown = blank(60, 40, color)
          let below = letters(4, [(60, 40)])[0].pixels
          shown.put(below, 0, 0, 4)
          shown.put(layout.paint(word, two, 40, 30), 7, 5, operator)
          let data = text(two, layout, 40, 30, 7, 5, operator)
          (
            info(60, 40, color shl 2) &
            segment(38, 2, below.region(usual(0), operator = 4)) &
            segment(6, 3, data, @[1])
          ).decode.check(
            shown,
            padding = (if color == 1: '\0' else: '\xff'),
            what = $(color, operator, own, isBlack),
          )

proc outside() =
  ## Symbols over each edge of the region and beyond it, near and as far as the numbers go.
  for (x, y) in [
    (-4, 3), (57, 3), (3, -5), (3, 38), (-5, 3), (60, 3), (3, -7), (3, 40), (-900, -900)
  ]:
    let placed = [(0, x, y), (1, 20, 20)]
    for corner in 0 .. 3:
      let layout = Layout(corner: corner)
      (page & segment(6, 2, text(placed, layout), @[1])).decode.check(
        layout.paint(word, placed, 60, 40), what = $(x, y, corner)
      )
  const far = int(int32.high)
  for corner in 0 .. 3:
    for isTransposed in [false, true]:
      for (along, across) in [(far, 0), (-far, 0), (0, far), (0, -far), (far, far)]:
        # Two that are too far, each by as much as a number can tell, and the way back.
        var s = start(word.len)
        s.e.encodeInteger(s.strips, 0)
        for (sign, last) in [(1, false), (1, false), (-1, false), (-1, true)]:
          s.e.encodeInteger(s.strips, sign * across)
          s.e.encodeInteger(s.starts, sign * along)
          s.e.encodeInteger(s.offsets, 0)
          s.e.encodeSymbolNumber(s.numbers, s.codeLength, 0)
          s.e.encodeInteger(s.steps, sign * far)
          s.e.encodeInteger(s.offsets, if last: 7 else: far)
          s.e.encodeSymbolNumber(s.numbers, s.codeLength, 0)
          s.e.encodeOutOfBand(s.steps)
        let layout = Layout(corner: corner, isTransposed: isTransposed, logRows: 3)
        let data = layout.textHeader(60, 40, 8) & s.finish()
        let picture = (page & segment(6, 2, data, @[1])).decode
        doAssert picture.faults == {} and picture.image.status == dsWhole
  # The region itself beside the page.
  for (x, y) in [
    (-30, 0),
    (30, 0),
    (0, -20),
    (0, 20),
    (-60, 0),
    (60, 0),
    (0, -40),
    (0, 40),
    (far, far),
    (-far - 1, -far - 1),
  ]:
    var shown = blank(60, 40, 0)
    shown.put(lined(), x, y, 0)
    (page & segment(6, 2, text(line, x = x, y = y), @[1])).decode.check(
      shown, what = $(x, y)
    )

proc smallDictionaries() =
  ## Of one symbol, whose number takes no bits; of none; and symbols without pixels.
  for count in [1, 2, 3, 4, 5]:
    let some = word[0 ..< count]
    let placed = [(0, 2, 2), (count - 1, 12, 2), (0, 2, 20)]
    let data = Upright.textHeader(60, 40, 3) & Upright.encodeText(some, placed)
    let picture =
      (page & segment(6, 2, data, @[1])).decode(globals = dictionary(1, some))
    picture.checkText(
      Upright.paint(some, placed, 60, 40), Upright, some, placed, $count & " symbols"
    )
  let odd = letters(5, [(0, 0), (4, 0), (0, 6), (5, 6)])
  let placed = [(0, 1, 1), (3, 1, 1), (1, 9, 1), (2, 13, 1), (3, 20, 1), (0, 5, 9)]
  for corner in 0 .. 3:
    for isTransposed in [false, true]:
      let layout = Layout(corner: corner, isTransposed: isTransposed)
      let data = layout.textHeader(60, 40, 6) & layout.encodeText(odd, placed)
      let picture =
        (page & segment(6, 2, data, @[1])).decode(globals = dictionary(1, odd))
      picture.checkText(layout.paint(odd, placed, 60, 40), layout, odd, placed, $layout)
  # Without instances the data says nothing, and need not be there.
  for isBlack in [false, true]:
    let empty = Layout(corner: 1, isBlack: isBlack)
    for coded in ["", "\0", empty.encodeText([], []), text(line)]:
      let data = empty.textHeader(60, 40, 0) & coded
      (page & segment(6, 2, data, @[1])).decode(globals = dictionary(1, [])).check(
        blank(60, 40, ord(isBlack))
      )
  # Of none, but named.
  let data = Upright.textHeader(60, 40, 1) & Upright.encodeText([], [(0, 1, 1)])
  let named = [(0, 1, 1)]
  (page & segment(6, 2, data, @[1])).decode(globals = dictionary(1, [])).checkText(
    blank(60, 40, 0),
    Upright,
    [],
    named,
    faults = {jfInstanceLeftOut},
    status = dsDamaged,
    certain = 0,
  )

proc pastTheDictionary() =
  ## Six symbols have numbers of 3 bits, so 6 and 7 are free.
  for number in [6, 7]:
    for layout in [Upright, Layout(corner: 2, isTransposed: true, logRows: 2)]:
      let placed = [(0, 2, 12), (number, 9, 14), (1, 20, 13), (2, 3, 30)]
      var shown = blank(60, 60, 0)
      shown.put(layout.paint(word, placed, 60, 40), 0, 10, 0)
      let data = info(60, 60) & segment(6, 2, text(placed, layout, y = 10), @[1])
      data.decode.checkText(
        shown,
        layout,
        word,
        placed,
        faults = {jfInstanceLeftOut},
        status = dsDamaged,
        decoded = 50,
        certain = 10,
      )

proc missingDictionaries() =
  let whole = segment(6, 9, text(line, y = 10), @[1])
  let left = {jfSegmentMissing, jfRegionLeftOut}
  let tall = info(60, 60)
  let cut = segment(0, 1, header(usual(0), 6, 6) & word.encode([0, 6])[0 ..< ^2])
  template check(data: string, others: set[Jbig2Fault] = {}, shared = "") =
    let picture = data.decode(globals = shared)
    picture.check(blank(60, 60, 0), left + others, dsDamaged, decoded = 0, certain = 0)

  check(tall & whole)
  check(tall & segment(6, 9, text(line, y = 10)), shared = globals)
  check(tall & whole & globals)
  check(tall & segment(62, 1, "a") & whole)
  check(tall & segment(38, 1, "", @[]) & whole)
  check(tall & cut & whole, {jfDictionaryLeftOut})
  check(tall & whole, {jfDictionaryLeftOut}, cut)
  # One that is cut does not leave its number to that of the globals.
  check(tall & cut & whole, {jfDictionaryLeftOut}, globals)
  # One of two is there.
  check(tall & segment(6, 9, text(line, y = 10), @[1, 5]), shared = globals)
  check(tall & segment(6, 9, text(line, y = 10), @[9]), shared = globals)
  # The rows above are certain, and what else is on the page is drawn.
  let mark = letters(6, [(60, 60)])[0].pixels
  (tall & segment(38, 3, mark.region(usual(0))) & whole).decode(globals = "").check(
    mark, left, dsDamaged, certain = 10
  )

proc instancesClaimed() =
  ## More than the data has, and fewer.
  let four = line[0 .. 3]
  for claimed in [5'i64, 6, 100, 100_000, 4_000_000_000, Unknown]:
    let picture = (page & segment(6, 2, text(four, claimed = claimed), @[1])).decode
    picture.check(
      lined(4), {jfRegionCut}, dsCut, decoded = 14, certain = 0, what = $claimed
    )
  for claimed in 1 .. 5:
    let picture = (page & segment(6, 2, text(line, claimed = claimed), @[1])).decode
    picture.check(lined(claimed), {jfRegionCut}, dsCut, certain = 0, what = $claimed)

proc cutPicture(data, what: string): Jbig2Picture =
  ## Of a page whose only region is not whole. The last number read can be one of no symbol.
  result = data.decode
  doAssert result.faults - {jfInstanceLeftOut} == {jfRegionCut},
    what & ": " & $result.faults
  let status = if jfInstanceLeftOut in result.faults: dsDamaged else: dsCut
  doAssert result.image.status == status, what & ": " & $result.image.status
  doAssert result.certainRows == 0, what & ": certainRows " & $result.certainRows

proc rightLetters(picture: Jbig2Picture, placed: openArray[Placed]): int =
  ## Letters from the first on that are as they should be, and nothing around them.
  func isBlack(x, y: int): bool =
    (ord(picture.image.samples[y * 8 + x div 8]) shr (7 - x mod 8) and 1) == 0

  result = 0
  for (number, left, top) in placed:
    for y in 0 ..< word[number].height:
      for x in 0 ..< word[number].width:
        if isBlack(left + x, top + y) != (word[number].pixels[y][x] == 1):
          return
    inc result

proc cutData() =
  ## At every byte, also in the middle of an instance: the length of the segment agrees, the
  ## input ends there, or zeros stand in place of the rest.
  let whole = text(line)
  let headerSize = Upright.textHeader(60, 40, 6).len
  doAssert whole.endsWith("\xff\xac")
  var letters = 0
  for stop in headerSize + 1 ..< whole.len:
    let what = "cut at " & $stop
    let picture = cutPicture(page & segment(6, 2, whole[0 ..< stop], @[1]), what)
    let right = picture.rightLetters(line)
    doAssert right >= letters, what & ": " & $right & " letters are right"
    letters = right
    let ends = segment(6, 2, whole, @[1])[0 ..< ^(whole.len - stop)]
    doAssert cutPicture(page & ends, what) == picture, what
    let endless = segment(6, 2, whole[0 ..< stop], @[1], len = Unknown)
    doAssert cutPicture(page & endless, what) == picture, what
    let zeros = whole[0 ..< stop] & repeat('\0', whole.len - stop)
    discard cutPicture(page & segment(6, 2, zeros, @[1]), what & ", zeros")
  # Without the marker alone nothing is lost, though nobody can tell.
  for missing in 1 .. 2:
    (page & segment(6, 2, whole[0 ..< ^missing], @[1])).decode.check(
      lined(), {jfRegionCut}, dsCut, certain = 0
    )
  # The number of this one's last letter needs 3 bytes that are not there.
  let placed = [(0, 3, 18), (0, 12, 18), (0, 25, 12), (3, 29, 3)]
  (page & segment(6, 2, text(placed)[0 ..< ^2], @[1])).decode.check(
    Upright.paint(word, placed, 60, 40), {jfRegionCut}, dsCut, certain = 0
  )
  # What follows the marker is nobody's.
  (page & segment(6, 2, whole & "\0\0", @[1])).decode.check(lined())
  # Below the lowest letter read the page shows, not the region.
  let black = Layout(corner: 1, isBlack: true, operator: 2)
  let coded = text(line, black)
  let picture = cutPicture(page & segment(6, 2, coded[0 ..< ^7], @[1]), "black")
  let rows = picture.image.decodedRows
  doAssert rows in 14 .. 39
  doAssert picture.image.samples[0 .. 7] == repeat('\0', 7) & "\x0f"
  doAssert picture.image.samples[rows * 8 .. ^1] == repeat('\xff', (40 - rows) * 8)

proc endsOfData() =
  ## Small regions of one to four lines: whole, without the marker, and with claims that are
  ## wrong. The rule: of all claims for the same data at most one is whole, and never one
  ## beyond the letters that the data has, so no invented letter passes as the region's own.
  ## What it cannot see: where the decoder has the marker before the last line, the data is
  ## that of a region without the line as well. With the line it is told as perhaps cut, every
  ## letter drawn, and a claim that leaves the line out is whole.
  var rng = initRand(8)
  var unvouched, tooLow, lines, lost = 0
  const rounds = 400
  for round in 1 .. rounds:
    let layout = Layout(corner: rng.rand(3), logRows: rng.rand(3))
    var placed: seq[Placed] = @[]
    var ends = @[0] # The letters down to the end of each line.
    for y in 0 .. rng.rand(3):
      for x in 0 .. rng.rand(5):
        placed.add (rng.rand(2), 9 * x + rng.rand(2), 9 * y + 1)
      ends.add placed.len
    let data = text(placed, layout)
    let shown = layout.paint(word, placed, 60, 40)
    let what = "round " & $round
    let sound = (page & segment(6, 2, data, @[1])).decode
    let isVouched = jfRegionCut notin sound.faults
    if isVouched:
      sound.check(shown, what = what)
    else:
      sound.check(shown, {jfRegionCut}, dsCut, certain = 0, what = what & ", last line")
      inc unvouched
    var wholeClaims = 0
    for claimed in 1 .. placed.len + 3:
      let claim = text(placed, layout, claimed = claimed)
      if (page & segment(6, 2, claim, @[1])).decode.image.status == dsWhole:
        doAssert claimed <= placed.len, what & ": whole with a claim of " & $claimed
        inc wholeClaims
        if claimed < placed.len:
          doAssert not isVouched and claimed == ends[^2],
            what & ": whole with " & $claimed
          inc tooLow
    doAssert wholeClaims <= 1, what & ": " & $wholeClaims & " claims are whole"
    (page & segment(6, 2, data[0 ..< ^2], @[1])).decode.check(
      shown, {jfRegionCut}, dsCut, certain = 0, what = what & " without the marker"
    )
    let claim = text(placed, layout, claimed = 4_000_000_000)
    let picture = cutPicture(page & segment(6, 2, claim, @[1]), what)
    var found = -1
    for i, count in ends:
      let part = page & segment(6, 2, text(placed[0 ..< count], layout), @[1])
      if part.decode.image.samples == picture.image.samples:
        found = i
    doAssert found >= 0, what & ": the letters are not those of its first lines"
    lines += ends.high
    lost += ends.high - found
  doAssert unvouched <= rounds div 16, $unvouched & " sound regions are not vouched for"
  doAssert tooLow in 1 .. unvouched, $tooLow & " claims without the last line are whole"
  doAssert lost <= lines div 10, $lost & " of " & $lines & " lines are lost"

proc wrongNumbers() =
  ## Out of band where only a distance may be, or too large. What stands before it is kept.
  type Field = enum
    strips
    starts
    offsets
    steps

  let layout = Layout(corner: 1, logRows: 1)
  for field in Field:
    for isLarge in [false, true]:
      var s = start(word.len)
      s.e.encodeInteger(s.strips, 0)
      for i in 0 .. 1:
        template put(contexts: untyped, own: Field, value: int) =
          if i == 0 or field != own:
            s.e.encodeInteger(contexts, value)
          elif isLarge:
            s.e.encodeInteger(contexts, 4_000_000_000)
          else:
            s.e.encodeOutOfBand(contexts)

        put(s.strips, strips, i)
        put(s.starts, starts, 5)
        put(s.offsets, offsets, 0)
        s.e.encodeSymbolNumber(s.numbers, s.codeLength, 0)
        if field == steps and i == 1 and isLarge:
          s.e.encodeInteger(s.steps, 4_000_000_000)
        s.e.encodeOutOfBand(s.steps)
      let data = layout.textHeader(60, 40, 9) & s.finish()
      let picture =
        cutPicture(page & segment(6, 2, data, @[1]), $field & " " & $isLarge)
      doAssert picture.rightLetters([(0, 5, 0)]) == 1, $field
  # Where the strips begin.
  var s = start(word.len)
  s.e.encodeOutOfBand(s.strips)
  let data = Upright.textHeader(60, 40, 1) & s.finish()
  (page & segment(6, 2, data, @[1])).decode.check(
    blank(60, 40, 0), {jfRegionCut}, dsCut, 0
  )

proc regionsLeftOut() =
  let white = blank(60, 40, 0)
  let head = Upright.textHeader(60, 40, 6, y = 10)
  for stop in 0 .. head.len:
    let picture = (page & segment(6, 2, head[0 ..< stop], @[1])).decode
    # Where a region is whose header is cut nobody knows.
    let certain = if stop < head.len: 0 else: 10
    let drawn = segment(38, 3, white.region(usual(0)))
    picture.check(white, {jfRegionLeftOut}, dsCut, 0, what = $stop & " bytes")
    (page & drawn & segment(6, 2, head[0 ..< stop], @[1])).decode.check(
      white, {jfRegionLeftOut}, dsCut, certain = certain, what = $stop & " bytes"
    )
  for operator in 5 .. 7:
    let data = text(line, operator = operator)
    (page & segment(6, 2, data, @[1])).decode.check(
      white, {jfRegionLeftOut}, dsDamaged, 0, what = $operator
    )

proc refusedByName() =
  for kind in [4, 6, 7]:
    for (flag, what) in {
      1: "text region in Huffman coding",
      2: "text region with refinement",
      3: "text region in Huffman coding",
    }:
      let data = Upright.textHeader(60, 40, 6, flags = flag) & "data"
      lacks(what, (page & segment(kind, 2, data, @[1])).decode)
      lacks(what, (page & segment(kind, 2, data, @[1])[0 ..< ^2]).decode)
    # In globals it is passed over, whatever it is.
    let data = Upright.textHeader(60, 40, 6, flags = 1)
    page.decode(globals = segment(kind, 2, data)).check(
      blank(60, 40, 0), {jfSegmentSkipped}
    )

proc onThePage() =
  let region = segment(6, 2, text(line), @[1])
  let white = blank(60, 40, 0)
  # An intermediate region is for other segments.
  (page & segment(4, 2, text(line), @[1])).decode.check(white)
  for data in [region & page, segment(6, 2, text(line), @[1], len = Unknown)]:
    let error = errorOf(data.decode)
    doAssert "text region stands before the page" in error.msg, error.msg
  # The page is as high as the text, or ends with its stripe.
  let tall = info(60, Unknown)
  (tall & region).decode.check(lined(), {jfHeightFromRegions})
  (tall & region & stripeEnd(29)).decode.check(lined()[0 .. 29])
  # Of a page that had ended before.
  let second = info(60, 40).replace("\x30\0\1", "\x30\0\2")
  let other = region.replace("\x20\1\1", "\x20\1\2")
  (page & second & other).decode.check(white, {jfPageRepeated, jfSegmentSkipped})
  (page & other).decode.check(lined())

proc limits() =
  let block10 = letters(7, [(10, 10)])
  let layout = Layout(corner: 1, operator: 2)
  proc placedOf(places: openArray[(int, int)]): seq[Placed] =
    result = @[]
    for (x, y) in places:
      result.add (0, x, y)

  proc read(places: openArray[(int, int)], room = 100): Jbig2Picture =
    let placed = placedOf(places)
    let data =
      layout.textHeader(10, 10, placed.len) & layout.encodeText(block10, placed)
    (info(10, 10) & segment(6, 2, data, @[1])).decode(room, dictionary(1, block10))

  # 8 times the pixels of the page. One that is only partly on the region counts whole, and
  # one beside it does not count. A last strip on the marker is told cut, letters unchanged.
  proc checkRead(places: openArray[(int, int)]) =
    read(places).checkText(blank(10, 10, 0), layout, block10, placedOf(places))

  checkRead(newSeq[(int, int)](8))
  passesLimit read(newSeq[(int, int)](9))
  passesLimit read(newSeq[(int, int)](8) & (9, 9))
  checkRead(newSeq[(int, int)](8) & @[(10, 0), (-10, 0), (0, 10), (0, -10)])
  let alone = [(0, 0)]
  let faults =
    if layout.lastStripBeginsOnMark(block10, placedOf(alone)):
      {jfRegionCut}
    else:
      {}
  doAssert read(alone, high(int)).faults == faults
  # The regions of a page count together, each with its own pixels.
  let one = segment(6, 2, text(line), @[1])
  (page & one & one).decode(2400).check(lined())
  passesLimit (page & one & one & one).decode(2400)
  for (width, height) in [
    (60'i64, 81'i64), (100_000'i64, 100_000'i64), (0xFFFF_FFFF'i64, 0xFFFF_FFFF'i64)
  ]:
    let data = Upright.textHeader(width, height, 6) & Upright.encodeText(word, line)
    passesLimit (page & segment(6, 2, data, @[1])).decode(2400)
  let low = segment(6, 2, text(line, y = 0x7FFF_FFFF), @[1])
  passesLimit (info(60, Unknown) & low).decode

proc manyFromFew() =
  ## Little data that puts down very many symbols.
  func many(count: int, claimed: int64): string =
    let placed = newSeq[Placed](count)
    Upright.textHeader(1000, 1000, claimed) & Upright.encodeText([Letter()], placed)

  # Without pixels they still take memory. The dictionary's one symbol counts too.
  let small = info(1000, 1000) & segment(6, 2, many(90_000, 90_000), @[1])
  doAssert small.len < 300
  let nothing = dictionary(1, [Letter()])
  small.decode(1_000_000, nothing).check(blank(1000, 1000, 0))
  let more = info(1000, 1000) & segment(6, 2, many(100_000, 100_000), @[1])
  passesLimit more.decode(1_000_000, nothing)
  # The same large symbol again and again.
  let large = Letter(width: 1000, height: 1000, pixels: blank(1000, 1000, 1))
  let shared = dictionary(1, [large])
  let coded = Upright.encodeText([large], newSeq[Placed](100_000))
  let data = Upright.textHeader(1000, 1000, 100_000) & coded
  doAssert data.len < 1000
  let read = readGlobals(shared.toOpenArrayByte(0, shared.high), NoLimit)
  let whole = info(1000, 1000) & segment(6, 2, data, @[1])
  var started = cpuTime()
  passesLimit jbig2Decode(whole.toOpenArrayByte(0, whole.high), 2_000_000, read)
  var seconds = cpuTime() - started
  doAssert seconds < 5, "100,000 large symbols took " & $seconds & " s"
  # Four billion claimed: the time is that of the data.
  started = cpuTime()
  for _ in 1 .. 100:
    discard (page & segment(6, 2, text(line, claimed = 4_000_000_000), @[1])).decode
  seconds = cpuTime() - started
  doAssert seconds < 5, "100 false claims took " & $seconds & " s"

when isMainModule:
  scannedBook()
  everyLayout()
  combining()
  outside()
  smallDictionaries()
  pastTheDictionary()
  missingDictionaries()
  instancesClaimed()
  cutData()
  endsOfData()
  wrongNumbers()
  regionsLeftOut()
  refusedByName()
  onThePage()
  limits()
  manyFromFew()
