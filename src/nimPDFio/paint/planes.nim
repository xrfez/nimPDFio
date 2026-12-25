## An image as cells of 8 bits a channel, halved while its rows arrive.
##
## A cell of an image halved `n` times is the mean of a square of `2^n` pixels a side. Only one
## row of sums is held beside the cells, so that the image itself is never needed whole.

const MaxHalvings* = 8 ## How often an image is halved at most: 256 pixels make one cell.

type
  Plane* = object ## The cells of an image, the top row first, no padding.
    width*, height*: int
      ## In cells. `height` counts the rows of cells that are there, which are fewer than
      ## `fullHeight` asks for when the image has less data.
    channels*: int ## 1 gray or coverage, 3 red, green and blue. 0 in an empty plane.
    halvings*: int
      ## How often the image was halved, which can be less than was asked for: a cell is
      ## the mean of up to `2^halvings` pixels a side.
    fullWidth*, fullHeight*: int
      ## In pixels. A last cell covers only the pixels that are left: with a `fullWidth` of 5
      ## and one halving, the third cell of a row is one pixel wide.
    bytes*: seq[byte] ## `channels` bytes a cell.

  ImageFault* = enum
    ## What was worked around in an image. `$` gives a sentence for a user.
    ifSamples = "the image's data is cut or damaged"
    ifSize = "the image's data has another size than its dictionary says"
    ifBits = "the image has no usable /BitsPerComponent and is read with 8"
    ifColourSpace = "the image's colour space was repaired or approximated"
    ifOwnColours =
      "the image's /ColorSpace does not fit, so its JPEG data says the colours"
    ifDecode = "the image's /Decode is too short or no list of numbers, and is not used"
    ifColours = "the image has tints for which its colour space gives no colour"
    ifMask = "the image has a mask, which is not used"

  ReducedImage* = object
    ## An image of a file, ready to paint. A stencil has only `alpha`, where to paint with the
    ## current colour; any other image has only `colour` and is opaque.
    colour*, alpha*: Plane
    rows*: int
      ## Rows of pixels of the image before any halving, from the top, that the file has data
      ## for; of a JPEG, rows of its own height. `Plane.height` counts cells instead. Nothing
      ## is known of the rows below: they are to be left open. Where the data ends inside a
      ## row of cells, those cells are the mean of the rows of pixels that are there.
    faults*: set[ImageFault]

  PlaneBuilder* = object
    ## Makes a plane of rows that come from the top down. Construct with `initPlaneBuilder`.
    plane: Plane
    rows, added: int # Of pixels.
    sums: seq[uint16] # Of each channel in the rows of one cell: 2^8 bytes fit.

func usableHalvings*(width, height: Positive, asked: Natural): int =
  ## How often an image is halved when `asked` for it: until it is a single cell, and
  ## `MaxHalvings` times at most.
  result = 0
  while result < min(asked, MaxHalvings) and max(width, height) > 1 shl result:
    inc result

func cellsOf*(pixels, halvings: Natural): int =
  ## How many cells cover the pixels of a side.
  (pixels + (1 shl halvings) - 1) shr halvings

func initPlaneBuilder*(
    width, height, rows, channels: Positive, halvings: range[0 .. MaxHalvings]
): PlaneBuilder =
  ## Starts a plane for an image of `width` by `height` pixels, of which the first `rows` rows
  ## will be added. Takes the memory for their cells, and none for other rows.
  let
    across = cellsOf(width, halvings)
    down = cellsOf(rows, halvings)
  result = PlaneBuilder(
    plane: Plane(
      width: across,
      height: down,
      channels: channels,
      halvings: halvings,
      fullWidth: width,
      fullHeight: height,
      bytes: newSeqUninit[byte](across * down * channels),
    ),
    rows: rows,
    sums: newSeq[uint16](
      if halvings > 0:
        width * channels
      else:
        0
    ),
  )

func addRow(sums: var openArray[uint16], row: openArray[byte]) =
  doAssert sums.len == row.len
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< row.len:
    sums[i] += uint16(row[i])
  {.pop.}

func setCells(
    cells: var openArray[byte],
    sums: openArray[uint16],
    channels: static int,
    halvings, rows: int,
) =
  ## Sets one row of cells to the means of `rows` rows of pixels, rounded to the nearest.
  let
    side = 1 shl halvings
    width = sums.len div channels
    whole = width shr halvings # Cells that are not cut at the right.
  doAssert cells.len == cellsOf(width, halvings) * channels
  {.push boundChecks: off, overflowChecks: off.}
  for x in 0 ..< cells.len div channels:
    let
      columns =
        if x < whole:
          side
        else:
          width - x * side
      pixels = uint32(rows * columns)
    for channel in 0 ..< channels:
      var sum = pixels div 2
      for i in 0 ..< columns:
        sum += sums[(x * side + i) * channels + channel]
      cells[x * channels + channel] =
        if rows == side and columns == side:
          byte(sum shr (2 * halvings))
        else:
          byte(sum div pixels)
  {.pop.}

func endCells(b: var PlaneBuilder) =
  ## Turns the sums of the rows added last into a row of cells.
  let
    size = b.plane.width * b.plane.channels
    last = b.added - 1
    first = (last shr b.plane.halvings) * size
    rows = last mod (1 shl b.plane.halvings) + 1
  template set(channels: static int) =
    b.plane.bytes.toOpenArray(first, first + size - 1).setCells(
      b.sums, channels, b.plane.halvings, rows
    )

  if b.plane.channels == 1:
    set(1)
  else:
    set(3)
  zeroMem(addr b.sums[0], b.sums.len * sizeof(b.sums[0]))

func add*(b: var PlaneBuilder, pixels: openArray[byte]) =
  ## Adds whole rows of pixels, `channels` bytes each, below those added before.
  let
    size = b.plane.fullWidth * b.plane.channels
    count = pixels.len div size
  doAssert pixels.len == count * size and count <= b.rows - b.added,
    "not the rows that the plane was made for"
  if b.plane.halvings == 0:
    if count > 0:
      copyMem(addr b.plane.bytes[b.added * size], addr pixels[0], pixels.len)
    b.added += count
  else:
    for i in 0 ..< count:
      b.sums.addRow(pixels.toOpenArray(i * size, (i + 1) * size - 1))
      inc b.added
      if b.added mod (1 shl b.plane.halvings) == 0 or b.added == b.rows:
        b.endCells()

func finish*(b: var PlaneBuilder): Plane =
  ## Hands over the plane, once every row was added.
  doAssert b.added == b.rows, "rows of the plane are missing"
  result = move(b.plane)
