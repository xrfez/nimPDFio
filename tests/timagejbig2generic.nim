## Without the module this file does not compile. Each check in it was also taken out alone and
## a proc here failed: the limits, for one region, for all together, for a product too large
## to count and for a height that a region tells; an operator or a movable pixel that the
## standard does not have; a region without data; the refusals by name; the region that is
## for other segments; the length FFFFFFFF with its marker and its number of rows; the page
## number after the end of the page and after a second page; each edge of the page and the
## masks of the bytes there; the sign of a place; a page that grows; the marker FF AC, including
## one finished only by standing on it, and the 3 bytes kept when it is missing, from both
## sides; the height, the rows and the stripes that are told; and each edge of a region that a
## context reaches over. A region of 0 by 4,294,967,295 pixels hung.
## With "no byte is missing" as a second way to be whole, zeros and the next segment's bytes
## in place of the end, a swallowed neighbour and a count below the rows coded passed as whole.
## With `certainRows` counted down to the first missing byte, rows with wrong pixels were
## certain. It was also wrong without each of these alone: the region that is cut, the one left
## out, the one whose header is cut, the topmost of two, the top edge of the page, the region
## wholly above it, and `decodedRows` as its limit.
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

func contextOf*(pixels: Pixels, x, y: int, coding: Coding): int =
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

func blank*(width, height, color: int): Pixels =
  result = newSeq[seq[int]](height)
  for row in result.mitems:
    for _ in 1 .. width:
      row.add color

func put*(page: var Pixels, pixels: Pixels, left, top, operator: int) =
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

func pageOf(pixels: Pixels, coding: Coding, coded: string): string =
  info(pixels[0].len, pixels.len) &
    segment(38, regionHeader(pixels[0].len, pixels.len, coding) & coded)

proc check*(
    picture: Jbig2Picture,
    page: Pixels,
    faults: set[Jbig2Fault] = {},
    status = dsWhole,
    decoded = page.len,
    padding = '\xff',
    what = "",
    certain = decoded,
) =
  let image = picture.image
  doAssert image.width == page[0].len and image.height == page.len,
    what & ": " & $image.width & " by " & $image.height
  doAssert image.samples == page.samples(padding), what & ": samples differ"
  doAssert image.status == status, what & ": " & $image.status
  doAssert image.decodedRows == decoded, what & ": decodedRows " & $image.decodedRows
  doAssert picture.faults == faults, what & ": " & $picture.faults
  doAssert picture.certainRows == certain,
    what & ": certainRows " & $picture.certainRows

proc checkCut(
    picture: Jbig2Picture,
    faults = {jfRegionCut},
    decoded = 0 .. int.high,
    padding = '\xff',
    what = "",
) =
  ## A page of one region that is not whole. From `decodedRows` on is the page colour.
  let image = picture.image
  let rowBytes = (image.width + 7) div 8
  doAssert image.status == dsCut, what & ": " & $image.status
  doAssert picture.faults == faults, what & ": " & $picture.faults
  doAssert picture.certainRows == 0, what & ": certainRows " & $picture.certainRows
  doAssert image.decodedRows in decoded, what & ": decodedRows " & $image.decodedRows
  doAssert image.samples[image.decodedRows * rowBytes .. ^1] ==
    repeat(padding, (image.height - image.decodedRows) * rowBytes),
    what & ": the page does not show below the drawn rows"

func rightRows(picture: Jbig2Picture, pixels: Pixels, padding = '\xff'): int =
  ## Rows from the top that are those of `pixels`.
  let rowBytes = (pixels[0].len + 7) div 8
  let expected = pixels.samples(padding)
  result = 0
  while result < pixels.len and
      picture.image.samples.toOpenArray(result * rowBytes, (result + 1) * rowBytes - 1) ==
      expected.toOpenArray(result * rowBytes, (result + 1) * rowBytes - 1)
  :
    inc result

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

func stripeEnd*(lastRow: int64): string =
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
  ## The lengths of the segments agree with what is left. A missing marker is never whole.
  let pixels = noise(3, 50, 40)
  for (kind, isPredicted) in [(0, false), (1, true), (2, false), (3, true)]:
    let coding = usual(kind, isPredicted)
    let header = regionHeader(50, 40, coding)
    let coded = pixels.encode(coding)
    var rows = 0
    for stop in 1 ..< coded.len:
      let data = info(50, 40) & segment(38, header & coded[0 ..< stop]) & EndOfPage
      let picture = data.decode
      let what = "template " & $kind & ", " & $stop & " of " & $coded.len
      picture.checkCut(what = what)
      let right = picture.rightRows(pixels)
      doAssert right in rows .. picture.image.decodedRows, what & ": " & $right
      rows = right
    # Without the marker alone nothing is lost, though nobody can tell.
    doAssert rows == 40, "template " & $kind & " has only " & $rows & " right rows"
    let whole = info(50, 40) & segment(38, header & coded) & EndOfPage
    whole.decode.check(pixels, what = "template " & $kind)

proc cutSegment() =
  ## The input ends before the length of the segment: a file that ends inside the region.
  let pixels = noise(4, 50, 40)
  let data = info(50, 40, 4) & segment(38, pixels.region(usual(0), operator = 4))
  let picture = data[0 ..< ^130].decode
  picture.checkCut(decoded = 10 .. 39, padding = '\0', what = "file ends inside")
  doAssert picture.rightRows(pixels, '\0') >= 10
  # One byte off the end takes the marker. The length still says the region goes on.
  let short = data[0 ..< ^1].decode
  short.checkCut(decoded = 40 .. 40, padding = '\0', what = "marker byte missing")
  doAssert short.rightRows(pixels, '\0') == 40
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
    cross(), {jfRegionLeftOut}, dsCut, certain = 0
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
        let data =
          regionHeader(16, 8, marked) & cross()[0 ..< rows].encode(marked) &
          bytes(told, 4)
        var page = both
        page.put(cross()[0 ..< rows], 0, 0, 0)
        (info(32, 8) & segment(38, data, len = Unknown) & next & EndOfPage).decode.check(
          page, what = $marked & ", rows " & $told
        )
      # More rows are coded than told: the decoder stops before the marker.
      let longer = cross().region(marked) & bytes(5, 4)
      var page = both
      page.put(cross()[0 ..< 5], 0, 0, 0)
      (info(32, 8) & segment(38, longer, len = Unknown) & next & EndOfPage).decode.check(
        page, {jfRegionCut}, dsCut, what = $marked & ", 5 of 8 rows", certain = 0
      )
  # The number of rows, or the marker before it, is not there.
  let endless = segment(38, cross().region(usual(0)), len = Unknown)
  (info(16, 8) & endless).decode.check(cross(), status = dsCut)
  for stop in [endless.len - 1, endless.len - 2]:
    let picture = (info(16, 8) & endless[0 ..< stop]).decode
    picture.checkCut(what = "unknown length cut at " & $stop)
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
  picture.checkCut(
    {jfRegionCut, jfHeightFromRegions}, 5 .. 30, what = "height from a cut region"
  )
  doAssert picture.rightRows(pixels) >= 5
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

func pinned(seed, kind: int, predicted: bool): Pixels =
  ## The picture `find` would draw for this seed, template and prediction.
  var rng = initRand(seed)
  for k in 0 .. 3:
    for pred in [false, true]:
      let pixels = rng.random(8 + rng.rand(24), 12 + rng.rand(20))
      if k == kind and pred == predicted:
        return pixels

proc continuesOnTheMarker() =
  ## Past 3 invented bytes a region that ends on FF AC is still finished, and whole.
  let pixels = noise(7, 48, 30)
  let coding = usual(0)
  let coded = pixels.encode(coding)
  let marked = pageOf(pixels, coding, coded[0 ..< 2] & "\xff\xac").decode
  doAssert marked.image.status == dsWhole
  doAssert marked.faults == {}
  doAssert marked.certainRows == pixels.len
  let rowBytes = (pixels[0].len + 7) div 8
  doAssert marked.image.samples[^rowBytes .. ^1] != repeat('\xff', rowBytes)

proc endMarker() =
  ## The marker the decoder stopped at, not the last two bytes, says a region is whole.
  for kind in 0 .. 3:
    for predicted in [false, true]:
      let coding = usual(kind, predicted)
      let pixels = noise(20 + kind, 40, 24)
      let coded = pixels.encode(coding)
      let what = "template " & $kind & " predicted " & $predicted
      pageOf(pixels, coding, coded).decode.check(pixels, what = what & " marked")
      # Every row is drawn and right, but nothing says so.
      for missing in 1 .. 2:
        pageOf(pixels, coding, coded[0 ..< ^missing]).decode.check(
          pixels, {jfRegionCut}, dsCut, what = what & " unmarked", certain = 0
        )
      let planted = coded[0 ..< 4] & "\xff\x93" & coded[4 .. ^1]
      pageOf(pixels, coding, planted).decode.checkCut(what = what & " FF 93")
      pageOf(pixels, coding, coded & "\x01\x02\x03").decode.check(
        pixels, what = what & " junk"
      )
      for color in 0 .. 1:
        for (width, height) in [(1, 1), (40, 24)]:
          let plain = blank(width, height, color)
          pageOf(plain, coding, plain.encode(coding)).decode.check(
            plain, what = what & " plain " & $color
          )

proc foreignEnds() =
  ## Other bytes stand where the end should be, as many as were lost. The decoder mostly
  ## misses none, and some of the rows are wrong.
  for kind in 0 .. 3:
    for predicted in [false, true]:
      let coding = usual(kind, predicted)
      let pixels = noise(30 + kind, 40, 24)
      let coded = pixels.encode(coding)
      let next = segment(38, pixels.region(coding))
      var wrong = 0
      for lost in 1 .. 12:
        for (name, other) in {
          "zeros": repeat('\0', lost), "the next segment": next[0 ..< lost]
        }:
          let picture = pageOf(pixels, coding, coded[0 ..< ^lost] & other).decode
          picture.checkCut(what = $coding & ", " & $lost & " bytes of " & name)
          let right = picture.rightRows(pixels)
          doAssert right >= 18, $coding & " has only " & $right & " right rows"
          wrong += ord(right < pixels.len)
      doAssert wrong > 0, $coding

proc swallowedNeighbour() =
  ## Two regions of unknown length. The first has lost its marker and its number of rows, so
  ## it goes on to those of the second.
  let pixels = noise(8, 40, 24)
  for kind in 0 .. 3:
    let coding = usual(kind)
    let first = segment(38, pixels.region(coding) & bytes(24, 4), len = Unknown)
    let second =
      segment(38, pixels.region(coding, y = 24) & bytes(24, 4), len = Unknown)
    let page = info(40, 48)
    (page & first & second & EndOfPage).decode.check(pixels & pixels)
    let picture = (page & first[0 ..< ^6] & second & EndOfPage).decode
    picture.checkCut(decoded = 24 .. 24, what = "template " & $kind)

proc certainRows() =
  ## They end above the highest region that is not whole or was left out.
  let pixels = noise(9, 50, 20)
  let page = info(50, 60)
  let coded = pixels.region(usual(0))
  func certain(segments: string): int =
    (page & segments & EndOfPage).decode.certainRows

  func whole(y: int): string =
    segment(38, pixels.region(usual(0), y = y))

  func cut(y: int): string =
    segment(38, pixels.region(usual(0), y = y)[0 ..< ^2])

  let every = whole(0) & whole(20) & whole(40)
  doAssert certain(every) == 60
  doAssert certain(whole(0) & stripeEnd(19) & cut(20) & stripeEnd(39)) == 20
  doAssert certain(whole(0) & cut(20) & whole(40)) == 20
  doAssert certain(cut(40) & cut(20) & whole(0)) == 20
  doAssert certain(cut(20) & cut(40) & whole(0)) == 20
  # It begins above the page, ends there, or has no part in it.
  doAssert certain(every & cut(-5)) == 0
  doAssert certain(every & cut(-19)) == 0
  doAssert certain(every & cut(-20)) == 60
  doAssert certain(every & cut(60)) == 60
  # Left out: without data, with an operator that does not exist.
  let header = regionHeader(50, 20, usual(0), y = 20)
  doAssert certain(every & segment(38, header)) == 20
  let damaged = regionHeader(50, 20, usual(0), y = 20, operator = 5)
  doAssert certain(every & segment(38, damaged & "data")) == 20
  # Where a region is whose header is cut nobody knows.
  for stop in 0 ..< header.len:
    let picture = (page & every & segment(38, header[0 ..< stop])).decode
    doAssert picture.image.decodedRows == 60
    doAssert picture.certainRows == 0, $stop & " bytes"
  # Rows that nothing has drawn are not certain: the input ends in the second header.
  let ended = (page & whole(0) & segment(38, coded)[0 ..< 8]).decode
  doAssert ended.image.status == dsCut
  doAssert ended.image.decodedRows == 20
  doAssert ended.certainRows == 20

proc pinnedCounts() =
  ## 3 invented bytes keep every row. 4 do not.
  let threePixels = pinned(1, 1, true)
  doAssert threePixels[0].len == 27 and threePixels.len == 30
  let threeCoding = usual(1, true)
  let threeCoded = threePixels.encode(threeCoding)
  let three = pageOf(threePixels, threeCoding, threeCoded[0 ..< ^2]).decode
  three.checkCut(decoded = 30 .. 30, what = "needs 3")
  let fourPixels = pinned(1, 0, false)
  doAssert fourPixels[0].len == 11 and fourPixels.len == 32
  let fourCoding = usual(0)
  let fourCoded = fourPixels.encode(fourCoding)
  let four = pageOf(fourPixels, fourCoding, fourCoded[0 ..< ^4]).decode
  four.checkCut(decoded = 0 .. 31, what = "needs 4")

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
  continuesOnTheMarker()
  endMarker()
  foreignEnds()
  swallowedNeighbour()
  certainRows()
  pinnedCounts()
