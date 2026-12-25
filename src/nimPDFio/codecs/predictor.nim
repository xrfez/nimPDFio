## Undoes the prediction applied to a stream before Flate or LZW compression: TIFF predictor 2
## and the PNG predictors 10 to 15.

from std/strbasics import add
import ../limits
import ./decoded

type Predictor* = object
  ## The prediction part of a stream's /DecodeParms. The defaults are the PDF standard's.
  ## `unpredict` checks the values.
  predictor*: int = 1 ## 0 or 1 for none, 2 for TIFF, 10 to 15 for PNG.
  colors*: int = 1 ## Components in a pixel.
  bitsPerComponent*: int = 8 ## 1, 2, 4, 8 or 16.
  columns*: int = 1 ## Pixels in a row.

type RowFilter = range[0'u8 .. 4'u8] ## The filters a PNG row's first byte can name.

const WholeByte = 8 ## Bits.

func rowSize(p: Predictor): int =
  ## The bytes in a row, without a PNG row's filter byte, or 0 for a layout that cannot be.
  if p.colors < 1 or p.columns < 1 or p.bitsPerComponent notin [1, 2, 4, 8, 16]:
    result = 0
  elif p.colors > (high(int) - WholeByte) div p.bitsPerComponent div p.columns:
    # The size does not fit an `int`. Dividing the largest one keeps the check from overflowing.
    result = 0
  else:
    result = (p.colors * p.bitsPerComponent * p.columns + WholeByte - 1) div WholeByte

func predictedLen*(p: Predictor, size: Natural): int =
  ## The bytes that `size` bytes of rows take with the prediction `p` applied: each row of a
  ## PNG predictor has one more, for its filter. `size` for any other, and for a layout that
  ## cannot be.
  let rowBytes = p.rowSize
  result = size
  if p.predictor in 10 .. 15 and rowBytes > 0:
    # One more for a last row that is cut short. No size can overflow the sum.
    result += min(size div rowBytes + 1, high(int) - size)

# The loops over a row's bytes run without index checks, which would keep them from using
# vector instructions: `undoRow` and `undoTiff` pass slices of one length, and every index is
# below it. In all of them `row` receives `src` with the filter undone.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

func paeth(left, above, corner: byte): byte {.inline.} =
  ## The neighbour nearest to `left + above - corner`; a tie goes to the first of the three.
  # With guess = left + above - corner, the distances need no guess: guess - left is
  # above - corner, and guess - above is left - corner.
  let toLeft = abs(int32(above) - int32(corner))
  let toAbove = abs(int32(left) - int32(corner))
  let toCorner = abs(int32(left) + int32(above) - 2 * int32(corner))
  # Chosen by mask: an `if` compiles to a jump, mispredicted at every second byte of random data.
  let notLeft = -int32(toLeft > min(toAbove, toCorner))
  let notAbove = -int32(toAbove > toCorner)
  let other = (int32(above) and not notAbove) or (int32(corner) and notAbove)
  result = byte((int32(left) and not notLeft) or (other and notLeft))

proc copyRow(row: var openArray[byte], src: openArray[byte]) =
  for i in 0 ..< row.len:
    row[i] = src[i]

proc undoSub(row: var openArray[byte], src: openArray[byte], step: int) =
  for i in 0 ..< min(step, row.len):
    row[i] = src[i]
  for i in step ..< row.len:
    row[i] = src[i] + row[i - step]

proc undoUp(row: var openArray[byte], src, above: openArray[byte]) =
  for i in 0 ..< row.len:
    row[i] = src[i] + above[i]

proc undoAverage(row: var openArray[byte], src, above: openArray[byte], step: int) =
  for i in 0 ..< min(step, row.len):
    row[i] = src[i] + above[i] div 2
  for i in step ..< row.len:
    row[i] = src[i] + byte((int32(row[i - step]) + int32(above[i])) shr 1)

proc undoPaeth(row: var openArray[byte], src, above: openArray[byte], step: int) =
  for i in 0 ..< min(step, row.len):
    row[i] = src[i] + above[i]
  for i in step ..< row.len:
    row[i] = src[i] + paeth(row[i - step], above[i], above[i - step])

proc undoTiff16(row: var openArray[byte], src: openArray[byte], colors: int) =
  ## Adds samples of two bytes, high byte first. A row cut inside a sample ends in a high byte,
  ## which is treated as if a zero followed.
  let step = 2 * colors
  row.copyRow(src)
  for i in countup(step, row.len - 2, 2):
    let left = int32(row[i - step]) * 256 + int32(row[i - step + 1])
    let sum = int32(row[i]) * 256 + int32(row[i + 1]) + left
    row[i] = byte((sum shr 8) and 0xff)
    row[i + 1] = byte(sum and 0xff)
  if row.len mod 2 == 1 and row.len > step:
    row[row.len - 1] += row[row.len - 1 - step]

proc undoTiffPacked(
    row: var openArray[byte], src: openArray[byte], colors, bits, columns: int
) =
  ## Adds samples of 1, 2 or 4 bits, the first in a byte's high bits. Padding after the row's
  ## last sample stays as it is.
  let step = colors * bits
  let mask = (1 shl bits) - 1
  row.copyRow(src)
  # `bit` counts from the row's start to a sample's first bit.
  for bit in countup(step, min(step * columns, row.len * WholeByte) - 1, bits):
    let shift = WholeByte - bits - (bit and 7)
    let leftShift = WholeByte - bits - ((bit - step) and 7)
    let left = (int(row[(bit - step) shr 3]) shr leftShift) and mask
    let byteAt = int(row[bit shr 3])
    let sum = ((byteAt shr shift) + left) and mask
    row[bit shr 3] = byte((byteAt and not (mask shl shift)) or (sum shl shift))

{.pop.}

proc undoRow(
    row: var openArray[byte], src, above: openArray[byte], filter: RowFilter, step: int
) =
  ## Undoes the filter of the PNG row `src`. `above` is the row before it, undone, and `step`
  ## the distance to the same byte of the pixel on the left.
  assert src.len == row.len and above.len == row.len
  case filter
  of 0:
    row.copyRow(src)
  of 1:
    row.undoSub(src, step)
  of 2:
    row.undoUp(src, above)
  of 3:
    row.undoAverage(src, above, step)
  of 4:
    row.undoPaeth(src, above, step)

func readableLen(data: openArray[byte], stride: int): int =
  ## The bytes of `data` before the first PNG row whose filter byte names no filter.
  result = data.len
  for offset in countup(0, data.high, stride):
    if data[offset] > high(RowFilter):
      return offset

proc checkLastRow(output: var Decoded, size, rowBytes: int) =
  ## Marks the output as cut when the `size` bytes of input end inside a row.
  if size mod rowBytes > 0:
    output.status = dsCut
    output.offset = size

proc undoPng(data: openArray[byte], rowBytes, step, maxOut: int): Decoded =
  let stride = rowBytes + 1
  let readable = data.readableLen(stride)
  let rows = readable div stride + ord(readable mod stride > 0)
  let size = readable - rows
  if size > maxOut:
    raise limitError("maxDecodedStreamBytes")
  result = Decoded(data: newString(size))
  let noRow = newSeq[byte](min(rowBytes, size)) # what lies above the first row
  var start = 0
  for offset in countup(0, readable - 1, stride):
    let last = min(start + rowBytes, size) - 1
    template undo(above: openArray[byte]) =
      undoRow(
        result.data.toOpenArrayByte(start, last),
        data.toOpenArray(offset + 1, offset + 1 + last - start),
        above,
        data[offset],
        step,
      )

    if start == 0:
      undo(noRow)
    else:
      undo(result.data.toOpenArrayByte(start - rowBytes, last - rowBytes))
    start = last + 1
  if readable < data.len:
    result.status = dsDamaged
    result.offset = readable
  else:
    result.checkLastRow(data.len, stride)

proc undoTiff(data: openArray[byte], p: Predictor, rowBytes, maxOut: int): Decoded =
  if data.len > maxOut:
    raise limitError("maxDecodedStreamBytes")
  result = Decoded(data: newString(data.len))
  for start in countup(0, data.high, rowBytes):
    let last = start + min(rowBytes, data.len - start) - 1
    template row(): untyped =
      result.data.toOpenArrayByte(start, last)

    template src(): untyped =
      data.toOpenArray(start, last)

    case p.bitsPerComponent
    of 8:
      row.undoSub(src, p.colors)
    of 16:
      row.undoTiff16(src, p.colors)
    else:
      row.undoTiffPacked(src, p.colors, p.bitsPerComponent, p.columns)
  result.checkLastRow(data.len, rowBytes)

proc unpredict*(data: openArray[byte], p: Predictor, maxOut: Natural): Decoded =
  ## Returns the bytes that prediction `p` turned into `data`, rows padded to whole bytes. With
  ## any PNG predictor each row's own first byte names its filter, whatever `p.predictor` says.
  ## A last row that is cut short is kept as far as it goes, and the result is then cut.
  ##
  ## A PNG row with an unknown filter is damage: the output ends before it. A layout that
  ## cannot be, or whose row size does not fit an `int`, gives no bytes and is damage at offset
  ## 0. Without prediction (0 or 1) the layout is not looked at. Nothing is allocated for a row
  ## that `p` claims but `data` does not hold.
  ##
  ## Raises `PdfUnsupportedError` for any other predictor, and `PdfLimitError` when the output
  ## would pass `maxOut` bytes.
  case p.predictor
  of 0, 1:
    if data.len > maxOut:
      raise limitError("maxDecodedStreamBytes")
    result = Decoded()
    result.data.add data.toOpenArrayChar(0, data.high)
  of 2, 10 .. 15:
    let rowBytes = p.rowSize
    if rowBytes == 0:
      result = Decoded(status: dsDamaged)
    elif p.predictor == 2:
      result = undoTiff(data, p, rowBytes, maxOut)
    else:
      let step = (p.colors * p.bitsPerComponent + WholeByte - 1) div WholeByte
      result = undoPng(data, rowBytes, step, maxOut)
  else:
    let error = newException(
      PdfUnsupportedError, "unsupported PDF feature: predictor " & $p.predictor
    )
    error.feature = "predictor " & $p.predictor
    raise error
