## An image as cells of 8 bits a channel, halved while its rows arrive.
##
## Halving makes one cell of the cells two by two each way: their mean, each counted by the
## pixels of the image that it covers. An image halved `n` times was halved so `n` times over,
## so `halve` makes of a plane, without the file, the very bytes that reading the image halved
## once more gives. Two rows of each size are held beside the cells, so that the image itself
## is never needed whole.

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

  Stage = object
    ## Two rows of cells of one size, which make one row of cells twice as large.
    top, bottom: seq[byte]
    held: int ## How many of the two are there.
    made: int ## How many rows were made of them so far.

  PlaneBuilder* = object
    ## Makes a plane of rows that come from the top down. Construct with `initPlaneBuilder`.
    plane: Plane
    rows, added: int # Of pixels.
    stages: seq[Stage] # `stages[n]` takes the rows that were halved `n` times.

  Cut = object
    ## The pixels of the image that the cells of two rows cover. At its right and at the end
    ## of its data they are fewer.
    side: int ## Of a whole cell, each way.
    last: int ## The columns of the last cell of a row.
    below: int ## The rows of the lower of the two rows, 0 when there is none.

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
    stages: newSeq[Stage](halvings),
  )
  for n, stage in result.stages.mpairs:
    let size = cellsOf(width, n) * channels
    stage.top = newSeqUninit[byte](size)
    stage.bottom = newSeqUninit[byte](size)

func cutOf(fullWidth, rows, halvings, pair: int): Cut =
  ## For the rows `2 * pair` and `2 * pair + 1` of an image that was halved `halvings` times
  ## and has data for `rows` rows of pixels.
  let side = 1 shl halvings
  Cut(
    side: side,
    last: fullWidth - (cellsOf(fullWidth, halvings) - 1) * side,
    below: clamp(rows - (2 * pair + 1) * side, 0, side),
  )

func mean(sum, count: int): byte {.inline.} =
  ## Rounded to the nearest, and a half to the even number: rounded up each time, an image
  ## would get lighter with every halving.
  let
    whole = sum div count
    rest = 2 * (sum mod count)
  byte(whole + int(rest > count or (rest == count and whole mod 2 == 1)))

func halveRows(
    cells: var openArray[byte],
    top, bottom: openArray[byte],
    channels: static int,
    cut: Cut,
) =
  ## Sets a row of cells to the means of the cells of two rows, two by two. Where `cut` has
  ## no lower row, `bottom` is not counted, whatever it holds.
  let
    width = top.len div channels
    # Cells made of four whole ones: their mean needs no weights.
    plain =
      if cut.below == cut.side:
        (if cut.last == cut.side: width else: width - 1) div 2
      else:
        0
  doAssert cells.len == cellsOf(width, 1) * channels and bottom.len == top.len
  {.push boundChecks: off, overflowChecks: off.}
  for x in 0 ..< plain:
    for channel in 0 ..< channels:
      let
        at = 2 * x * channels + channel
        sum =
          top[at].uint32 + top[at + channels].uint32 + bottom[at].uint32 +
          bottom[at + channels].uint32
      # As `mean` rounds: a half is carried only when the quotient is odd.
      cells[x * channels + channel] = byte((sum + 1 + ((sum shr 2) and 1)) shr 2)
  {.pop.}
  for x in plain ..< cells.len div channels:
    let
      left = 2 * x
      right = min(left + 1, width - 1)
      leftColumns = if left == width - 1: cut.last else: cut.side
      rightColumns =
        if right == left:
          0
        elif right == width - 1:
          cut.last
        else:
          cut.side
      pixels = (cut.side + cut.below) * (leftColumns + rightColumns)
    for channel in 0 ..< channels:
      let
        l = left * channels + channel
        r = right * channels + channel
        above = leftColumns * top[l].int + rightColumns * top[r].int
        under = leftColumns * bottom[l].int + rightColumns * bottom[r].int
      cells[x * channels + channel] = mean(cut.side * above + cut.below * under, pixels)

func halve*(plane: var Plane, rows: Positive) =
  ## Halves a plane once more without the file it came from. The cells are, byte for byte,
  ## those that reading the image halved one more time gives. `rows` are the rows of pixels
  ## that the image has data for, as `ReducedImage.rows` says. A plane that reading would
  ## not halve further, a single cell or one halved `MaxHalvings` times, stays as it is.
  if plane.bytes.len > 0:
    let times = plane.halvings + 1
    if usableHalvings(plane.fullWidth, plane.fullHeight, times) == times:
      let
        size = plane.width * plane.channels
        width = cellsOf(plane.width, 1)
        height = cellsOf(plane.height, 1)
        halfSize = width * plane.channels
      var cells = newSeqUninit[byte](halfSize * height)
      for y in 0 ..< height:
        let
          top = 2 * y * size
          bottom =
            if 2 * y + 1 < plane.height:
              top + size
            else:
              top
          cut = cutOf(plane.fullWidth, rows, plane.halvings, y)
        template halveTo(channels: static int) =
          cells.toOpenArray(y * halfSize, (y + 1) * halfSize - 1).halveRows(
            plane.bytes.toOpenArray(top, top + size - 1),
            plane.bytes.toOpenArray(bottom, bottom + size - 1),
            channels,
            cut,
          )

        if plane.channels == 1:
          halveTo(1)
        else:
          halveTo(3)
      plane.bytes = move(cells)
      plane.width = width
      plane.height = height
      plane.halvings = times

func halveOn(b: var PlaneBuilder) =
  ## Halves the rows that wait, the smallest cells first. Two rows of a size make one of the
  ## next size, and after the last row of pixels a single one does. The largest cells go
  ## into the plane.
  let isEnd = b.added == b.rows
  for n in 0 ..< b.stages.len:
    if b.stages[n].held == 2 or (isEnd and b.stages[n].held == 1):
      let cut = cutOf(b.plane.fullWidth, b.rows, n, b.stages[n].made)
      template halveTo(cells: untyped) =
        # The rows read and the row written are never the same `seq`.
        if b.plane.channels == 1:
          cells.halveRows(b.stages[n].top, b.stages[n].bottom, 1, cut)
        else:
          cells.halveRows(b.stages[n].top, b.stages[n].bottom, 3, cut)

      if n == b.stages.high:
        let
          size = b.plane.width * b.plane.channels
          first = b.stages[n].made * size
        halveTo b.plane.bytes.toOpenArray(first, first + size - 1)
      else:
        if b.stages[n + 1].held == 0:
          halveTo b.stages[n + 1].top
        else:
          halveTo b.stages[n + 1].bottom
        inc b.stages[n + 1].held
      b.stages[n].held = 0
      inc b.stages[n].made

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
      if b.stages[0].held == 0:
        copyMem(addr b.stages[0].top[0], addr pixels[i * size], size)
      else:
        copyMem(addr b.stages[0].bottom[0], addr pixels[i * size], size)
      inc b.stages[0].held
      inc b.added
      b.halveOn()

func finish*(b: var PlaneBuilder): Plane =
  ## Hands over the plane, once every row was added.
  doAssert b.added == b.rows, "rows of the plane are missing"
  result = move(b.plane)
