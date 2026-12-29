## An image as cells of 8 bits a channel, halved while its rows arrive.
##
## Halving makes one cell of the cells two by two each way: their mean, each counted by the
## pixels of the image that it covers. An image halved `n` times was halved so `n` times over,
## so `halve` makes of a plane, without the file, the very bytes that reading the image halved
## once more gives. Two rows of each size are held beside the cells, so that the image itself
## is never needed whole.
##
## The colours of an image with a colour key, or with a soft mask of its own size, are averaged
## by their alpha: a pixel that does not show adds nothing, whatever colour the file gives it. Both planes are
## then halved together. A mask of another size is a plane by itself. Rows that a mask has
## no data for are opaque.

const
  MaxHalvings* = 8 ## How often an image is halved at most: 256 pixels make one cell.
  FewestPacked = 24
    ## Cells of three channels in a row from which on `halveColours` was measured to be the faster
    ## loop, always. Below 18 it depends on what is left over of a register.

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
    ifUncertain =
      "parts of the image may be wrong: its data does not end as it should, and may be cut"
    ifSize = "the image's data has another size than its dictionary says"
    ifBits =
      "the image has no usable /BitsPerComponent: read with 8, or fax and JBIG2 data with 1"
    ifColourSpace = "the image's colour space was repaired or approximated"
    ifOwnColours =
      "the image's /ColorSpace does not fit: JPEG data says its colours, other data is gray"
    ifDecode = "the image's /Decode is too short or no list of numbers, and is not used"
    ifColours = "the image has tints for which its colour space gives no colour"
    ifMask = "the image has a mask, which is not used"
    ifMaskMended = "the image's mask was repaired or approximated, or its data is cut"
    ifMatte =
      "the image's colours are mixed with the /Matte of its soft mask, which stays in them"

  ReducedImage* = object
    ## An image of a file, ready to paint. A stencil has only `alpha`, where to paint with the
    ## current colour. Any other image has `colour`, and `alpha` when a soft mask or a
    ## colour key says how opaque it is: from 0, not at all, to 255.
    colour*: Plane
    alpha*: Plane
      ## Of one channel. A soft mask can have another `fullWidth` and `fullHeight` than
      ## `colour`; it covers the same area. Where it has the same, a cell of `colour` is the
      ## mean of its pixels by their alpha, and black when none of them shows. Rows of cells
      ## that a mask lacks at its lower end are opaque.
    alphaIsShape*: bool
      ## `alpha` comes from a colour key. It then says where the image is, not how opaque it
      ## is there: in a group that knocks out, nothing is taken away where it is 0.
    rows*: int
      ## Rows of pixels of the image before any halving, from the top, that the file has data
      ## for; of a JPEG, rows of its own height. `Plane.height` counts cells instead. Nothing
      ## is known of the rows below: they are to be left open. Where the data ends inside a
      ## row of cells, those cells are the mean of the rows of pixels that are there.
    maskRows*: int
      ## Pixel rows a soft mask of another size has data for, from the top. 0 when there is
      ## no such mask. The cells stop there. Rows up to `alpha.fullHeight` still count as
      ## opaque when that mask is halved, so `halve` is given `fullHeight`, not this.
    faults*: set[ImageFault]

  PictureSides* = object
    ## How many pixels of a picture the sides of an image take, where it shows largest.
    across*, down*: float64

  Row = object ## Of cells of one size.
    cells: seq[byte]
    alpha: seq[byte] ## Of the same cells. Empty when they are averaged as they are.

  Stage = object
    ## Two rows of cells of one size, which make one row of cells twice as large.
    top, bottom: Row
    held: int ## How many of the two are there.
    made: int ## How many rows were made of them so far.

  BuilderKind* = enum ## What the rows of a plane belong to.
    bkOpaque ## An image that nothing is seen through, or a stencil.
    bkByAlpha ## An image with an alpha of its own size, whose rows come with it.
    bkMask ## A soft mask by itself. Its rows that are not added are opaque.

  PlaneBuilder* = object
    ## Makes a plane of rows that come from the top down. Construct with `initPlaneBuilder`.
    plane: Plane
    alpha: Plane # Empty without one.
    rows, added: int # Of pixels.
    covered: int # The rows of pixels that count. Those after `rows` are opaque.
    stages: seq[Stage] # `stages[n]` takes the rows that were halved `n` times.

  Cut = object
    ## The pixels of the image that the cells of two rows cover. At its right and at the end
    ## of its data they are fewer.
    side: int ## Of a whole cell, each way.
    last: int ## The columns of the last cell of a row.
    below: int ## The rows of the lower of the two rows, 0 when there is none.

  CellPair = object ## Two cells of a row that lie in one cell twice as large.
    left, right: int ## The same one, where a row ends with an odd cell.
    leftColumns, rightColumns: int ## Of pixels. 0 for a cell that is not there.

func usableHalvings*(width, height: Positive, asked: Natural): int =
  ## How often an image is halved when `asked` for it: until it is a single cell, and
  ## `MaxHalvings` times at most.
  result = 0
  while result < min(asked, MaxHalvings) and max(width, height) > 1 shl result:
    inc result

func halvingsFor*(sides: PictureSides, width, height: int): int =
  ## How often an image, or a mask, of this size in pixels can be halved and still have 2
  ## cells or more under each pixel of the picture, both ways.
  var cells = min(width.float64 / sides.across, height.float64 / sides.down)
  result = 0
  while result < MaxHalvings and cells >= 4:
    cells = cells / 2
    inc result

func halvingsFor*(plane: Plane, sides: PictureSides): int =
  ## How often the image of this plane is halved for a picture that shows it with these sides.
  usableHalvings(
    plane.fullWidth,
    plane.fullHeight,
    sides.halvingsFor(plane.fullWidth, plane.fullHeight),
  )

func sidesFor*(width, height: int, halvings: Natural): PictureSides =
  ## The sides in the picture for which an image of this size is halved `halvings` times.
  let pixel = float64(2 shl min(halvings, MaxHalvings))
  PictureSides(across: width.float64 / pixel, down: height.float64 / pixel)

func isByAlpha*(image: ReducedImage): bool =
  ## Whether the colours are means by their alpha: those of an image with a mask of its size
  ## or a colour key.
  image.alpha.bytes.len > 0 and image.alpha.fullWidth == image.colour.fullWidth and
    image.alpha.fullHeight == image.colour.fullHeight

func cellsOf*(pixels, halvings: Natural): int =
  ## How many cells cover the pixels of a side.
  (pixels + (1 shl halvings) - 1) shr halvings

func initPlane(
    width, height, rows, channels: Positive, halvings: range[0 .. MaxHalvings]
): Plane =
  let
    across = cellsOf(width, halvings)
    down = cellsOf(rows, halvings)
  Plane(
    width: across,
    height: down,
    channels: channels,
    halvings: halvings,
    fullWidth: width,
    fullHeight: height,
    bytes: newSeqUninit[byte](across * down * channels),
  )

func initRow(cells, channels: int, kind: BuilderKind): Row =
  Row(
    cells: newSeqUninit[byte](cells * channels),
    alpha: newSeqUninit[byte](if kind == bkByAlpha: cells else: 0),
  )

func initPlaneBuilder*(
    width, height, rows, channels: Positive,
    halvings: range[0 .. MaxHalvings],
    kind = bkOpaque,
): PlaneBuilder =
  ## Starts a plane for an image of `width` by `height` pixels, of which the first `rows` rows
  ## will be added. Takes the memory for their cells, and none for other rows. `channels` is
  ## 1 or 3.
  doAssert channels in [1, 3], "an image has 1 or 3 channels"
  result = PlaneBuilder(
    plane: initPlane(width, height, rows, channels, halvings),
    rows: rows,
    covered: (if kind == bkMask: height else: rows),
    stages: newSeq[Stage](halvings),
  )
  if kind == bkByAlpha:
    result.alpha = initPlane(width, height, rows, 1, halvings)
  for n, stage in result.stages.mpairs:
    let size = cellsOf(width, n)
    stage.top = initRow(size, channels, kind)
    stage.bottom = initRow(size, channels, kind)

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

func wholeCells(cut: Cut, width: int): int =
  ## How many cells, from the left, are made of four whole ones: their means need no weights.
  if cut.below == cut.side:
    (if cut.last == cut.side: width else: width - 1) div 2
  else:
    0

func pairAt(cut: Cut, width, x: int): CellPair =
  ## The cells of a row of `width` cells that cell `x` is made of.
  result =
    CellPair(left: 2 * x, right: min(2 * x + 1, width - 1), leftColumns: cut.side)
  if result.left == width - 1:
    result.leftColumns = cut.last
  elif result.right == width - 1:
    result.rightColumns = cut.last
  else:
    result.rightColumns = cut.side

func meanUp(a, b: byte): byte {.inline.} =
  ## The mean of two, a half rounded up. GCC knows it as one instruction for a whole register
  ## of bytes, though only when the sum is taken in 32 bits.
  byte((a.uint32 + b.uint32 + 1) shr 1)

func meanOfFour(a, b, c, d: byte): byte {.inline.} =
  ## Rounded as `mean` does, without a sum that needs more than a byte.
  let
    upper = meanUp(a, b)
    lower = meanUp(c, d)
    whole = meanUp(upper, lower)
    # The lowest bit of each of these says that a mean was rounded up.
    byUpper = a xor b
    byLower = c xor d
    byWhole = upper xor lower
    # Rounded up last and before, `whole` is 1 too high. Rounded up only last, or only the
    # two times before, it stands for a half, and is 1 too high where it is odd.
    tooHigh =
      (byWhole and (byUpper or byLower or whole)) or (byUpper and byLower and whole)
  whole - (tooHigh and 1)

func halveColours(
    cells: var openArray[byte], top, bottom: openArray[byte], count: int
) =
  ## Sets the first `count` cells of three channels to the means of four whole ones each.
  ##
  ## GCC packs no loop that reads two such cells for each that it writes. So the mean is taken
  ## at every byte of the row, with the byte of the same channel in the next cell: a loop from
  ## bytes to bytes, which it packs. Every other mean is of two cells that do not belong
  ## together, and is left out. `halveRows` has checked the lengths.
  const CellsAtOnce = 128 # So few that their means stay in the nearest cache.
  var means {.noinit.}: array[6 * CellsAtOnce, byte]
  {.push boundChecks: off, overflowChecks: off.}
  for first in countup(0, count - 1, CellsAtOnce):
    let some = min(CellsAtOnce, count - first)
    for i in 0 ..< 6 * some - 3:
      let at = 6 * first + i
      means[i] = meanOfFour(top[at], top[at + 3], bottom[at], bottom[at + 3])
    for x in 0 ..< some:
      for channel in 0 ..< 3:
        cells[3 * (first + x) + channel] = means[6 * x + channel]
  {.pop.}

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
    plain = cut.wholeCells(width)
  doAssert cells.len == cellsOf(width, 1) * channels and bottom.len == top.len
  if channels == 3 and plain >= FewestPacked:
    cells.halveColours(top, bottom, plain)
  else:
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
      pair = cut.pairAt(width, x)
      pixels = (cut.side + cut.below) * (pair.leftColumns + pair.rightColumns)
    for channel in 0 ..< channels:
      let
        l = pair.left * channels + channel
        r = pair.right * channels + channel
        above = pair.leftColumns * top[l].int + pair.rightColumns * top[r].int
        under = pair.leftColumns * bottom[l].int + pair.rightColumns * bottom[r].int
      cells[x * channels + channel] = mean(cut.side * above + cut.below * under, pixels)

func halveByAlpha(
    cells: var openArray[byte],
    top, bottom, topAlpha, bottomAlpha: openArray[byte],
    channels: static int,
    cut: Cut,
) =
  ## The same for the colours of an image with an alpha of its size: each cell counts by its
  ## pixels times its alpha. Black where the alpha of all four is 0.
  let
    width = topAlpha.len
    plain = cut.wholeCells(width)
  doAssert cells.len == cellsOf(width, 1) * channels and bottomAlpha.len == width
  doAssert top.len == width * channels and bottom.len == top.len
  {.push boundChecks: off, overflowChecks: off.}
  for x in 0 ..< plain:
    let
      a = topAlpha[2 * x].int32
      b = topAlpha[2 * x + 1].int32
      c = bottomAlpha[2 * x].int32
      d = bottomAlpha[2 * x + 1].int32
      whole = float32(max(1, a + b + c + d))
    for channel in 0 ..< channels:
      let
        at = 2 * x * channels + channel
        sum =
          top[at].int32 * a + top[at + channels].int32 * b + bottom[at].int32 * c +
          bottom[at + channels].int32 * d
        # As `mean` rounds. The sum is exact in 24 bits, and no other quotient by up to 1020
        # is so near a half that it becomes one. From 2^23 on a float32 has only whole
        # numbers, and the last sum rounds to them, a half to the even one.
        rounded = sum.float32 / whole + 8388608'f32
      cells[x * channels + channel] = byte(cast[uint32](rounded) and 255)
  {.pop.}
  for x in plain ..< width - width div 2:
    let
      pair = cut.pairAt(width, x)
      a = cut.side * pair.leftColumns * topAlpha[pair.left].int
      b = cut.side * pair.rightColumns * topAlpha[pair.right].int
      c = cut.below * pair.leftColumns * bottomAlpha[pair.left].int
      d = cut.below * pair.rightColumns * bottomAlpha[pair.right].int
    for channel in 0 ..< channels:
      let
        l = pair.left * channels + channel
        r = pair.right * channels + channel
        sum = a * top[l].int + b * top[r].int + c * bottom[l].int + d * bottom[r].int
      cells[x * channels + channel] = mean(sum, max(1, a + b + c + d))

func halvePair(
    cells: var openArray[byte],
    top, bottom, topAlpha, bottomAlpha: openArray[byte],
    channels: int,
    cut: Cut,
) =
  ## Makes a row of cells of two, by their alpha when there is one.
  template halveTo(channels: static int) =
    if topAlpha.len > 0:
      cells.halveByAlpha(top, bottom, topAlpha, bottomAlpha, channels, cut)
    else:
      cells.halveRows(top, bottom, channels, cut)

  if channels == 1:
    halveTo(1)
  else:
    halveTo(3)

func opaqueRow(cells: int): seq[byte] =
  result = newSeqUninit[byte](cells)
  for alpha in result.mitems:
    alpha = 255

template row(bytes: openArray[byte], y, size: int): untyped =
  bytes.toOpenArray(y * size, (y + 1) * size - 1)

func halve*(plane: var Plane, rows: Positive, alpha: openArray[byte] = []) =
  ## Halves a plane once more without the file it came from. The cells are, byte for byte,
  ## those that reading the image halved one more time gives. `rows` are the rows of pixels
  ## that the image has data for, as `ReducedImage.rows` says. For a mask they are all of its
  ## `fullHeight`: rows of cells that the plane lacks up to there count as opaque. `alpha`
  ## has a byte for each cell, by which colours are averaged. A plane that reading would
  ## not halve further, a single cell or one halved `MaxHalvings` times, stays as it is, and
  ## so does an empty one.
  doAssert plane.bytes.len == 0 or plane.channels in [1, 3],
    "an image has 1 or 3 channels"
  let times = plane.halvings + 1
  if plane.bytes.len > 0 and
      usableHalvings(plane.fullWidth, plane.fullHeight, times) == times:
    let
      size = plane.width * plane.channels
      width = cellsOf(plane.width, 1)
      height = cellsOf(plane.height, 1)
      opaque = opaqueRow(size)
      alphaSize = if alpha.len > 0: plane.width else: 0
    doAssert alpha.len == alphaSize * plane.height, "not the alpha of these cells"
    var cells = newSeqUninit[byte](width * plane.channels * height)
    for y in 0 ..< height:
      let
        cut = cutOf(plane.fullWidth, rows, plane.halvings, y)
        lower = min(2 * y + 1, plane.height - 1) # Not counted where there is none.
      template halveWith(bottom: openArray[byte]) =
        cells.row(y, width * plane.channels).halvePair(
          plane.bytes.row(2 * y, size),
          bottom,
          alpha.row(2 * y, alphaSize),
          alpha.row(lower, alphaSize),
          plane.channels,
          cut,
        )

      if 2 * y + 1 < plane.height:
        halveWith plane.bytes.row(lower, size)
      else:
        halveWith opaque
    plane.bytes = move(cells)
    plane.width = width
    plane.height = height
    plane.halvings = times

func halve*(image: var ReducedImage, sides: PictureSides) =
  ## Halves the cells of an image that is no stencil until they are as large as a picture
  ## that shows it with these sides allows, without the file, and so those of its soft mask.
  ## They are then what `readImage` gives for the same sides. Cells that are large enough
  ## stay as they are.
  func isFine(plane: Plane): bool =
    plane.bytes.len > 0 and plane.halvings < plane.halvingsFor(sides)

  if image.isByAlpha:
    while image.colour.isFine:
      image.colour.halve(image.rows, image.alpha.bytes)
      image.alpha.halve(image.rows)
  else:
    while image.colour.isFine:
      image.colour.halve(image.rows)
    while image.alpha.isFine:
      image.alpha.halve(image.alpha.fullHeight)

func halveInto(
    b: var PlaneBuilder, n: int, top, bottom, topAlpha, bottomAlpha: openArray[byte]
) =
  ## Halves two rows of cells that were halved `n` times. The row made of them goes to the next
  ## larger cells, where it waits for another, or, from the last stage, into the plane.
  let
    y = b.stages[n].made
    cut = cutOf(b.plane.fullWidth, b.covered, n, y)
  template halveTo(into, intoAlpha: untyped) =
    # The rows read and the row written are never the same `seq`.
    into.halvePair(top, bottom, topAlpha, bottomAlpha, b.plane.channels, cut)
    if topAlpha.len > 0:
      intoAlpha.halveRows(topAlpha, bottomAlpha, 1, cut)

  if n == b.stages.high:
    halveTo(
      b.plane.bytes.row(y, b.plane.width * b.plane.channels),
      b.alpha.bytes.row(y, b.alpha.width),
    )
  else:
    if b.stages[n + 1].held == 0:
      halveTo(b.stages[n + 1].top.cells, b.stages[n + 1].top.alpha)
    else:
      halveTo(b.stages[n + 1].bottom.cells, b.stages[n + 1].bottom.alpha)
    inc b.stages[n + 1].held
  inc b.stages[n].made

func halveOn(b: var PlaneBuilder) =
  ## Halves the rows that wait, the smallest cells first. Two rows of a size make one of the
  ## next size, and after the last row of pixels a single one does. The largest cells go
  ## into the plane.
  let isEnd = b.added == b.rows
  for n in 0 ..< b.stages.len:
    let held = b.stages[n].held
    if held == 2 or (isEnd and held == 1):
      if held == 1 and b.covered > b.rows:
        b.stages[n].bottom.cells = opaqueRow(b.stages[n].top.cells.len)
      b.halveInto(
        n,
        b.stages[n].top.cells,
        b.stages[n].bottom.cells,
        b.stages[n].top.alpha,
        b.stages[n].bottom.alpha,
      )
      b.stages[n].held = 0

func copyTo(cells: openArray[byte], bytes: var openArray[byte]) =
  doAssert cells.len == bytes.len
  if cells.len > 0:
    copyMem(addr bytes[0], addr cells[0], cells.len)

func add*(b: var PlaneBuilder, pixels: openArray[byte], alpha: openArray[byte] = []) =
  ## Adds whole rows of pixels, `channels` bytes each, below those added before. `alpha` has
  ## a byte for each of them in a builder of the kind `bkByAlpha`, and is empty in others.
  let
    width = b.plane.fullWidth
    size = width * b.plane.channels
    count = pixels.len div size
  doAssert pixels.len == count * size and count <= b.rows - b.added,
    "not the rows that the plane was made for"
  doAssert alpha.len == (if b.alpha.bytes.len > 0: count * width
  else: 0), "not the alpha of these rows"
  if b.plane.halvings == 0:
    let last = b.added + count
    pixels.copyTo b.plane.bytes.toOpenArray(b.added * size, last * size - 1)
    if alpha.len > 0:
      alpha.copyTo b.alpha.bytes.toOpenArray(b.added * width, last * width - 1)
    b.added = last
  else:
    let alphaSize = if alpha.len > 0: width else: 0
    template take(target: var Row, i: int) =
      pixels.row(i, size).copyTo target.cells
      alpha.row(i, alphaSize).copyTo target.alpha

    var i = 0
    while i < count:
      let
        waiting = b.stages[0].held
        # Two rows that are both here are halved where they lie, without a copy.
        taken = if waiting == 0 and i + 1 < count: 2 else: 1
      if taken == 2:
        b.halveInto(
          0,
          pixels.row(i, size),
          pixels.row(i + 1, size),
          alpha.row(i, alphaSize),
          alpha.row(i + 1, alphaSize),
        )
      else:
        if waiting == 0:
          b.stages[0].top.take(i)
        else:
          b.stages[0].bottom.take(i)
        inc b.stages[0].held
      inc i, taken
      inc b.added, taken
      b.halveOn()

func finish*(b: var PlaneBuilder): Plane =
  ## Hands over the plane, once every row was added.
  doAssert b.added == b.rows, "rows of the plane are missing"
  result = move(b.plane)

func finish*(b: var PlaneBuilder, alpha: var Plane): Plane =
  ## The same for the kind `bkByAlpha`, whose alpha is handed over in `alpha`.
  alpha = move(b.alpha)
  result = b.finish()
