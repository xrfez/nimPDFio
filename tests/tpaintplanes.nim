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
## `wrongRows`.

import std/[assertions, random]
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
