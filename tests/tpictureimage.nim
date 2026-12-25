## Images in a page picture, from the file to the pixels. Before imagerows.nim existed every
## image was counted as skipped, and `joints` failed.
##
## Guards, each removed alone, and the block that then failed. Which pixels an image takes,
## by 1/1000 pixel at either side and by its centre, the last cell of a halved row:
## `randomPictures`; one row or column at least: `neverTooThin`, in a clip as thin:
## `thinInItsClip`, its mean: `thinBetweenTwo`; the missing rows: `fewerRows`; no area, too
## far, leaning, and by a rounding error only, not read, no such place, a stencil, blended:
## `notPainted`, which an image counted by the paint it has not fails as well; rows alike
## worked out once: `enlarged`; an image refused, not tried again, read again only when it
## has to be finer: `onceForTheFiner`, as is the finest of two places; one copy for the
## window, halved where it is held for a farther view (kept as it was, or read instead), read
## for a nearer one, left alone at one size, and after a refusal never asked finer than the
## copy that was held then: `oneCopyForTheWindow`; an error of the file:
## `refusals`, as for one that was not read; the size of a JPEG, too large or too small:
## `sizeOfTheJpeg`; an empty
## view, missing rules, no inverse: `onlyWhatShows`; a clip, and one at an angle, which is
## not worked out twice: `randomPictures`, `uprightInATurnedPage`, `oneMaskForMany`.
##
## The pixels are held against a mean worked out slowly, one cell at a time, and each tile
## against the whole picture.

import std/[assertions, math, options, os, random, sequtils, strutils]
import nimPDFio/[geometry, layerid, limits, objects, reader]
import nimPDFio/draw/[build, list]
import nimPDFio/images/dct
import nimPDFio/picture/[clipmask, coverage, imagerows, picture]
from ./fuzz/fdocpages import fileOf
from ./fuzz/freadimage import streamObject

const
  Gray8 = "/ColorSpace/DeviceGray/BitsPerComponent 8"
  Rgb8 = "/ColorSpace/DeviceRGB/BitsPerComponent 8"
  First = 2 ## The object number of the first image of a file.
  Page = Box(x0: -1e9, y0: -1e9, x1: 1e9, y1: 1e9)
  Upright: Matrix = [1.0, 0, 0, -1, 0, 0] ## One pixel a point, y downwards.

type Sample = object ## An image of a file.
  width, height, channels: int
  data: string

func file(samples: openArray[Sample], entries = ""): string =
  ## A file with the images as objects 2, 3 and so on.
  var bodies = @["<</Type/Catalog>>"]
  for s in samples:
    bodies.add streamObject((if s.channels == 1: Gray8 else: Rgb8) & entries, s.data)
  fileOf(bodies)

func source(s: Sample, index = 0): DrawImage =
  DrawImage(
    id: PdfRef(num: int32(First + index)), width: s.width.int32, height: s.height.int32
  )

func plain(value: char, width = 1, height = 1): Sample =
  Sample(width: width, height: height, channels: 1, data: repeat(value, width * height))

proc noise(random: var Rand, width, height, channels: int): Sample =
  result = Sample(width: width, height: height, channels: channels)
  for _ in 0 ..< width * height * channels:
    result.data.add char(random.rand(255))

func bounds(m: Matrix): Box =
  let xs = [m[4], m[4] + m[0], m[4] + m[2], m[4] + m[0] + m[2]]
  let ys = [m[5], m[5] + m[1], m[5] + m[3], m[5] + m[1] + m[3]]
  Box(x0: xs.min.float32, y0: ys.min.float32, x1: xs.max.float32, y1: ys.max.float32).grown(
    0.01
  )

proc place(
    b: var DrawBuilder, image: DrawImage, m: Matrix, clip = WholePage, alpha = 1.0
) =
  b.addItem(
    DrawItem(
      kind: dkImage,
      box: m.bounds,
      alpha: alpha.float32,
      clip: clip,
      paint: -1,
      data: b.addImage(ImagePlace(image: b.addSource(image), m: m)),
    )
  )

proc path(b: var DrawBuilder, points: openArray[Point]): PathId =
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.closePath()
  b.endPath()

proc flood(b: var DrawBuilder, rgb: array[3, byte], clip = WholePage, alpha = 1.0) =
  ## Fills far more than the picture through a clip.
  let all = b.path(
    [
      Point(x: -900, y: -900),
      Point(x: 900, y: -900),
      Point(x: 900, y: 900),
      Point(x: -900, y: 900),
    ]
  )
  b.addItem(
    DrawItem(
      kind: dkFill,
      data: all.int32,
      paint: b.addPaint(Paint(rgb: rgb)),
      alpha: alpha.float32,
      clip: clip,
    )
  )

func view(width, height: int, toPixels = Upright): PictureView =
  PictureView(toPixels: toPixels, width: width, height: height)

func shifted(view: PictureView, left, top, width, height: int): PictureView =
  result = view
  result.width = min(width, view.width - left)
  result.height = min(height, view.height - top)
  result.toPixels[4] -= left.float64
  result.toPixels[5] -= top.float64

proc draw(list: DrawList, images: PageImages, view: PictureView): Picture =
  list.picture(images, list.shown([]), view, 1_000_000)

proc read(list: DrawList, file: string, view: PictureView): PageImages =
  var r = openPdf(file)
  result.load(r, list, list.shown([]), view)

func alpha(p: Picture, width, x, y: int): int =
  p.rgba[4 * (y * width + x) + 3].int

func column(p: Picture, width, x: int): seq[int] =
  ## The opacity of each pixel of a column.
  for y in 0 ..< p.rgba.len div (4 * width):
    result.add p.alpha(width, x, y)

proc checkTiles(
    list: DrawList, images: PageImages, whole: Picture, view: PictureView, side: int
) =
  for top in countup(0, view.height - 1, side):
    for left in countup(0, view.width - 1, side):
      let tile = view.shifted(left, top, side, side)
      let part = list.draw(images, tile)
      for y in 0 ..< tile.height:
        let
          first = 4 * ((top + y) * view.width + left)
          row = 4 * y * tile.width
        doAssert part.rgba.toOpenArray(row, row + 4 * tile.width - 1) ==
          whole.rgba.toOpenArray(first, first + 4 * tile.width - 1),
          "a tile is its part of the whole"

# A picture worked out slowly

type Stretch = tuple[low, high: float64]

func shared(a, b: Stretch): float64 =
  max(0.0, min(a.high, b.high) - max(a.low, b.low))

func taken(side: Stretch, isOpaque: bool): seq[int] =
  ## The pixels that an image takes one way.
  for pixel in floor(side.low).int - 1 .. ceil(side.high).int + 1:
    let p = pixel.float64
    if (isOpaque and p + 1 > side.low + 0.001 and p < side.high - 0.001) or
        (not isOpaque and p + 0.5 >= side.low and p + 0.5 < side.high):
      result.add pixel

func slowMean(image: ReducedImage, x, y: Stretch, m: Matrix): array[3, float64] =
  ## The mean of the cells, each weighed by the area that it shares with a pixel. `m` puts
  ## the unit square into the picture.
  let plane = image.colour
  var area = 0.0
  func side(at, along, across: float64): Stretch =
    (min(at, along), max(at, across))

  for row in 0 ..< plane.height:
    for col in 0 ..< plane.width:
      let
        size = 1 shl plane.halvings
        u0 = col * size / plane.fullWidth
        u1 = min((col + 1) * size, plane.fullWidth) / plane.fullWidth
        v0 = 1 - row * size / plane.fullHeight
        v1 = 1 - min((row + 1) * size, image.rows) / plane.fullHeight
        ax = m[0] * u0 + m[2] * v0 + m[4]
        bx = m[0] * u1 + m[2] * v1 + m[4]
        ay = m[1] * u0 + m[3] * v0 + m[5]
        by = m[1] * u1 + m[3] * v1 + m[5]
        common =
          shared((min(ax, bx), max(ax, bx)), x) * shared((min(ay, by), max(ay, by)), y)
        at = (row * plane.width + col) * plane.channels
      if common > 0:
        area += common
        for channel in 0 .. 2:
          let value = plane.bytes[at + min(channel, plane.channels - 1)]
          result[channel] += common * value.float64
  for sum in result.mitems:
    sum /= area

# The blocks

block joints:
  # The edges of two opaque images meet at odd places, or miss each other by the rounding
  # of the numbers in a file. Nothing of the backdrop shows.
  var random = initRand(5)
  for i in 0 ..< 360:
    let
      isAcross = i mod 2 == 0
      joint =
        20 + random.rand(1.0) + (if i mod 3 == 0: random.rand(2e-3) - 1e-3
        else: 0.0)
      off =
        if i mod 4 == 0:
          random.rand(1e-4)
        else:
          0.0
      samples = [
        random.noise(1 + random.rand(60), 3, 1), random.noise(7, 1 + random.rand(60), 3)
      ]
    var b = initDrawBuilder(Page)
    for k, (low, high) in [(-3.3, joint), (joint + off, 47.7)]:
      let m: Matrix =
        if isAcross:
          [high - low, 0, 0, 50, low, -45]
        else:
          [50.0, 0, 0, high - low, -5, -high]
      b.place(samples[k].source(k), m)
    let
      list = b.finish()
      images = list.read(file(samples), view(40, 40))
      drawn = list.draw(images, view(40, 40))
    doAssert drawn.skipped[dkImage] == 0
    for at in 0 ..< 40 * 40:
      doAssert drawn.rgba[4 * at + 3] == 255, "a joint shows at " & $joint

block randomPictures:
  const
    Width = 34
    Height = 26
    Ways: array[8, array[4, float64]] = [
      # As it is, mirrored, upside down, half a turn, and the same after a quarter turn.
      [1.0, 0, 0, 1],
      [-1.0, 0, 0, 1],
      [1.0, 0, 0, -1],
      [-1.0, 0, 0, -1],
      [0.0, 1, 1, 0],
      [0.0, -1, 1, 0],
      [0.0, 1, -1, 0],
      [0.0, -1, -1, 0],
    ]
  var random = initRand(20)
  var painted = 0
  for i in 0 ..< 2000:
    let
      sample =
        random.noise(1 + random.rand(24), 1 + random.rand(24), [1, 3][random.rand(1)])
      way = Ways[random.rand(7)]
      wide = exp(random.rand(-2.0 .. 4.0))
      high = exp(random.rand(-2.0 .. 4.0))
      x = random.rand(3.0 .. 28.0) # Its middle.
      y = random.rand(-23.0 .. -3.0)
      m: Matrix = [
        way[0] * wide,
        way[1] * high,
        way[2] * wide,
        way[3] * high,
        x - (way[0] + way[2]) * wide / 2,
        y - (way[1] + way[3]) * high / 2,
      ]
      alpha =
        if random.rand(2) == 0:
          random.rand(1.0).float32.float64
        else:
          1.0
      view = view(Width, Height, [1.0, 0, 0, -1, random.rand(3.0), random.rand(3.0)])
    var b = initDrawBuilder(Page)
    let clip =
      case random.rand(2)
      of 0:
        WholePage
      of 1:
        b.addClip(
          WholePage,
          ckRect,
          Box(x0: 4.3, y0: -20.2, x1: 4.3 + random.rand(25.0), y1: -2.6),
        )
      else:
        b.addPathClip(
          WholePage,
          b.path(
            [
              Point(x: random.rand(30.0), y: 2),
              Point(x: 38, y: -random.rand(28.0)),
              Point(x: random.rand(30.0), y: -28),
              Point(x: -4, y: -random.rand(28.0)),
            ]
          ),
          false,
        )
    b.place(sample.source, m, clip, alpha)
    let
      list = b.finish()
      images = list.read(file([sample]), view)
      drawn = list.draw(images, view)
      put = view.toPixels * m
      box = put.bounds.grown(0) # Only to say where, when a check fails.
      across: Stretch =
        (min(put[4], put[4] + put[0] + put[2]), max(put[4], put[4] + put[0] + put[2]))
      down: Stretch =
        (min(put[5], put[5] + put[1] + put[3]), max(put[5], put[5] + put[1] + put[3]))
      columns = across.taken(alpha == 1)
      # The list drops an image that shares a pixel with its clip and no area.
      rows =
        if list.items[0].box.isEmpty:
          @[]
        else:
          down.taken(alpha == 1)
    doAssert drawn.skipped[dkImage] == 0
    list.checkTiles(images, drawn, view, 13)
    if columns.len > 0 and rows.len > 0:
      inc painted
      let mask = block:
        # What a fill shows through the same clip.
        let c = list.clips[clip.int]
        var b = initDrawBuilder(Page)
        let same =
          if clip == WholePage:
            WholePage
          elif c.kind == ckRect:
            b.addClip(WholePage, ckRect, c.box)
          else:
            b.addPathClip(WholePage, b.path(list.points(PathId(c.data))), false)
        b.flood([255'u8, 255, 255], same, alpha)
        b.finish().draw(PageImages(), view)
      for y in 0 ..< Height:
        for x in 0 ..< Width:
          let at = 4 * (y * Width + x)
          if x in columns and y in rows:
            let level = mask.rgba[at + 3].float64
            doAssert drawn.rgba[at + 3].float64 == level, $box & " " & $x & "," & $y
            let mean = images[sample.source.id].slowMean(
              (x.float64, x.float64 + 1), (y.float64, y.float64 + 1), put
            )
            for channel in 0 .. 2:
              let got = drawn.rgba[at + channel].float64
              doAssert abs(got - mean[channel] * level / 255) <= 1, $got & " " & $mean
          else:
            doAssert drawn.rgba[at + 3] == 0, $box & " " & $x & "," & $y
  doAssert painted > 1500, $painted

# Images that are not painted, or not whole

proc one(sample: Sample, m: Matrix, alpha = 1.0): DrawList =
  var b = initDrawBuilder(Page)
  b.place(sample.source, m, alpha = alpha)
  result = b.finish()

const Whole: Matrix = [20.0, 0, 0, 20, 0, -20] ## All of a view of 20 by 20 pixels.

block notPainted:
  # Each is counted, and what comes after it is painted.
  let
    sample = plain('\x40', 4, 4)
    good = file([sample])
    view = view(20, 20)
    turn = [14.0, 14, -14, 14, 10, -24]
  proc skipped(
      file: string,
      m: Matrix,
      source = sample.source,
      isRead = true,
      blend = bmNormal,
      clip = ckRect,
  ): int =
    var b = initDrawBuilder(Page)
    b.addItem(
      DrawItem(
        kind: dkImage,
        box: Page,
        blend: blend,
        clip: b.addClip(WholePage, clip, Page),
        paint: -1,
        data: b.addImage(ImagePlace(image: b.addSource(source), m: m)),
      )
    )
    b.flood([0'u8, 0, 255])
    let
      list = b.finish()
      images =
        if isRead:
          list.read(file, view)
        else:
          PageImages()
      drawn = list.draw(images, view)
    doAssert drawn.rgba[0 .. 3] == @[0'u8, 0, 255, 255], "the page goes on"
    result = drawn.skipped[dkImage]

  doAssert skipped(good, Whole) == 0
  doAssert skipped(good, Whole, isRead = false) == 1, "never loaded"
  var stencil = sample.source
  stencil.isStencil = true
  doAssert skipped(good, Whole, stencil) == 1, "a stencil"
  doAssert skipped(fileOf(["<</Type/Catalog>>", "null"]), Whole) == 1, "refused"
  doAssert skipped(good, Whole, blend = bmMultiply) == 1, "blended"
  doAssert skipped(good, Whole, clip = ckText) == 1, "under a clip of text"
  block noSuchPlace:
    var b = initDrawBuilder(Page)
    b.addItem(DrawItem(kind: dkImage, box: Page, paint: -1, data: 3))
    let list = b.finish()
    doAssert list.draw(list.read(good, view), view).skipped[dkImage] == 1
  doAssert skipped(good, turn) == 1, "turned by an eighth"
  doAssert skipped(good, [20.0, 0, 3, 20, 0, -20]) == 1, "skewed"
  doAssert skipped(good, [20.0, 0, 0, 1e300, 0, 0]) == 1, "endless"
  doAssert skipped(good, [1.0, 0, 0, 1, 1e12, 0]) == 1, "too far away"
  for flat in [[0.0, 0, 0, 20, 0, 0], [20.0, 0, 0, 0, 0, 0], [3.0, 3, 3, 3, 0, 0]]:
    doAssert skipped(good, flat) == 0, "without area there is nothing to miss"
  doAssert skipped(good, [20.0, 1e-9, -1e-9, 20, 0, -20]) == 0, "a rounding error"

block notANumber:
  # A list made by a builder has none, but a view can bring any.
  let image = ReducedImage(rows: 1)
  for value in [NaN, Inf, -Inf, 1e300, -1e300, 1e-300]:
    for i in 0 .. 5:
      var m: Matrix = [10.0, 0, 0, 10, 0, 0]
      m[i] = value
      for (place, toPixels) in [(m, Upright), (Upright, m)]:
        var known = image
        known.colour = Plane(
          width: 1, height: 1, channels: 1, fullWidth: 1, fullHeight: 1, bytes: @[9'u8]
        )
        let lay = known.lay(place, toPixels, 1)
        var
          painter = ImagePainter()
          rgba = newSeq[byte](4 * 25)
        if lay.stance == stUpright:
          painter.paint(known, lay, 1, rgba, 5, PixelBox(right: 5, bottom: 5))

block refusals:
  # What is wrong with an image is told, and it does not stop the others.
  let
    samples = [plain('a', 10, 10), plain('b', 10, 10), plain('c', 10, 10)]
    view = view(20, 20)
  var b = initDrawBuilder(Page)
  for i, sample in samples:
    b.place(sample.source(i), [20.0, 0, 0, 5, 0, -5 - 5 * i.float64])
  let list = b.finish()
  var
    r = openPdf(file(samples), PdfLimits(maxImageBytes: 250))
    images: PageImages
  images.load(r, list, list.shown([]), view)
  let drawn = list.draw(images, view)
  doAssert drawn.skipped[dkImage] == 1
  doAssert drawn.column(20, 3) == repeat(255, 10) & repeat(0, 10)
  doAssert images.refusal(samples[1].source(1).id) == ""
  doAssert "maxImageBytes" in images.refusal(samples[2].source(2).id)
  doAssert samples[2].source(2).id notin images
  doAssertRaises KeyError:
    discard images[samples[2].source(2).id].rows

block maskNotRead:
  let
    sample = plain('\x40')
    list = sample.one(Whole)
    images = list.read(file([sample], "/SMask 9 0 R"), view(20, 20))
    drawn = list.draw(images, view(20, 20))
  doAssert ifMask in images[sample.source.id].faults, "the caller can tell"
  doAssert drawn.skipped[dkImage] == 0
  doAssert drawn.column(20, 7) == repeat(255, 20), "painted whole"

block fewerRows:
  # Ten rows are named, and four are there. The rest is left open, whichever way it lies.
  var sample = plain('\x40', 3, 4)
  sample.height = 10
  for (m, filled) in [
    (Whole, 0 .. 7),
    ([20.0, 0, 0, -20, 0, 0].Matrix, 12 .. 19),
    ([0.0, 20, 20, 0, 0, -20].Matrix, 12 .. 19),
    ([0.0, 20, -20, 0, 20, -20].Matrix, 0 .. 7),
  ]:
    let
      list = sample.one(m)
      images = list.read(file([sample]), view(20, 20))
      drawn = list.draw(images, view(20, 20))
      isTurned = m[0] == 0
    doAssert images[sample.source.id].rows == 4
    for y in 0 ..< 20:
      for x in 0 ..< 20:
        let shows = (if isTurned: x else: y) in filled
        doAssert drawn.alpha(20, x, y) == (if shows: 255 else: 0), $m & $x & "," & $y

# Sizes

block neverTooThin:
  # Each shows in one row or column at least, with the mean of all of it, also when it lies
  # between two centres or within the 1/1000 pixel that does not count.
  for (width, height) in [(1, 1), (1, 4000), (30_000, 1), (3, 2)]:
    let sample = plain('\x40', width, height)
    for alpha in [1.0, 0.5]:
      for low in [3.2, 3.6, 3.9995, 3.99985, 4.0]:
        for size in [1e-7, 1e-4, 6e-4, 0.03, 0.3]:
          for m in [
            [size, 0, 0, 10, low, -10].Matrix,
            [0.0, 10, -size, 0, low + size, -10].Matrix,
          ]:
            let
              list = sample.one(m, alpha)
              drawn = list.draw(list.read(file([sample]), view(20, 10)), view(20, 10))
            var seen: seq[int]
            for x in 0 ..< 20:
              if drawn.alpha(20, x, 5) > 0:
                seen.add x
                doAssert abs(drawn.rgba[4 * (5 * 20 + x)].float64 - 64 * alpha) <= 1
            doAssert seen.len in 1 .. 2 and seen[0] in 3 .. 4, $seen & " " & $m
            if alpha < 1 or low + size < 3.999:
              doAssert seen.len == 1

block thinInItsClip:
  # A clip of the same size chooses its pixels by touch. A see-through image, whose middle
  # can lie in the pixel beside them, has to show in one of them.
  let sample = plain('\x40')
  for low in [3.2, 3.9995, 3.9999]:
    let m: Matrix = [9e-4, 0, 0, 10, low, -10]
    var b = initDrawBuilder(Page)
    let clip = b.addClip(
      WholePage, ckRect, Box(x0: low, y0: -10, x1: float32(low + 9e-4), y1: 0)
    )
    b.place(sample.source, m, clip, 0.5)
    let
      list = b.finish()
      drawn = list.draw(list.read(file([sample]), view(20, 10)), view(20, 10))
    doAssert drawn.rgba.anyIt(it != 0), "vanished at " & $low

block thinBetweenTwo:
  # It lies in two pixels and covers no centre. The one that shows has the mean of it all.
  let
    sample = Sample(width: 2, height: 1, channels: 1, data: "\0\xFF")
    list = sample.one([0.4, 0, 0, 10, 3.9, -10], 0.5)
    drawn = list.draw(list.read(file([sample]), view(20, 10)), view(20, 10))
  doAssert drawn.rgba[16 .. 19] == @[64'u8, 64, 64, 128]

block lastCell:
  # Five columns, halved: the third cell stands for one column and weighs as much.
  let
    sample = Sample(width: 5, height: 1, channels: 1, data: "\0\0\0\0\xFF")
    list = sample.one([1.0, 0, 0, 1, 0, -1])
    images = list.read(file([sample]), view(1, 1))
    small = sample.one([1.0, 0, 0, 0.2, 0, -1])
    halved = small.read(file([sample]), view(1, 1))
  doAssert images[sample.source.id].colour.width == 5, "one row asks for all"
  doAssert halved[sample.source.id].colour.width == 3
  doAssert small.draw(halved, view(1, 1)).rgba == @[51'u8, 51, 51, 255]

block enlarged:
  # One cell covers a tile, which costs one row. Its neighbour shows a sharp block.
  let
    sample = Sample(width: 2, height: 2, channels: 1, data: "\x10\x80\x80\x10")
    list = sample.one([2.0, 0, 0, 2, 0, -2])
    far = view(64, 64, [1e6, 0, 0, -1e6, 32 - 1e6, -3e5])
    images = list.read(file([sample]), far)
    drawn = list.draw(images, far)
  doAssert drawn.rgba[0] == 0x10 and drawn.rgba[4 * 31] == 0x10
  doAssert drawn.rgba[4 * 32] == 0x80 and drawn.rgba[4 * 63] == 0x80
  var
    painter = ImagePainter()
    rgba = newSeq[byte](4 * 64 * 64)
  let lay = images[sample.source.id].lay(list.images[0].m, far.toPixels, 1)
  painter.paint(
    images[sample.source.id], lay, 1, rgba, 64, PixelBox(right: 64, bottom: 64)
  )
  doAssert rgba == drawn.rgba
  doAssert painter.worked == 1, "rows alike are worked out once"

# What is read

block halvedForTheView:
  let sample = plain('a', 640, 320)
  for (size, halvings) in [
    (640.0, 0), (161.0, 0), (160.0, 1), (81.0, 1), (80.0, 2), (2.0, 7)
  ]:
    let
      list = sample.one([size, 0, 0, size / 2, 0, -size / 2])
      images = list.read(file([sample]), view(20, 20))
    doAssert images[sample.source.id].colour.halvings == halvings, $size

block onceForTheFiner:
  # One source at two sizes, in either order.
  let sample = plain('a', 64, 64)
  for sizes in [[2.0, 20.0], [20.0, 2.0]]:
    var b = initDrawBuilder(Page)
    for size in sizes:
      b.place(sample.source, [size, 0, 0, size, 0, -size])
    let
      list = b.finish()
      view = view(20, 20)
      closer = view(20, 20, [8.0, 0, 0, -8, 0, 0])
      id = sample.source.id
    var
      r = openPdf(file([sample]))
      other = openPdf(fileOf(["<</Type/Catalog>>"])) # Has no image to read.
      images: PageImages
    images.load(r, list, list.shown([]), view)
    doAssert images[id].colour.halvings == 0
    images = PageImages()
    let small = view(20, 20, [0.5, 0, 0, -0.5, 0, 0])
    images.load(r, list, list.shown([]), small)
    doAssert images[id].colour.halvings == 1
    images.load(other, list, list.shown([]), small)
    doAssert images.refusal(id) == "", "nothing is read again"
    images.load(other, list, list.shown([]), closer)
    doAssert images.refusal(id) != "", "a closer view needs more"
    doAssert images[id].colour.halvings == 1, "and keeps what there is"
    let refusal = images.refusal(id)
    images.load(r, list, list.shown([]), closer)
    doAssert images.refusal(id) == refusal, "refused once and for all"
    doAssert images[id].colour.halvings == 1, "it is not tried again"

block oneCopyForTheWindow:
  # Reads are counted by the reader that is given: `other` has no image, so whatever is
  # read from it is refused. What is held is counted in cells.
  var random = initRand(5)
  let
    sample = random.noise(200, 120, 3)
    id = sample.source.id
    list = sample.one([40.0, 0, 0, 24, 0, -24])
    shown = list.shown([])
    far = view(20, 20, [0.25, 0, 0, -0.25, 0, 0]) # 10 pixels wide: 20 cells a pixel.
    near = view(20, 20, [4.0, 0, 0, -4, 0, 0])
    moved = view(20, 20, [4.0, 0, 0, -4, -30, -10])
    middle = view(20, 20, [1.0, 0, 0, -1, 0, 0]) # 5 cells a pixel.
    farthest = view(20, 20, [0.1, 0, 0, -0.1, 0, 0])
  var
    r = openPdf(file([sample]))
    other = openPdf(fileOf(["<</Type/Catalog>>"]))
    alone, images: PageImages
  alone.load(r, list, shown, far)
  doAssert alone[id].colour.halvings == 3
  images.load(r, list, shown, near)
  let nearest = images
  doAssert images[id].colour.bytes.len == 200 * 120 * 3
  # Farther: nothing is read, and what is held is what a first view from there holds.
  images.load(other, list, shown, far)
  doAssert images.refusal(id) == "", "a farther view reads nothing"
  doAssert images[id] == alone[id], "halved where it is held"
  doAssert images[id].colour.bytes.len == 25 * 15 * 3
  doAssert list.draw(images, far).rgba == list.draw(alone, far).rgba
  # Nearer again: that is read.
  var probe = images
  probe.load(other, list, shown, near)
  doAssert probe.refusal(id) != "", "a nearer view reads"
  images.load(r, list, shown, near)
  doAssert images[id] == nearest[id]
  # Elsewhere at the same size: nothing.
  images.load(other, list, shown, moved)
  doAssert images.refusal(id) == "" and images[id] == nearest[id], "one size, no read"
  # A finer copy refused: the one that was held then is the finest from there on, and it
  # comes back after a view from farther away.
  images.load(r, list, shown, far)
  images.load(other, list, shown, middle)
  doAssert images.refusal(id) != "" and images[id] == alone[id]
  images.load(r, list, shown, farthest)
  doAssert images[id].colour.halvings == 4
  images.load(r, list, shown, middle)
  doAssert images[id] == alone[id], "as fine as it was held, and no finer"

block onlyWhatShows:
  let samples = [plain('a'), plain('b'), plain('c')]
  var b = initDrawBuilder(Page)
  let hidden = b.addRule(voLayer, layer = LayerId(0))
  b.place(samples[0].source(0), Whole)
  b.place(samples[1].source(1), [20.0, 0, 0, 20, 40, -20])
  b.addItem(
    DrawItem(
      kind: dkImage,
      box: Whole.bounds,
      vis: hidden,
      paint: -1,
      data: b.addImage(ImagePlace(image: b.addSource(samples[2].source(2)), m: Whole)),
    )
  )
  let list = b.finish()
  var
    r = openPdf(file(samples))
    images: PageImages
  images.load(r, list, list.shown([false]), view(20, 20))
  for i in 0 .. 2:
    doAssert (samples[i].source(i).id in images) == (i == 0), $i
  images.load(r, list, [], view(0, 20)) # An empty picture needs nothing.
  doAssertRaises ValueError:
    images.load(r, list, [], view(20, 20))
  doAssertRaises ValueError:
    images.load(r, list, list.shown([]), view(20, 20, [1.0, 1, 1, 1, 0, 0]))

block sizeOfTheJpeg:
  # The dictionary says far more pixels than the JPEG has: it is not halved for them.
  let
    data = readFile(
      currentSourcePath().parentDir / "data" / "jpeg" / "progressive_64x48.jpg"
    )
    info = jpegInfo(data.toOpenArrayByte(0, data.high))
    source = DrawImage(id: PdfRef(num: First), width: 9000, height: 9000)
    entries = "/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/DCTDecode"
  var b = initDrawBuilder(Page)
  b.place(source, Whole)
  let
    list = b.finish()
    images = list.read(
      fileOf(["<</Type/Catalog>>", streamObject(entries, data)]), view(20, 20)
    )
    plane = images[source.id].colour
  doAssert plane.fullWidth == info.width
  doAssert plane.halvings == 0 or plane.width >= 40, "blurred"
  # The dictionary says far fewer: it is halved as its own size asks, like one that says it.
  var held: array[2, PageImages]
  for i, side in [4'i32, 0]:
    var b = initDrawBuilder(Page)
    b.place(
      DrawImage(
        id: source.id,
        width: (if side > 0: side else: info.width.int32),
        height: (if side > 0: side else: info.height.int32),
      ),
      [8.0, 0, 0, 8, 0, -8],
    )
    held[i] = b.finish().read(
        fileOf(["<</Type/Catalog>>", streamObject(entries, data)]), view(20, 20)
      )
  doAssert held[1][source.id].colour.halvings == 1
  doAssert held[0][source.id].colour == held[1][source.id].colour, "not left whole"

# On the page

block inTheOrderOfTheList:
  let sample = plain('\x40')
  for isOver in [false, true]:
    var b = initDrawBuilder(Page)
    if isOver:
      b.flood([0'u8, 0, 255])
    b.place(sample.source, Whole)
    if not isOver:
      b.flood([0'u8, 0, 255])
    let
      list = b.finish()
      drawn = list.draw(list.read(file([sample]), view(20, 20)), view(20, 20))
    doAssert drawn.rgba[0] == (if isOver: 0x40'u8 else: 0'u8)

block uprightInATurnedPage:
  # The page is turned, the image back again. The clip then stands at an angle, and cuts it
  # like a fill, in tiles as in the whole.
  let
    turned: Matrix = [0.8, 0.6, -0.6, 0.8, 10, -5]
    back = turned.inverse.get
    sample = plain('\xFF', 5, 5)
    m = back * [31.0, 0, 0, 27, 2.3, 3.4].Matrix
    clip = Box(x0: 6, y0: 5, x1: 25, y1: 22)
    view = view(40, 40, turned)
  var pictures: seq[Picture]
  for isImage in [true, false]:
    var b = initDrawBuilder(Page)
    let within = b.addClip(WholePage, ckRect, clip)
    if isImage:
      b.place(sample.source, m, within)
    else:
      b.flood([255'u8, 255, 255], within)
    let list = b.finish()
    let images =
      if isImage:
        list.read(file([sample]), view)
      else:
        PageImages()
    pictures.add list.draw(images, view)
    doAssert pictures[^1].skipped == default(typeof(pictures[0].skipped))
    list.checkTiles(images, pictures[^1], view, 11)
  # The image reaches from 2.3 to 33.3 across and from 3.4 to 30.4 down.
  for y in 4 .. 29:
    for x in 3 .. 32:
      doAssert pictures[0].alpha(40, x, y) == pictures[1].alpha(40, x, y)

block oneMaskForMany:
  # The mask of a clip at an angle is worked out for its first image only.
  let
    sample = plain('\x40')
    turned = view(20, 20, [0.8, 0.6, -0.6, 0.8, 5, 5])
    m = turned.toPixels.inverse.get * [20.0, 0, 0, 20, 0, 0].Matrix
  var b = initDrawBuilder(Page)
  let clip = b.addClip(WholePage, ckRect, Box(x0: 2, y0: 2, x1: 12, y1: 9))
  b.place(sample.source, m, clip)
  let
    list = b.finish()
    images = list.read(file([sample]), turned)
    lay = images[sample.source.id].lay(m, turned.toPixels, 1)
  var
    c = initCoverage(20, 20, turned.toPixels)
    clips = initClips(c)
    painter = ImagePainter()
    rgba = newSeq[byte](4 * 400)
    steps: array[2, int]
  for i in 0 .. 1:
    doAssert clips.select(c, list, clip)
    clips.paint(c, list, painter, images[sample.source.id], lay, 1, rgba)
    steps[i] = c.steps
  doAssert steps[0] > 0 and steps[1] == steps[0]

block manyPlaces:
  # One source 5,000 times: a tile is its part of the whole, and reads the image once.
  let sample = plain('\x40', 9, 9)
  var
    b = initDrawBuilder(Page)
    random = initRand(3)
  for i in 0 ..< 5000:
    b.place(
      sample.source,
      [7.0, 0, 0, 7, random.rand(300.0), -random.rand(300.0)],
      alpha = 0.5,
    )
  let
    list = b.finish()
    whole = view(300, 300)
    images = list.read(file([sample]), whole)
    tile = whole.shifted(100, 100, 32, 32)
    drawn = list.draw(images, whole)
    part = list.draw(images, tile)
  for y in 0 ..< 32:
    let first = 4 * ((100 + y) * 300 + 100)
    doAssert part.rgba[4 * 32 * y ..< 4 * 32 * (y + 1)] ==
      drawn.rgba[first ..< first + 4 * 32]
  # An image beside the picture is not worked out.
  var
    painter = ImagePainter()
    rgba = newSeq[byte](4 * 32 * 32)
  for place in list.images:
    let lay = images[sample.source.id].lay(place.m, tile.toPixels, 0.5)
    painter.paint(
      images[sample.source.id], lay, 0.5, rgba, 32, PixelBox(right: 32, bottom: 32)
    )
  doAssert rgba == part.rgba
  doAssert painter.worked in 1 .. 1000, $painter.worked

when compileOption("threads"):
  block twoThreads:
    # Both draw from one list and one set of images.
    type Job = object
      list: ptr DrawList
      images: ptr PageImages
      drawn: Picture

    proc work(job: ptr Job) {.thread.} =
      for _ in 0 ..< 20:
        job.drawn = job.list[].draw(job.images[], view(60, 60))

    var random = initRand(8)
    let samples = [random.noise(300, 200, 3), random.noise(20, 30, 1)]
    var b = initDrawBuilder(Page)
    b.place(samples[0].source(0), [50.0, 0, 0, 40, 3, -50])
    b.place(samples[1].source(1), [30.0, 0, 0, 40, 20.5, -44.2], alpha = 0.4)
    var
      list = b.finish()
      images = list.read(file(samples), view(60, 60))
      jobs: array[2, Job]
      threads: array[2, Thread[ptr Job]]
    for i, job in jobs.mpairs:
      job = Job(list: addr list, images: addr images)
      createThread(threads[i], work, addr job)
    joinThreads(threads)
    for job in jobs:
      doAssert job.drawn == list.draw(images, view(60, 60))
