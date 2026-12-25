## Checks the halving of an image against means worked out slowly, one cell at a time. Before
## the module existed, importing it failed.
##
## Changed alone, and the block that then failed: means cut down instead of rounded: `means`;
## a half rounded up instead of to the even number: `means`; the last cells taken as
## whole, in the columns or in the rows: `means`; a plane halved without the weights of its
## last cells, or one row too few: `halvedAgain`; the end at a single cell: `howOften`, and for
## a plane held: `halvedAgain`; the end at
## `MaxHalvings`: `howOften` (and `brightest`, whose sums then pass 16 bits); memory for all
## rows: `rowsThatAreThere`; the check of the rows added: `wrongRows`; the check at the end:
## `wrongRows`. With a soft mask: the colours counted without their alpha, a half rounded up,
## the alpha halved before the colours, in steps or while rows arrive: `byAlpha`; the last
## cells taken as whole: `byAlpha`; missing rows of a mask left out instead of opaque, in a
## plane that is held or while its rows arrive: `rowsOfAMask`; the check of its rows:
## `wrongRows`; both planes of one size halved apart, or a mask of another size not halved:
## `imageWithItsMask`. In the loop for three channels, by `means`, and by the block named here
## when that one is left out: a mean of four that is not lowered where it was rounded up
## twice, or once before the last: `packedRows` and `everyMean`; the byte of another channel
## taken, the last cell of a row left out, or the first cells written again for the next
## ones: `packedRows`. Two rows taken at once though one waits, or though only one is left:
## `means`. The check of the channels, in the builder or for a plane held: `wrongChannels`.

import std/[assertions, random, sequtils]
import nimPDFio/paint/planes
from ./fuzz/freadimage import slowMeans

proc halved(
    pixels: openArray[byte],
    width, height, channels, halvings: int,
    pieces: openArray[int],
): Plane =
  ## The plane of the rows in `pixels`, given in pieces of so many rows, over and over.
  let rows = pixels.len div (width * channels)
  var
    builder = initPlaneBuilder(width, height, rows, channels, halvings)
    at, i = 0
  while at < rows:
    let next = min(rows, at + pieces[i mod pieces.len])
    builder.add pixels.toOpenArray(at * width * channels, next * width * channels - 1)
    at = next
    inc i
  result = builder.finish()

block means:
  var random = initRand(7)
  for (width, height) in [
    (1, 1), (2, 2), (5, 3), (7, 5), (64, 64), (257, 300), (300, 257), (1, 700), (513, 1)
  ]:
    for channels in [1, 3]:
      var pixels = newSeq[byte](width * height * channels)
      for value in pixels.mitems:
        value = byte(random.rand(255))
      for halvings in 0 .. MaxHalvings:
        for pieces in [@[height], @[1], @[3, 1, 7]]:
          let plane = pixels.halved(width, height, channels, halvings, pieces)
          doAssert plane.bytes == pixels.slowMeans(width, channels, halvings),
            $width & " x " & $height & " halved " & $halvings & " times"
          doAssert plane.width == cellsOf(width, halvings)
          doAssert plane.height == cellsOf(height, halvings)
          doAssert (plane.fullWidth, plane.fullHeight) == (width, height)
          doAssert (plane.channels, plane.halvings) == (channels, halvings)

block knownMeans:
  # The third cell covers one column only and is its mean, not that of two.
  let plane = [byte 0, 10, 20, 31, 200, 0, 10, 20, 31, 100].halved(5, 2, 1, 1, [2])
  doAssert plane.bytes == @[byte 5, 26, 150] and plane.width == 3

block halfToEven:
  # 2.5 and 3.5: rounded up each time, an image would get lighter with every halving.
  doAssert [byte 1, 2, 3, 4].halved(2, 2, 1, 1, [2]).bytes == @[byte 2]
  doAssert [byte 2, 3, 4, 5].halved(2, 2, 1, 1, [2]).bytes == @[byte 4]

block halvedAgain:
  # A plane halved once more is the image read halved one more time, also where its last
  # cells are cut or rows of data are missing.
  var random = initRand(11)
  for (width, height, rows) in [
    (1, 1, 1),
    (2, 2, 2),
    (5, 3, 3),
    (7, 7, 7),
    (64, 64, 64),
    (257, 300, 300),
    (13, 300, 77),
    (1, 700, 700),
    (513, 1, 1),
    (100, 100, 1),
    (6, 9, 5),
  ]:
    for channels in [1, 3]:
      var pixels = newSeq[byte](width * rows * channels)
      for value in pixels.mitems:
        value = byte(random.rand(255))
      for halvings in 0 ..< MaxHalvings:
        let
          times = usableHalvings(width, height, halvings)
          again = usableHalvings(width, height, times + 1)
        var
          a = initPlaneBuilder(width, height, rows, channels, times)
          b = initPlaneBuilder(width, height, rows, channels, again)
        a.add pixels
        b.add pixels
        var plane = a.finish()
        plane.halve(rows)
        doAssert plane == b.finish(),
          $width & " x " & $height & ", rows " & $rows & ", halved " & $times & " times"
  var none = Plane()
  none.halve(1)
  doAssert none == Plane()

block brightest:
  # 256 rows of 255 are the most that a sum has to hold.
  var white = newSeq[byte](256 * 256)
  for value in white.mitems:
    value = 255
  doAssert white.halved(256, 256, 1, 8, [256]).bytes == @[byte 255]

func plainHalf(pixels: openArray[byte], width, channels: int): seq[byte] =
  ## A row of cells from one row of pixels, or from two, one cell at a time.
  let rows = pixels.len div (width * channels)
  for left in countup(0, width - 1, 2):
    for channel in 0 ..< channels:
      var sum, count = 0
      for y in 0 ..< rows:
        for x in left .. min(left + 1, width - 1):
          sum += pixels[(y * width + x) * channels + channel].int
          inc count
      let twice = 2 * (sum mod count)
      result.add byte(
        sum div count +
          ord(twice > count or (twice == count and sum div count mod 2 == 1))
      )

proc checkHalf(pixels: openArray[byte], width, channels: int) =
  ## Halves one row of pixels or two, of an image of two, as they come in and when they are held.
  let
    rows = pixels.len div (width * channels)
    wanted = pixels.plainHalf(width, channels)
    name = $width & " wide, rows " & $rows & ", channels " & $channels
  var
    coming = initPlaneBuilder(width, 2, rows, channels, 1)
    held = initPlaneBuilder(width, 2, rows, channels, 0)
  coming.add pixels
  held.add pixels
  var plane = held.finish()
  plane.halve(rows)
  doAssert coming.finish().bytes == wanted, name & ", coming in"
  doAssert plane.bytes == wanted, name & ", held"

block packedRows:
  # Three channels are halved by a loop of their own from a width of 48 on, 256 pixels at a
  # time.
  var random = initRand(48)
  for i in 0 ..< 20_000:
    let
      width = 1 + i mod 70
      channels = [1, 3][random.rand(1)]
      rows = 1 + ord(random.rand(4) > 0)
    var pixels = newSeq[byte](width * rows * channels)
    let most = [255, 3][random.rand(1)] # Close values make more halves.
    for value in pixels.mitems:
      value = byte(random.rand(most))
    pixels.checkHalf(width, channels)
  for width in [255, 256, 257, 258, 511, 512, 514, 5000, 5001]:
    for channels in [1, 3]:
      for rows in [1, 2]:
        var pixels = newSeq[byte](width * rows * channels)
        for value in pixels.mitems:
          value = byte(random.rand(255))
        pixels.checkHalf(width, channels)

block everyMean:
  # Four bytes of 0 to 15 each, in every order, meet every way of rounding.
  const Width = 2 * 16 * 16 * 16 * 16
  for channels in [1, 3]:
    var pixels = newSeq[byte](2 * Width * channels)
    for x in 0 ..< Width div 2:
      for channel in 0 ..< channels:
        let at = 2 * x * channels + channel
        pixels[at] = byte(x and 15)
        pixels[at + channels] = byte(x shr 4 and 15)
        pixels[at + Width * channels] = byte(x shr 8 and 15)
        pixels[at + (Width + 1) * channels] = byte(x shr 12)
    pixels.checkHalf(Width, channels)

block wrongChannels:
  # Six cells of 2 or 4 bytes are as long as a row of three channels: without the checks they
  # gave wrong bytes, and nothing else failed.
  for channels in [2, 4]:
    doAssertRaises AssertionDefect:
      discard initPlaneBuilder(6, 2, 2, channels, 1)
    var plane = Plane(
      width: 6,
      height: 2,
      channels: channels,
      fullWidth: 6,
      fullHeight: 2,
      bytes: newSeq[byte](12 * channels),
    )
    doAssertRaises AssertionDefect:
      plane.halve(2)

block rowsThatAreThere:
  let plane = newSeq[byte](30_000 * 3).halved(10_000, 30_000, 3, 1, [1])
  doAssert plane.height == 2 and plane.bytes.len == 5_000 * 2 * 3
  doAssert plane.fullHeight == 30_000

block howOften:
  for (width, height, asked, wanted) in [
    (1, 1, 5, 0),
    (1, 4000, 8, 8),
    (2, 1, 8, 1),
    (3, 2, 8, 2),
    (4, 4, 8, 2),
    (5, 4, 8, 3),
    (1000, 1000, 0, 0),
    (1000, 1000, 3, 3),
    (100_000, 100_000, 1000, MaxHalvings),
  ]:
    doAssert usableHalvings(width, height, asked) == wanted,
      $width & " x " & $height & " asked " & $asked & " times"

block wrongRows:
  var builder = initPlaneBuilder(2, 4, 2, 1, 1)
  doAssertRaises AssertionDefect: # Half a row.
    builder.add [byte 1]
  builder.add [byte 1, 2]
  doAssertRaises AssertionDefect: # A row is missing.
    discard builder.finish()
  doAssertRaises AssertionDefect: # A row too many.
    builder.add [byte 1, 2, 3, 4]
  builder.add [byte 3, 4]
  doAssert builder.finish().bytes == @[byte 2]
  var masked = initPlaneBuilder(2, 1, 1, 3, 0, bkByAlpha)
  doAssertRaises AssertionDefect: # Without the alpha of its pixels.
    masked.add newSeq[byte](6)
  var alone = initPlaneBuilder(2, 1, 1, 3, 0)
  doAssertRaises AssertionDefect: # With an alpha that nobody asked for.
    alone.add(newSeq[byte](6), [byte 1, 2])
  var held = [byte 1, 2, 3, 4].halved(2, 2, 1, 0, [2])
  doAssertRaises AssertionDefect: # An alpha of another plane.
    held.halve(2, [byte 1, 2, 3])

# With a soft mask

proc noise(random: var Rand, count, kind: int): seq[byte] =
  ## Any bytes, 0 and 255 alone, or nearly nothing.
  result = newSeq[byte](count)
  for value in result.mitems:
    value =
      case kind
      of 0:
        byte(random.rand(255))
      of 1:
        byte(255 * random.rand(1))
      else:
        byte(random.rand(2))

proc masked(
    pixels, alpha: openArray[byte], width, height, channels, halvings, piece: int
): ReducedImage =
  let rows = alpha.len div width
  var builder = initPlaneBuilder(width, height, rows, channels, halvings, bkByAlpha)
  for top in countup(0, rows - 1, piece):
    let stop = min(rows, top + piece) * width
    builder.add(
      pixels.toOpenArray(top * width * channels, stop * channels - 1),
      alpha.toOpenArray(top * width, stop - 1),
    )
  result = ReducedImage(rows: rows)
  result.colour = builder.finish(result.alpha)

block byAlpha:
  # Of 500 random images with masks: the cells are the means worked out slowly, and halved
  # in steps, by any number of times each, they are those halved at once.
  var random = initRand(500)
  for i in 0 ..< 500:
    let
      width = 1 + random.rand(40)
      height = 1 + random.rand(40)
      rows = 1 + random.rand(height - 1)
      channels = [1, 3][random.rand(1)]
      pixels = random.noise(width * rows * channels, random.rand(1))
      alpha = random.noise(width * rows, random.rand(2))
      most = usableHalvings(width, height, MaxHalvings)
      name = $width & " x " & $height & ", rows " & $rows
    var held = masked(pixels, alpha, width, height, channels, 0, rows)
    doAssert held.colour.bytes == pixels and held.alpha.bytes == alpha
    var times = 0
    while times < most:
      times = min(most, times + 1 + random.rand(2))
      let atOnce =
        masked(pixels, alpha, width, height, channels, times, 1 + random.rand(6))
      doAssert atOnce.colour.bytes == pixels.slowMeans(alpha, width, channels, times),
        name & ", halved " & $times & " times"
      doAssert atOnce.alpha.bytes == alpha.slowMeans(width, 1, times)
      held.halve(sidesFor(width, height, times))
      doAssert held == atOnce, name & ", in steps to " & $times

block nearTheExactMean:
  # What shows is a colour times its alpha. Rounded at each step, it is never 2 off the mean
  # of the pixels at once: in 4.8 million cells of noise, masks of 0 and 255, faint ones and
  # discs the most was 1.4. The colour by itself can be anything where hardly any shows.
  var random = initRand(12)
  for kind in 0 .. 2:
    for i in 0 ..< 20:
      let
        (width, height) = (1 + random.rand(70), 1 + random.rand(70))
        pixels = random.noise(width * height, 1)
        alpha = random.noise(width * height, kind)
        times = usableHalvings(width, height, 1 + random.rand(7))
        cells = masked(pixels, alpha, width, height, 1, times, height)
        side = 1 shl times
      for y in 0 ..< cells.colour.height:
        for x in 0 ..< cells.colour.width:
          var sum, count = 0
          for v in y * side ..< min(height, (y + 1) * side):
            for u in x * side ..< min(width, (x + 1) * side):
              sum += pixels[v * width + u].int * alpha[v * width + u].int
              inc count
          let
            at = y * cells.colour.width + x
            shown = cells.colour.bytes[at].int * cells.alpha.bytes[at].int
          doAssert abs(shown / 255 - sum / count / 255) < 2

block hiddenColours:
  # White beside black that does not show stays white. Where nothing shows it is black.
  let edge = masked([byte 255, 0, 255, 0], [byte 255, 0, 255, 0], 2, 2, 1, 1, 2)
  doAssert edge.colour.bytes == @[byte 255] and edge.alpha.bytes == @[byte 128]
  let none = masked([byte 255, 9, 255, 7], [byte 0, 0, 0, 0], 2, 2, 1, 1, 2)
  doAssert none.colour.bytes == @[byte 0] and none.alpha.bytes == @[byte 0]

block rowsOfAMask:
  # The rows that a mask lacks are opaque: its cells are the upper ones of a mask that has
  # those rows and holds 255 there. They are not held.
  var random = initRand(31)
  for i in 0 ..< 200:
    let
      width = 1 + random.rand(30)
      height = 1 + random.rand(60)
      rows = 1 + random.rand(height - 1)
      there = random.noise(width * rows, random.rand(2))
      whole = there & repeat(255'u8, width * (height - rows))
      most = usableHalvings(width, height, MaxHalvings)
    var held = initPlaneBuilder(width, height, rows, 1, 0, bkMask)
    held.add there
    var steps = held.finish()
    for times in 0 .. most:
      var builder = initPlaneBuilder(width, height, rows, 1, times, bkMask)
      builder.add there
      let
        mask = builder.finish()
        all = whole.slowMeans(width, 1, times)
      doAssert mask.bytes.len == mask.width * cellsOf(rows, times)
      doAssert mask.bytes == all[0 ..< mask.bytes.len],
        $width & " x " & $height & ", rows " & $rows & ", halved " & $times
      doAssert all[mask.bytes.len .. ^1].allIt(it == 255)
      doAssert steps == mask, "in steps"
      steps.halve(height)

block imageWithItsMask:
  # A mask of another size is halved by its own size, whatever becomes of the colours.
  func plane(width, height: int): Plane =
    Plane(
      width: width,
      height: height,
      channels: 1,
      fullWidth: width,
      fullHeight: height,
      bytes: newSeq[byte](width * height),
    )

  for (size, colour, alpha) in [
    # Pixels of the picture, and how often each is halved for them.
    (100.0, 0, 0),
    (32.0, 0, 1),
    (8.0, 0, 3),
    (4.0, 1, 4),
    (0.1, 4, 7),
  ]:
    var image = ReducedImage(colour: plane(16, 16), alpha: plane(128, 128), rows: 16)
    doAssert not image.isByAlpha
    image.halve(PictureSides(across: size, down: size))
    doAssert (image.colour.halvings, image.alpha.halvings) == (colour, alpha), $size
  var same = ReducedImage(colour: plane(16, 16), alpha: plane(16, 16), rows: 16)
  doAssert same.isByAlpha
  same.halve(PictureSides(across: 2, down: 2))
  doAssert (same.colour.halvings, same.alpha.halvings) == (2, 2)
