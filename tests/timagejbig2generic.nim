## Without the module this file does not compile. Each check in it was also taken out alone and
## a proc here failed: the limits, for one region, for all together, for a product too large
## to count and for a height that a region tells; an operator or a movable pixel that the
## standard does not have; a region without data; the refusals by name; the region that is
## for other segments; the length FFFFFFFF with its marker and its number of rows; the page
## number after the end of the page and after a second page; each edge of the page and the
## masks of the bytes there; the sign of a place; a page that grows; the 2 bytes that the
## decoder may miss, in both directions; the rows that miss none; the height, the rows and the
## stripes that are told; and each edge of a region that a context reaches over. A region of
## 0 by 4,294,967,295 pixels hung.
##
## The generic regions of JBIG2 (`nimPDFio/images/jbig2generic`) and how
## `nimPDFio/images/jbig2` puts them on the page. The encoder here gathers each context
## anew from a list of places. Other tests import it; the checks run only when this file is
## the program.

import std/[assertions, random, strutils]
import nimPDFio/[limits, objects]
import nimPDFio/images/[jbig2, raw]
import ./timagejbig2arith

type
  Pixels* = seq[seq[int]] ## The rows of a picture. 1 is black, as JBIG2 has it.

  Place* = tuple[x, y: int]
    ## Where a pixel of a context stands, seen from the pixel coded.

  Coding* = object ## How a generic region is coded.
    kind*: range[0 .. 3]
    isPredicted*: bool
    movable*: seq[Place]

const
  NoLimit = 1 shl 24
  Unknown = 0xFFFF_FFFF'i64
  # From bit 0 of the context up. (0, 0) stands for the next movable pixel.
  Contexts: array[4, seq[Place]] = [
    @[
      (-1, 0),
      (-2, 0),
      (-3, 0),
      (-4, 0),
      (0, 0),
      (2, -1),
      (1, -1),
      (0, -1),
      (-1, -1),
      (-2, -1),
      (0, 0),
      (0, 0),
      (1, -2),
      (0, -2),
      (-1, -2),
      (0, 0),
    ],
    @[
      (-1, 0),
      (-2, 0),
      (-3, 0),
      (0, 0),
      (2, -1),
      (1, -1),
      (0, -1),
      (-1, -1),
      (-2, -1),
      (2, -2),
      (1, -2),
      (0, -2),
      (-1, -2),
    ],
    @[
      (-1, 0),
      (-2, 0),
      (0, 0),
      (1, -1),
      (0, -1),
      (-1, -1),
      (-2, -1),
      (1, -2),
      (0, -2),
      (-1, -2),
    ],
    @[
      (-1, 0),
      (-2, 0),
      (-3, 0),
      (-4, 0),
      (0, 0),
      (1, -1),
      (0, -1),
      (-1, -1),
      (-2, -1),
      (-3, -1),
    ],
  ]
  UsualPlaces*: array[4, seq[Place]] =
    [@[(3, -1), (-3, -1), (2, -2), (-2, -2)], @[(3, -1)], @[(2, -1)], @[(2, -1)]]
  PredictionContexts = [0x9B25, 0x0795, 0x00E5, 0x0195]

func at(pixels: Pixels, x, y: int): int =
  ## 0 outside the picture.
  result = 0
  if y in 0 .. pixels.high and x in 0 .. pixels[y].high:
    result = pixels[y][x]

func contextOf(pixels: Pixels, x, y: int, coding: Coding): int =
  result = 0
  var moved = 0
  for i, place in Contexts[coding.kind]:
    var (dx, dy) = place
    if place == (0, 0):
      (dx, dy) = coding.movable[moved]
      inc moved
    result = result or pixels.at(x + dx, y + dy) shl i

proc encode*(pixels: Pixels, coding: Coding): string =
  ## The coded pixels with the marker at their end.
  var e = initArithEncoder()
  var contexts = newSeq[EncoderContext](1 shl 16)
  var wasTypical = false
  for y, row in pixels:
    var isTypical = false
    if coding.isPredicted:
      # A row is typical when it is the one above again.
      isTypical = true
      for x, pixel in row:
        if pixel != pixels.at(x, y - 1):
          isTypical = false
      e.encodeBit(
        contexts, PredictionContexts[coding.kind], ord(isTypical != wasTypical)
      )
      wasTypical = isTypical
    if not isTypical:
      for x, pixel in row:
        e.encodeBit(contexts, pixels.contextOf(x, y, coding), pixel)
  result = ""
  for value in e.finish():
    result.add char(value)

func bytes*(value: int64, count: int): string =
  ## The highest first. A negative number is written as its complement.
  result = ""
  for i in countdown(count - 1, 0):
    result.add char((value shr (8 * i)) and 0xFF)

func segment*(kind: int, data = "", page = 1, len = -1'i64): string =
  ## One without a number that matters and without references.
  bytes(0, 4) & char(kind) & "\0" & char(page) &
    bytes(if len < 0: data.len.int64 else: len, 4) & data

func info*(width, height: int64, flags = 0): string =
  ## The page information.
  segment(48, bytes(width, 4) & bytes(height, 4) & bytes(0, 8) & char(flags) & "\0\0")

func regionHeader*(
    width, height: int64, coding: Coding, x = 0'i64, y = 0'i64, operator = 0
): string =
  ## What stands before the coded pixels.
  result =
    bytes(width, 4) & bytes(height, 4) & bytes(x, 4) & bytes(y, 4) & char(operator) &
    char(coding.kind shl 1 or ord(coding.isPredicted) shl 3)
  for (dx, dy) in coding.movable:
    result.add bytes(dx, 1) & bytes(dy, 1)

func region*(
    pixels: Pixels, coding: Coding, x = 0'i64, y = 0'i64, operator = 0
): string =
  ## The data of a region's segment.
  regionHeader(pixels[0].len, pixels.len, coding, x, y, operator) &
    encode(pixels, coding)

func random(rng: var Rand, width, height: int): Pixels =
  ## Noise and shapes, and rows that are the one above again.
  result = @[]
  for y in 0 ..< height:
    var row = newSeq[int](width)
    let way = rng.rand(3)
    for x in 0 ..< width:
      row[x] =
        case way
        of 0:
          rng.rand(1)
        of 1:
          ord((x div 5 + y div 3) mod 2 == 0)
        else:
          result.at(x, y - 1)
    result.add row

func allowed(rng: var Rand): Place =
  ## Anywhere a movable pixel can be.
  let y = -rng.rand(128)
  result = (rng.rand(-128 .. (if y == 0: -1 else: 127)), y)

func usual(kind: range[0 .. 3], isPredicted = false): Coding =
  Coding(kind: kind, isPredicted: isPredicted, movable: UsualPlaces[kind])

func blank(width, height, color: int): Pixels =
  result = newSeq[seq[int]](height)
  for row in result.mitems:
    for _ in 1 .. width:
      row.add color

func put(page: var Pixels, pixels: Pixels, left, top, operator: int) =
  ## Pixel by pixel, by the standard's table of operators.
  for y, row in page.mpairs:
    for x, below in row.mpairs:
      if y - top in 0 .. pixels.high and x - left in 0 .. pixels[0].high:
        let above = pixels[y - top][x - left]
        below =
          case operator
          of 0:
            max(below, above)
          of 1:
            below * above
          of 2:
            ord(below != above)
          of 3:
            ord(below == above)
          else:
            above

func samples(page: Pixels, padding = '\xff'): string =
  ## As a PDF has them: 0 is black. The page's colour fills the last byte of a row.
  result = ""
  for row in page:
    var bytes = repeat(padding, (row.len + 7) div 8)
    for x, pixel in row:
      let bit = 1 shl (7 - x mod 8)
      let others = ord(bytes[x div 8]) and not bit
      bytes[x div 8] = char(others or (1 - pixel) * bit)
    result.add bytes

proc decode(data: string, room = NoLimit): Jbig2Picture =
  jbig2Decode(data.toOpenArrayByte(0, data.high), room)

proc check(
    picture: Jbig2Picture,
    page: Pixels,
    faults: set[Jbig2Fault] = {},
    status = dsWhole,
    decoded = page.len,
    padding = '\xff',
    what = "",
) =
  let image = picture.image
  doAssert image.width == page[0].len and image.height == page.len,
    what & ": " & $image.width & " by " & $image.height
  doAssert image.samples == page.samples(padding), what & ": samples differ"
  doAssert image.status == status, what & ": " & $image.status
  doAssert image.decodedRows == decoded, what & ": decodedRows " & $image.decodedRows
  doAssert picture.faults == faults, what & ": " & $picture.faults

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

func stripeEnd(lastRow: int64): string =
  segment(50, bytes(lastRow, 4))

func cross(): Pixels =
  ## 16 by 8: two lines that would meet below, on a bar.
  result = blank(16, 8, 0)
  for x in 0 .. 15:
    result[7][x] = 1
  for y in 0 .. 6:
    result[y][y] = 1
    result[y][15 - y] = 1

func noise(seed, width, height: int): Pixels =
  var rng = initRand(seed)
  result = blank(width, height, 0)
  for row in result.mitems:
    for pixel in row.mitems:
      pixel = rng.rand(1)

func above(pixels: Pixels, rows: int, color = 0): Pixels =
  ## The first `rows` rows, and the page's colour below.
  result = pixels[0 ..< rows] & blank(pixels[0].len, pixels.len - rows, color)

const EndOfPage = segment(49)

proc jbig2Page*(): tuple[pixels: Pixels, data: string] =
  ## A page of two regions, one of them with prediction and moved pixels.
  result.pixels = noise(1, 61, 40)
  let upper = result.pixels[0 ..< 25]
  let lower = result.pixels[25 .. ^1]
  let moved =
    Coding(kind: 0, isPredicted: true, movable: @[(-9, 0), (5, -7), (2, -2), (-2, -2)])
  result.data =
    info(61, 40) & segment(38, upper.region(moved)) &
    segment(39, lower.region(usual(3), y = 25)) & EndOfPage

proc wholePage() =
  let data = parseHexStr(
    "000000003000010000001300000010000000080000000000000000000000000000" &
      "0126000100000027" & "0000001000000008000000000000000000" &
      "0003FFFDFF02FEFEFED249E75759F7C52DD8EC7FFFAC"
  )
  # What mutool and pdfimages show for it.
  data.decode.check(cross(), what = "a page of one region")

proc everyCoding() =
  var rng = initRand(10)
  for kind in 0 .. 3:
    for isPredicted in [false, true]:
      for round in 0 .. 40:
        var coding = usual(kind, isPredicted)
        if round mod 2 == 1:
          for place in coding.movable.mitems:
            # Some near, so that a row of the picture has them.
            place = rng.allowed
            if rng.rand(1) == 0:
              place = (place.x div 16, place.y div 16)
            if place.y == 0 and place.x >= 0:
              place.x = -1 - place.x
        let pixels =
          rng.random(1 + rng.rand(if round mod 4 < 2: 40 else: 300), 1 + rng.rand(30))
        let data =
          info(pixels[0].len, pixels.len) &
          segment(38 + round mod 2, pixels.region(coding))
        data.decode.check(pixels, what = $coding)

proc oneMovedPixel() =
  ## Each movable pixel alone at each end of its range, on a page wide enough to have it.
  let pixels = noise(2, 270, 140)
  for kind in 0 .. 3:
    for i in 0 .. UsualPlaces[kind].high:
      for place in [(-128, -128), (127, -128), (127, -1), (-128, 0), (-1, 0), (0, -1)]:
        var coding = usual(kind)
        coding.movable[i] = place
        let data = info(270, 140) & segment(38, pixels.region(coding))
        data.decode.check(pixels, what = $coding)

proc places() =
  ## One to three regions over each other, over each edge and off the page.
  var rng = initRand(11)
  for round in 1 .. 600:
    let color = rng.rand(1)
    var page = blank(1 + rng.rand(40), 1 + rng.rand(12), color)
    let (width, height) = (page[0].len, page.len)
    var data = info(width, height, color shl 2)
    for _ in 0 .. rng.rand(2):
      let pixels = rng.random(1 + rng.rand(40), 1 + rng.rand(12))
      let (x, y) = (rng.rand(-45 .. 45), rng.rand(-14 .. 14))
      let operator = rng.rand(4)
      page.put(pixels, x, y, operator)
      data.add segment(38, pixels.region(usual(2), x, y, operator))
    data.decode.check(
      page, padding = (if color == 1: '\0' else: '\xff'), what = "round " & $round
    )
  # As far away as the numbers go.
  for far in [int64(int32.low), int64(int32.high)]:
    for (x, y) in [(far, 0'i64), (0'i64, far), (far, far)]:
      let data = info(16, 8) & segment(38, cross().region(usual(0), x, y))
      data.decode.check(blank(16, 8, 0), what = $x & ", " & $y)

proc operators() =
  let lower = @[@[0, 0, 1, 1]]
  let upper = @[@[0, 1, 0, 1]]
  for color in 0 .. 1:
    for (operator, expected) in {
      0: @[0, 1, 1, 1],
      1: @[0, 0, 0, 1],
      2: @[0, 1, 1, 0],
      3: @[1, 0, 0, 1],
      4: upper[0],
    }:
      let data =
        info(4, 1, color shl 2) & segment(38, lower.region(usual(0), operator = 4)) &
        segment(38, upper.region(usual(0), operator = operator))
      data.decode.check(
        @[expected], padding = (if color == 1: '\0' else: '\xff'), what = $operator
      )

proc cutData() =
  ## The lengths of the segments agree with what is left.
  let pixels = noise(3, 50, 40)
  for (kind, isPredicted) in [(0, false), (1, true), (2, false), (3, true)]:
    let coding = usual(kind, isPredicted)
    let header = regionHeader(50, 40, coding)
    let coded = pixels.encode(coding)
    var rows = 0
    for stop in 1 .. coded.len:
      let data = info(50, 40) & segment(38, header & coded[0 ..< stop]) & EndOfPage
      let picture = data.decode
      let what = "template " & $kind & ", " & $stop & " of " & $coded.len
      if stop >= coded.len - 1: # The FF of the marker is there.
        picture.check(pixels, what = what)
      elif stop < coded.len - 5: # Between them a cut can pass as whole.
        doAssert picture.image.decodedRows in rows .. 39, what
        rows = picture.image.decodedRows
        picture.check(pixels.above(rows), {jfRegionCut}, dsCut, rows, what = what)
    # Hardly a row is lost: one has about 6 bytes.
    doAssert rows >= 36, "template " & $kind & " has only " & $rows & " rows"

proc cutSegment() =
  ## The input ends before the length of the segment.
  let pixels = noise(4, 50, 40)
  let data = info(50, 40, 4) & segment(38, pixels.region(usual(0), operator = 4))
  let picture = data[0 ..< ^130].decode
  let rows = picture.image.decodedRows
  doAssert rows in 10 .. 30, $rows
  picture.check(pixels.above(rows, 1), {jfRegionCut}, dsCut, rows, padding = '\0')
  # The region is whole, but something may have followed.
  data[0 ..< ^1].decode.check(pixels, status = dsCut, padding = '\0')
  (info(50, 40) & segment(38, pixels.region(usual(0)))[0 ..< 20]).decode.check(
    blank(50, 40, 0), {jfRegionLeftOut}, dsCut, 0
  )

proc regionsLeftOut() =
  let white = blank(16, 8, 0)
  let header = regionHeader(16, 8, usual(0))
  for stop in 0 .. header.len:
    let data = info(16, 8) & segment(38, header[0 ..< stop])
    data.decode.check(white, {jfRegionLeftOut}, dsCut, 0, what = $stop & " bytes")
  # The rest is drawn.
  let whole = segment(38, cross().region(usual(1)))
  (info(16, 8) & segment(38, header) & whole & EndOfPage).decode.check(
    cross(), {jfRegionLeftOut}, dsCut
  )
  for operator in 5 .. 7:
    let data = info(16, 8) & segment(38, cross().region(usual(0), operator = operator))
    data.decode.check(white, {jfRegionLeftOut}, dsDamaged, 0, what = $operator)
  # Only three bits are the operator.
  (info(16, 8) & segment(38, cross().region(usual(0), operator = 0b1111_1000))).decode.check(
    cross()
  )
  for kind in 0 .. 3:
    for i in 0 .. UsualPlaces[kind].high:
      for place in [(0, 0), (1, 0), (127, 0), (0, 1), (-5, 1), (-1, 127)]:
        var coding = usual(kind)
        coding.movable[i] = place
        let data = info(16, 8) & segment(38, regionHeader(16, 8, coding) & "data")
        data.decode.check(white, {jfRegionLeftOut}, dsDamaged, 0, what = $coding)

proc regionsWithoutPixels() =
  for (width, height) in [
    (0'i64, 0'i64), (0'i64, 0xFFFF_FFFF'i64), (0xFFFF_FFFF'i64, 0'i64)
  ]:
    let data = info(16, 8) & segment(38, regionHeader(width, height, usual(0)) & "data")
    data.decode.check(blank(16, 8, 0), what = $width & " by " & $height)

proc unknownLengths() =
  let next = segment(38, cross().region(usual(0), x = 16))
  var both = blank(32, 8, 0)
  both.put(cross(), 16, 0, 0)
  for kind in 0 .. 3:
    # A moved pixel that looks like the marker at the end.
    for x in [2, -1]:
      let coding = Coding(kind: kind, movable: UsualPlaces[kind])
      var marked = coding
      if x == -1:
        marked.movable[0] = (-1, -84)
      doAssert x == 2 or "\xFF\xAC" in regionHeader(16, 8, marked)
      for (told, rows) in {8: 8, 5: 5, 0: 0, 9: 8, -1: 8}:
        let data = cross().region(marked) & bytes(told, 4)
        var page = both
        page.put(cross()[0 ..< rows], 0, 0, 0)
        (info(32, 8) & segment(38, data, len = Unknown) & next & EndOfPage).decode.check(
          page, what = $marked & ", rows " & $told
        )
  # The number of rows, or the marker before it, is not there.
  let endless = segment(38, cross().region(usual(0)), len = Unknown)
  for stop in [endless.len, endless.len - 1, endless.len - 2]:
    (info(16, 8) & endless[0 ..< stop]).decode.check(cross(), status = dsCut)
  (info(16, 8) & endless & "\0\0\0").decode.check(cross(), status = dsCut)
  let empty = segment(38, regionHeader(16, 8, usual(0)), len = Unknown)
  (info(16, 8) & empty).decode.check(blank(16, 8, 0), {jfRegionLeftOut}, dsCut, 0)

proc unknownHeights() =
  let pixels = noise(5, 20, 30)
  let upper = segment(38, pixels[0 ..< 12].region(usual(0)))
  let lower = segment(38, pixels[12 .. ^1].region(usual(3), y = 12))
  for color in 0 .. 1:
    let page = info(20, Unknown, color shl 2)
    let padding = if color == 1: '\0' else: '\xff'
    # Black pixels only add to black ones.
    let shown =
      if color == 1:
        blank(20, 30, 1)
      else:
        pixels
    (page & upper & stripeEnd(11) & lower & stripeEnd(29)).decode.check(
      shown, padding = padding
    )
    # A stripe reaches further down than what is drawn on it.
    var longer = shown & blank(20, 4, color)
    (page & upper & stripeEnd(11) & lower & stripeEnd(33)).decode.check(
      longer, padding = padding
    )
    # The stripes cut what goes below them.
    (page & upper & lower & stripeEnd(24)).decode.check(
      shown[0 .. 24], padding = padding
    )
    # Nothing but the regions tells it.
    (page & upper & lower & EndOfPage).decode.check(
      shown, {jfHeightFromRegions}, padding = padding
    )
    (page & lower & upper).decode.check(
      (if color == 1: shown else: pixels), {jfHeightFromRegions}, padding = padding
    )
    # The last stripe has no end.
    (page & upper & stripeEnd(11) & lower).decode.check(
      shown, {jfHeightFromRegions}, padding = padding
    )
  # Told by the header of a region that is cut, but not by one that is left out.
  let coded = pixels.region(usual(0))
  let picture = (info(20, Unknown) & segment(38, coded[0 ..< 60])).decode
  let rows = picture.image.decodedRows
  doAssert rows in 5 .. 20, $rows
  picture.check(pixels.above(rows), {jfRegionCut, jfHeightFromRegions}, dsCut, rows)
  let left = segment(38, regionHeader(20, 30, usual(0)))
  lacks("page of unknown height", (info(20, Unknown) & left).decode)
  let over = segment(38, pixels.region(usual(0), y = -30))
  lacks("page of unknown height", (info(20, Unknown) & over).decode)

proc soundRows() =
  ## `decodedRows` of a page of stripes, of which one is cut.
  let pixels = noise(6, 50, 20)
  let cut = pixels.region(usual(0))[0 ..< 60]
  let page = info(50, 60)
  let alone = (page & segment(38, cut)).decode.image.decodedRows
  doAssert alone in 1 .. 19
  let first = page & segment(38, cut) & stripeEnd(19)
  let second = segment(38, pixels.region(usual(0), y = 20))
  doAssert first.decode.image.decodedRows == alone
  # The next stripe is sound, also when nothing is drawn on it.
  doAssert (first & stripeEnd(39)).decode.image.decodedRows == 40
  doAssert (first & second).decode.image.decodedRows == 40
  doAssert (first & second & EndOfPage).decode.image.status == dsCut
  # Nothing that stands higher up takes rows back. The last segment has no end.
  let third = segment(38, pixels.region(usual(0)))
  doAssert (page & second & third & "noise").decode.image.decodedRows == 40
  doAssert (page & third & stripeEnd(9) & "noise").decode.image.decodedRows == 20
  let left = segment(38, regionHeader(50, 20, usual(0)))
  doAssert (page & left & stripeEnd(19)).decode.image.decodedRows == 0

proc limits() =
  let area = 16 * 8
  let one = segment(38, cross().region(usual(0)))
  (info(16, 8) & one & one).decode(room = area).check(cross())
  passesLimit (info(16, 8) & one & one & one).decode(room = area)
  # One row more than twice the room, and sizes whose product is too large to count.
  for (width, height) in [
    (16'i64, 17'i64), (100_000'i64, 100_000'i64), (0xFFFF_FFFF'i64, 0xFFFF_FFFF'i64)
  ]:
    let data = info(16, 8) & segment(38, regionHeader(width, height, usual(0)) & "data")
    passesLimit data.decode(room = area)
  let data =
    info(16, 8) & segment(38, regionHeader(0xFFFF_FFFF, 0xFFFF_FFFF, usual(0)) & "a")
  passesLimit data.decode(room = high(int))
  # A region far down on a page whose height is not known.
  let far = segment(38, cross().region(usual(0), y = 0x7FFF_FFFF))
  passesLimit (info(16, Unknown) & far).decode
  # Also when a stripe ends above it: the rows would have been made by then.
  let low = segment(38, cross().region(usual(0), y = 1000))
  passesLimit (info(16, Unknown) & low & stripeEnd(7)).decode(room = area)
  (info(16, Unknown) & one).decode(room = area).check(cross(), {jfHeightFromRegions})
  passesLimit (info(16, Unknown) & one).decode(room = area - 1)

proc intermediateRegions() =
  ## They are for other segments and are not painted.
  let one = segment(36, cross().region(usual(0)))
  let endless = segment(36, cross().region(usual(0)) & bytes(8, 4), len = Unknown)
  for data in [one, endless]:
    (info(16, 8) & data & EndOfPage).decode.check(blank(16, 8, 0))
  lacks("page of unknown height", (info(16, Unknown) & one).decode)

proc notBuilt() =
  let mmr = bytes(16, 4) & bytes(8, 4) & bytes(0, 8) & "\0\1data"
  let more = bytes(16, 4) & bytes(8, 4) & bytes(0, 8) & "\0\x10" & repeat('\1', 30)
  for kind in [36, 38, 39]:
    for len in [-1'i64, 100, Unknown]:
      lacks(
        "generic region in MMR", (info(16, 8) & segment(kind, mmr, len = len)).decode
      )
      lacks(
        "generic region with 12 movable pixels",
        (info(16, 8) & segment(kind, more, len = len)).decode,
      )
  # Elsewhere that bit means nothing.
  var coded = cross().region(usual(1))
  coded[17] = char(ord(coded[17]) or 0x10)
  (info(16, 8) & segment(38, coded)).decode.check(cross())

proc pageNumbers() =
  let other = segment(38, cross().region(usual(0)), page = 2)
  let second = info(16, 8).replace("\x30\0\1", "\x30\0\2")
  let white = blank(16, 8, 0)
  (info(16, 8) & other).decode.check(cross())
  (info(16, 8) & second & other).decode.check(white, {jfPageRepeated, jfSegmentSkipped})
  (info(16, 8) & EndOfPage & other).decode.check(white, {jfSegmentSkipped})
  let own = segment(38, cross().region(usual(0)))
  (info(16, 8) & EndOfPage & own).decode.check(cross())
  (info(16, 8) & second & own).decode.check(cross(), {jfPageRepeated})

when isMainModule:
  wholePage()
  everyCoding()
  oneMovedPixel()
  places()
  operators()
  cutData()
  cutSegment()
  regionsLeftOut()
  regionsWithoutPixels()
  unknownLengths()
  unknownHeights()
  soundRows()
  limits()
  intermediateRegions()
  notBuilt()
  pageNumbers()
