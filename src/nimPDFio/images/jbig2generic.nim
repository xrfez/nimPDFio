## The generic regions of JBIG2 pictures in arithmetic coding: pixels that are each coded with
## the ones above and before them as context.

import ./jbig2arith

type
  Bitmap* = object ## Pixels of 1 bit, where 1 is black.
    width*, height*: int
    rowBytes*: int
    bits*: seq[byte]
      ## The top row first, each padded with zeros to a whole byte. The first pixel of a byte
      ## is its highest bit.

  GenericTemplate* = range[0 .. 3]
    ## The shape of a context: 16, 13, 10 and 10 pixels on 3, 3, 3 and 2 rows.

  MovablePixel* = tuple[x, y: int]
    ## Where a pixel of the context stands that a file can move, seen from the pixel that is
    ## decoded.

  GenericCoding* = object ## How a generic region is coded.
    shape*: GenericTemplate
    isPredicted*: bool ## A row that is the one above again is told by one bit.
    movable*: array[4, MovablePixel]
      ## Those after `movablePixels(shape)` are not looked at.

  GenericRegion* = object
    bitmap*: Bitmap
    soundRows*: int
      ## Rows from the top that are to be shown: `bitmap.height` unless the data ended
      ## without its marker and the decoder needed more than 3 bytes that are not there.
    certainRows*: int
      ## Rows from the top that no missing byte had a part in: `bitmap.height` for data that
      ## ends with its marker.

  Shape = object
    ## A context as bits of a number, with the movable pixels in their usual places. The
    ## bits are three runs of neighbours, each with its rightmost pixel in the lowest bit:
    ## those before the pixel, from bit 0 up, those on the row above, and those two above.
    size: int
    above, above2: int ## The lowest bit of the run.
    ahead, ahead2: int ## Columns from the pixel to the right end of the run.
    movableBits: seq[int]
    usual: seq[MovablePixel]
    prediction: int ## The context of the bit that tells whether a row is to be repeated.

const
  Shapes: array[GenericTemplate, Shape] = [
    Shape(
      size: 16,
      above: 4,
      above2: 11,
      ahead: 3,
      ahead2: 2,
      movableBits: @[4, 10, 11, 15],
      usual: @[(3, -1), (-3, -1), (2, -2), (-2, -2)],
      prediction: 0x9B25,
    ),
    Shape(
      size: 13,
      above: 3,
      above2: 9,
      ahead: 3,
      ahead2: 2,
      movableBits: @[3],
      usual: @[(3, -1)],
      prediction: 0x0795,
    ),
    Shape(
      size: 10,
      above: 2,
      above2: 7,
      ahead: 2,
      ahead2: 1,
      movableBits: @[2],
      usual: @[(2, -1)],
      prediction: 0x00E5,
    ),
    Shape(
      size: 10,
      above: 4,
      above2: 10, # It has no such run.
      ahead: 2,
      ahead2: 0,
      movableBits: @[4],
      usual: @[(2, -1)],
      prediction: 0x0195,
    ),
  ]
  MostInvented = 3
    ## Bytes past the end of data without a marker up to which rows are kept: the decoder
    ## reads 2 ahead, and the FF of the marker would have been the third.

func initBitmap*(width, height: int): Bitmap =
  ## A white one.
  let rowBytes = (width + 7) div 8
  result = Bitmap(
    width: width,
    height: height,
    rowBytes: rowBytes,
    bits: newSeq[byte](rowBytes * height),
  )

func movablePixels*(shape: GenericTemplate): int =
  ## The number of pixels in its context that a file can move.
  result = if shape == 0: 4 else: 1

func canBeKnown*(pixel: MovablePixel): bool =
  ## It is decoded before the pixel that it helps to decode.
  result = pixel.y < 0 or (pixel.y == 0 and pixel.x < 0)

func byteAt*(bitmap: Bitmap, y, i: int): int {.inline.} =
  ## The 8 pixels of row `y` from column 8 * `i` on, white above the picture and beside it.
  if y >= 0 and i in 0 ..< bitmap.rowBytes:
    result = int(bitmap.bits[y * bitmap.rowBytes + i])
  else:
    result = 0

func pixelAt(bitmap: Bitmap, x, y: int): int {.inline.} =
  ## White outside the picture.
  result = bitmap.byteAt(y, x shr 3) shr (7 - (x and 7)) and 1

func withMoved(
    context: int, bitmap: Bitmap, x, y: int, coding: GenericCoding, shape: static int
): int {.inline.} =
  ## `context` with the pixels that the file has moved in place of the usual ones.
  result = context
  for i, bit in Shapes[shape].movableBits:
    let place = coding.movable[i]
    result = result and not (1 shl bit)
    result = result or bitmap.pixelAt(x + place.x, y + place.y) shl bit

func decodeRow(
    d: var ArithDecoder,
    data: openArray[byte],
    contexts: var openArray[ArithContext],
    bitmap: var Bitmap,
    y: int,
    coding: GenericCoding,
    shape: static int,
    isMoved: static bool,
) =
  ## Decodes one row. The context slides along it: each step takes in the pixel just decoded
  ## and the next one of both rows above, and drops the left end of each run.
  const
    s = Shapes[shape]
    entering = 1 shl s.above or 1 shl s.above2
    kept = ((1 shl s.size) - 1) and not entering
  let rowStart = y * bitmap.rowBytes
  var above = bitmap.byteAt(y - 1, 0)
  var above2 = bitmap.byteAt(y - 2, 0)
  # The context of a pixel left of the row, which sees the first columns above.
  var context =
    (above shr (8 - s.ahead) shl s.above or above2 shr (8 - s.ahead2) shl s.above2) and
    ((1 shl s.size) - 1)
  var pixel = 0
  for i in 0 ..< bitmap.rowBytes:
    above = (above and 0xff) shl 8 or bitmap.byteAt(y - 1, i + 1)
    above2 = (above2 and 0xff) shl 8 or bitmap.byteAt(y - 2, i + 1)
    var decoded = 0
    for column in 0 ..< min(8, bitmap.width - 8 * i):
      context =
        (context shl 1 or pixel) and kept or
        (above shr (15 - column - s.ahead) and 1) shl s.above
      when s.above2 < s.size:
        context = context or (above2 shr (15 - column - s.ahead2) and 1) shl s.above2
      when isMoved:
        let index = context.withMoved(bitmap, 8 * i + column, y, coding, shape)
      else:
        let index = context
      pixel = d.decodeBit(data, contexts, index)
      decoded = decoded or pixel shl (7 - column)
      when isMoved:
        # A moved pixel can stand on this row, as near as the last one.
        bitmap.bits[rowStart + i] = byte(decoded)
    bitmap.bits[rowStart + i] = byte(decoded)

func repeatRow(bitmap: var Bitmap, y: int) =
  ## Makes row `y` the one above it. Above the first row all is white.
  if y > 0:
    let start = y * bitmap.rowBytes
    for i in start ..< start + bitmap.rowBytes:
      bitmap.bits[i] = bitmap.bits[i - bitmap.rowBytes]

func decodeRows(
    data: openArray[byte],
    region: var GenericRegion,
    coding: GenericCoding,
    shape: static int,
    isMoved: static bool,
) =
  ## Decodes until the pixels or the data run out, and tells which rows to show and which
  ## are certain. Data that ends with its marker is whole, whatever the decoder invents.
  var d = initArithDecoder(data)
  var contexts = newSeq[ArithContext](1 shl Shapes[shape].size)
  var isRepeated = false
  var y = 0
  region.soundRows = 0
  region.certainRows = 0
  while y < region.bitmap.height and
      (d.inventedBytes <= MostInvented or d.standsOnEndMark(data)):
    if coding.isPredicted and d.decodeBit(data, contexts, Shapes[shape].prediction) == 1:
      isRepeated = not isRepeated
    if isRepeated:
      region.bitmap.repeatRow(y)
    else:
      d.decodeRow(data, contexts, region.bitmap, y, coding, shape, isMoved)
    inc y
    if d.inventedBytes == 0:
      region.certainRows = y
    if d.inventedBytes <= MostInvented:
      region.soundRows = y
  if d.inventedBytes == 0 or d.standsOnEndMark(data):
    region.soundRows = region.bitmap.height
    region.certainRows = region.bitmap.height

func hasMoved(coding: GenericCoding): bool =
  result = false
  for i, place in Shapes[coding.shape].usual:
    if coding.movable[i] != place:
      result = true

func decodeGeneric*(
    data: openArray[byte], width, height: Natural, coding: GenericCoding
): GenericRegion =
  ## Decodes a region of `width` by `height` pixels from its coded data alone. It takes
  ## memory and time for all of them, so check the size of one from a file.
  ##
  ## Whole when the decoder stopped at the marker FF AC: every row is then certain. Without
  ## the marker, rows are kept up to 3 bytes that are not there. `certainRows` counts those
  ## no missing byte had a part in; `soundRows` counts those that are shown. Rows below them
  ## stay white.
  result = GenericRegion(
    bitmap: initBitmap(width, height), soundRows: height, certainRows: height
  )
  let isMoved = coding.hasMoved
  template rows(shape: static int) =
    if isMoved:
      decodeRows(data, result, coding, shape, isMoved = true)
    else:
      decodeRows(data, result, coding, shape, isMoved = false)

  if width > 0 and height > 0:
    case coding.shape
    of 0:
      rows(0)
    of 1:
      rows(1)
    of 2:
      rows(2)
    of 3:
      rows(3)
