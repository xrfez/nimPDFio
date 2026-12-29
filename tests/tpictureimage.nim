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
## A `load` that reads nothing copies no held image, by the allocations it makes: the loop
## of `forgetStrangers` copied each held image, as `loadCopiesNothing` counts it.
## Images by their place in the list, each removed alone: what was held for another list
## let go by `load`, and only that: `byPlaceInTheList`, `refusedByPlace`, `walks`; not painted
## by `picture` without a `load`: `byPlaceInTheList`; a place that the list does not have:
## `byPlaceInTheList`.
##
## With a soft mask. The pixels by their centre, the colours not counted by their alpha, a
## mask of another size laid by the image's size, or not cut to the rows of the image, its
## missing rows, upright and turned, a clip and an opacity: `randomMasks`; a weight or a
## rounding other than without a mask, the pixels that show: `nothingOrAll`; hidden black in
## an edge: `noDarkRim`; rows of the mask taken for alike because those of the image are:
## `fineMaskOverOnePixel`; a mask that is not as fine as the view needs, or is not halved
## with it: `maskSizedForTheWindow`.
## The rows that a mask lacks, one cell for all of them: weighed one by one under a pixel, or
## a pixel below the data put at a cell of its own: `rowsThatAMaskLacks`.
##
## With a colour key. Colours not averaged by what it leaves of them, an alpha that is not
## halved with them: `randomKeys`; hidden ground in an edge: `noRimOfAKey`.
##
## Fax and JBIG2 data was refused before it was read, and `faxOnAPage` and `jbig2OnAPage`
## failed.
##
## The pixels are held against a mean worked out slowly, one cell at a time, and each tile
## against the whole picture.

import std/[assertions, importutils, math, options, os, random, sequtils, strutils]
import nimPDFio/[geometry, layerid, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
import nimPDFio/images/[ccitt, dct]
import nimPDFio/picture/[blending, clipmask, coverage, imagerows, picture]
import ./[faxencoder, timagejbig2text]
from ./timagejbig2generic import blank, info
from ./timagejbig2symbols import Letter, dictionary, segment
from ./fuzz/fdocpages import fileOf
from ./fuzz/freadimage import slowMeans, streamObject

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

proc passingFor(file: string, r: PdfReader): PdfReader =
  ## A reader of another file that `load` takes for `r`: what it shows of an image that
  ## this file lacks was held, not read. Given a reader of its own, `load` starts over.
  privateAccess(PdfReader)
  result = openPdf(file)
  result.opening = r.opening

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
            let mean = images[0].slowMean(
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
  doAssert skipped(good, Whole, stencil) == 1, "a stencil without a colour"
  doAssert skipped(fileOf(["<</Type/Catalog>>", "null"]), Whole) == 1, "refused"
  doAssert skipped(good, Whole, blend = bmMultiply) == 0, "blended"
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
          mixer = Mixer()
          rgba = newSeq[byte](4 * 25)
        if lay.stance == stUpright:
          painter.paint(
            known,
            lay,
            1,
            rgba,
            mixer,
            PixelBox(right: 5, bottom: 5),
            PixelBox(right: 5, bottom: 5),
          )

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
  doAssert images.refusal(1) == ""
  doAssert "maxImageBytes" in images.refusal(2)
  doAssert 2 notin images
  doAssertRaises KeyError:
    discard images[2].rows

block maskNotRead:
  let
    sample = plain('\x40')
    list = sample.one(Whole)
  for entry in ["/SMask 9 0 R", "/Mask 9 0 R"]:
    let
      images = list.read(file([sample], entry), view(20, 20))
      drawn = list.draw(images, view(20, 20))
    doAssert images[0].faults == {ifMask}, "the caller can tell"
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
    doAssert images[0].rows == 4
    for y in 0 ..< 20:
      for x in 0 ..< 20:
        let shows = (if isTurned: x else: y) in filled
        doAssert drawn.alpha(20, x, y) == (if shows: 255 else: 0), $m & $x & "," & $y

# Soft masks

func masked(image, mask: Sample, entries = ""): string =
  ## A file with the image as object 2 and its soft mask as object 3.
  fileOf(
    [
      "<</Type/Catalog>>",
      streamObject(
        (if image.channels == 1: Gray8 else: Rgb8) & "/SMask 3 0 R", image.data
      ),
      streamObject(
        "/Width " & $mask.width & "/Height " & $mask.height & Gray8 & entries, mask.data
      ),
    ]
  )

type Shares = array[4, float64] ## Of red, green and blue times the opacity, and of that.

func putAt(m: Matrix, u, v: float64): tuple[x, y: float64] =
  ## As `apply`, which rounds to a `float32`.
  (m[0] * u + m[2] * v + m[4], m[1] * u + m[3] * v + m[5])

func slowShares(image: ReducedImage, x, y: Stretch, m: Matrix): Shares =
  ## What a pixel shows: the means of the cells, each weighed by the area that it shares with
  ## the pixel and the rows of the image that are there.
  let cut = 1 - image.rows / image.colour.fullHeight # Where they end in the unit square.

  func area(plane: Plane, col, row: int): float64 =
    let
      size = 1 shl plane.halvings
      u0 = col * size / plane.fullWidth
      u1 = min((col + 1) * size, plane.fullWidth) / plane.fullWidth
      v0 = 1 - row * size / plane.fullHeight
      v1 = max(cut, 1 - min((row + 1) * size, plane.fullHeight) / plane.fullHeight)
      a = m.putAt(u0, v0)
      b = m.putAt(u1, v1)
    if v1 < v0:
      result =
        shared((min(a.x, b.x), max(a.x, b.x)), x) *
        shared((min(a.y, b.y), max(a.y, b.y)), y)

  func alpha(col, row: int): float64 =
    ## A mask is opaque where it has no rows.
    let mask = image.alpha
    if row < mask.height:
      mask.bytes[row * mask.width + col].float64
    else:
      255.0

  var colours, opacity: float64
  let plane = image.colour
  for row in 0 ..< plane.height:
    for col in 0 ..< plane.width:
      let
        shared = plane.area(col, row)
        weight =
          if image.isByAlpha:
            shared * alpha(col, row) / 255
          else:
            shared
      colours += shared
      for channel in 0 .. 2:
        let at = (row * plane.width + col) * plane.channels
        result[channel] +=
          weight * plane.bytes[at + min(channel, plane.channels - 1)].float64
  for channel in 0 .. 2:
    result[channel] /= colours
  for row in 0 ..< cellsOf(image.alpha.fullHeight, image.alpha.halvings):
    for col in 0 ..< image.alpha.width:
      let shared = image.alpha.area(col, row)
      opacity += shared
      result[3] += shared * alpha(col, row)
  result[3] /= opacity
  if not image.isByAlpha:
    for channel in 0 .. 2:
      result[channel] *= result[3] / 255

proc maskOf(random: var Rand, image: Sample, rows: int): Sample =
  ## Of the size of the image, one pixel or any size, its opacities any or 0 and 255 alone.
  result = Sample(width: image.width, height: image.height, channels: 1)
  case random.rand(4)
  of 0:
    (result.width, result.height) = (1, 1)
  of 1, 2:
    (result.width, result.height) = (1 + random.rand(60), 1 + random.rand(60))
  else:
    discard
  let isSharp = random.rand(1) == 0
  for _ in 0 ..< result.width * max(1, result.height * rows div 4):
    result.data.add char(
      if isSharp:
        255 * random.rand(1)
      else:
        random.rand(255)
    )

block randomMasks:
  # As `randomPictures`, 1,000 of them: each byte within 1 of the mean worked out slowly, and
  # each tile equal to its part. Of some images and masks the last rows are missing.
  const
    Width = 30
    Height = 22
    Ways: array[6, array[4, float64]] = [
      [1.0, 0, 0, 1],
      [-1.0, 0, 0, 1],
      [1.0, 0, 0, -1],
      [0.0, 1, 1, 0],
      [0.0, -1, 1, 0],
      [0.0, 1, -1, 0],
    ]
  var random = initRand(41)
  var seen, together, alone = 0
  for i in 0 ..< 1000:
    var sample =
      random.noise(1 + random.rand(24), 1 + random.rand(24), [1, 3][random.rand(1)])
    let mask = random.maskOf(sample, 2 + random.rand(2))
    if random.rand(3) == 0:
      let rows = 1 + random.rand(sample.height - 1)
      sample.data.setLen(rows * sample.width * sample.channels)
    let
      way = Ways[random.rand(Ways.high)]
      wide = exp(random.rand(-1.0 .. 3.8))
      high = exp(random.rand(-1.0 .. 3.8))
      x = random.rand(3.0 .. 26.0)
      y = random.rand(-20.0 .. -2.0)
      m: Matrix = [
        way[0] * wide,
        way[1] * high,
        way[2] * wide,
        way[3] * high,
        x - (way[0] + way[2]) * wide / 2,
        y - (way[1] + way[3]) * high / 2,
      ]
      alpha =
        if i mod 3 == 0:
          random.rand(1.0).float32.float64
        else:
          1.0
      view = view(Width, Height, [1.0, 0, 0, -1, random.rand(3.0), random.rand(3.0)])
      clip = Box(x0: 4, y0: -20, x1: 21, y1: -3)
      isClipped = i mod 4 == 0
    var b = initDrawBuilder(Page)
    b.place(
      sample.source,
      m,
      (if isClipped: b.addClip(WholePage, ckRect, clip) else: WholePage),
      alpha,
    )
    let
      list = b.finish()
      images = list.read(sample.masked(mask), view)
      drawn = list.draw(images, view)
    doAssert drawn.skipped[dkImage] == 0
    if 0 notin images: # Beside its clip.
      doAssert drawn.rgba.allIt(it == 0)
    else:
      let
        image = images[0]
        put = view.toPixels * m
        # Down to where its data ends, which is another end of the box for each way.
        ends = put.putAt(0, 1 - image.rows / image.colour.fullHeight)
        starts = put.putAt(1, 1)
        columns = (min(ends.x, starts.x), max(ends.x, starts.x)).Stretch.taken(false)
        rows = (min(ends.y, starts.y), max(ends.y, starts.y)).Stretch.taken(false)
        cut = view.toPixels
      if image.isByAlpha:
        inc together
      else:
        inc alone
      doAssert image.alpha.bytes.len > 0
      list.checkTiles(images, drawn, view, 9)
      let level = byte(int(alpha * 255 + 0.5)).float64 / 255
      for y in 0 ..< Height:
        for x in 0 ..< Width:
          let
            at = 4 * (y * Width + x)
            inClip =
              not isClipped or (
                x.float64 + 1 > 4 + cut[4] + 0.001 and x.float64 < 21 + cut[4] - 0.001 and
                y.float64 + 1 > 3 + cut[5] + 0.001 and y.float64 < 20 + cut[5] - 0.001
              )
            name = $i & ": " & $x & "," & $y & " of " & $put
          if columns.len > 0 and rows.len > 0:
            if x in columns and y in rows and inClip:
              inc seen
              let shares = image.slowShares(
                (x.float64, x.float64 + 1), (y.float64, y.float64 + 1), put
              )
              for channel in 0 .. 3:
                let got = drawn.rgba[at + channel].float64
                doAssert abs(got - shares[channel] * level) <= 1.01,
                  name & ": " & $got & ", not " & $(shares[channel] * level)
            else:
              doAssert drawn.rgba[at + 3] == 0, name
  doAssert seen > 40_000 and together > 300 and alone > 300, $(seen, together, alone)

block nothingOrAll:
  # A mask of 0 leaves nothing. One of 255 gives the bytes of the image without a mask,
  # where that takes the same pixels: with an opacity, or with edges between pixels.
  var random = initRand(17)
  for i in 0 ..< 60:
    let
      sample = random.noise(1 + random.rand(40), 1 + random.rand(40), [1, 3][i mod 2])
      size = [sample.width, 1, 90][i mod 3]
      height = [sample.height, 1, 70][i mod 3]
      m: Matrix =
        if i mod 5 == 0:
          [0.0, 17, 14, 0, 2, -19]
        else:
          [17.0, 0, 0, 14, 2, -19]
      alpha = [1.0, 0.3, 0.77][random.rand(2)]
      list = sample.one(m, alpha)
      view = view(20, 20)
      bare = list.draw(list.read(file([sample]), view), view)
    for (value, rows) in [('\0', height), ('\xFF', height), ('\xFF', 1)]:
      let
        mask = plain(value, size, rows)
        named = Sample(width: size, height: height, channels: 1, data: mask.data)
        drawn = list.draw(list.read(sample.masked(named), view), view)
      if value == '\0':
        doAssert drawn.rgba.allIt(it == 0)
      else:
        doAssert drawn == bare, $i
  # The edge rule is another one: a see-through image takes the pixels whose centre it
  # covers, an opaque one all that it touches.
  let
    dot = plain('\x40')
    list = dot.one([3.0, 0, 0, 3, 4.4, -10])
    view = view(12, 12)
    drawn = list.draw(list.read(dot.masked(plain('\xFF')), view), view)
    bare = list.draw(list.read(file([dot]), view), view)
  for x in 0 ..< 12:
    doAssert drawn.alpha(12, x, 8) == (if x in 4 .. 6: 255 else: 0), $x
    doAssert bare.alpha(12, x, 8) == (if x in 4 .. 7: 255 else: 0), $x

func disc(side: int, inside, outside: char): Sample =
  result = Sample(width: side, height: side, channels: 1)
  for y in 0 ..< side:
    for x in 0 ..< side:
      let
        dx = 2 * x + 1 - side
        dy = 2 * y + 1 - side
      result.data.add(if dx * dx + dy * dy < (side - 4) ^ 2: inside else: outside)

block noDarkRim:
  # A white disc in a black square, the disc as its mask, over white: reduced 1 to 40 times
  # nothing of the black shows, as nothing of it is seen in the file.
  const Side = 120
  let
    sample = disc(Side, '\xFF', '\0')
    file = sample.masked(sample)
  for reduced in 1 .. 40:
    let size = Side / reduced
    var b = initDrawBuilder(Page)
    b.flood([255'u8, 255, 255])
    b.place(sample.source, [size, 0, 0, size, 0.3, -size - 0.4])
    let
      list = b.finish()
      view = view(122, 122)
      drawn = list.draw(list.read(file, view), view)
    doAssert drawn.rgba.allIt(it == 255), "a rim, reduced " & $reduced & " times"
    # And it is there: over nothing its middle shows.
    let alone = sample.one([size, 0, 0, size, 0.3, -size - 0.4])
    let middle = int(size / 2)
    doAssert alone.draw(alone.read(file, view), view).alpha(122, middle, middle) > 200

# Colour keys

func packed(samples: openArray[int], perRow, bits: int): string =
  ## Rows of samples, each filled up to a whole byte.
  result = ""
  for first in countup(0, samples.high, perRow):
    var written = 0
    for i in first ..< first + perRow:
      for bit in countdown(bits - 1, 0):
        if written mod 8 == 0:
          result.add '\0'
        let value =
          result[^1].int or ((samples[i] shr bit and 1) shl (7 - written mod 8))
        result[^1] = char(value)
        inc written

type Keyed = object ## An image with a colour key, worked out slowly.
  width, height: int
  entries, data: string
  key: string
  alpha: seq[byte] ## Of each pixel.

proc keyed(random: var Rand, channels, bits: int): Keyed =
  ## A few colours at random places, and a key around one of them.
  result = Keyed(width: 1 + random.rand(39), height: 1 + random.rand(39))
  let highest = 1 shl bits - 1
  var
    colours: array[4, seq[int]]
    ranges: seq[Slice[int]] = @[]
    samples: seq[int] = @[]
  for colour in colours.mitems:
    for _ in 1 .. channels:
      colour.add random.rand(highest)
  for value in colours[0]:
    ranges.add value - random.rand(highest div 4) .. value + random.rand(highest div 4)
  for _ in 1 .. result.width * result.height:
    let colour = colours[random.rand(3)]
    samples.add colour
    var isHidden = true
    for i, value in colour:
      isHidden = isHidden and value in ranges[i]
    result.alpha.add(if isHidden: 0 else: 255)
  result.entries =
    "/BitsPerComponent " & $bits & "/ColorSpace/" &
    ["DeviceGray", "", "DeviceRGB", "DeviceCMYK"][channels - 1]
  result.data = samples.packed(result.width * channels, bits)
  result.key = "/Mask[" & ranges.mapIt($it.a & " " & $it.b).join(" ") & "]"

proc file(image: Keyed, key: string): string =
  fileOf(["<</Type/Catalog>>", streamObject(image.entries & key, image.data)])

block randomKeys:
  # 300 pictures. The cells are the means of the pixels by what the key leaves of them, read
  # so and halved in steps where they are held. The picture is within 1 of the mean of
  # these worked out slowly, and each tile is its part of it.
  var
    random = initRand(53)
    seen, mixed = 0
  for i in 0 ..< 300:
    let
      channels = [1, 3, 4][i mod 3]
      sample = random.keyed(channels, 1 + i mod 16)
      source = DrawImage(
        id: PdfRef(num: First), width: sample.width.int32, height: sample.height.int32
      )
      name = $i & ": " & sample.entries & sample.key
      wide = exp(random.rand(0.5 .. 3.0))
      high = exp(random.rand(0.5 .. 3.0))
      m: Matrix = [wide, 0, 0, high, random.rand(3.0), -2 - high - random.rand(2.0)]
      far = view(24, 26)
      near = view(240, 260, [8.0, 0, 0, -8, 0, 0])
    var b = initDrawBuilder(Page)
    b.place(source, m)
    let
      list = b.finish()
      shown = list.shown([])
      images = list.read(sample.file(sample.key), far)
      image = images[0]
      plain = list.read(sample.file(""), near)[0].colour
      times = image.colour.halvings
    if 0'u8 in sample.alpha and 255'u8 in sample.alpha:
      inc mixed
    doAssert image.isByAlpha and image.faults == {}, name
    doAssert image.alpha.bytes == sample.alpha.slowMeans(sample.width, 1, times), name
    if plain.halvings == 0:
      doAssert image.colour.bytes ==
        plain.bytes.slowMeans(sample.alpha, sample.width, plain.channels, times), name
    var
      held: PageImages
      r = openPdf(sample.file(sample.key))
      nothing = fileOf(["<</Type/Catalog>>"]).passingFor(r)
    held.load(r, list, shown, near)
    for scale in [4.0, 2.0, 1.0]:
      held.load(nothing, list, shown, view(24, 26, [scale, 0, 0, -scale, 0, 0]))
    doAssert held.refusal(0) == "" and held[0] == image, name
    let
      drawn = list.draw(images, far)
      put = far.toPixels * m
      columns = (put[4], put[4] + put[0]).Stretch.taken(false)
      rows = (put[5] + put[3], put[5]).Stretch.taken(false)
    list.checkTiles(images, drawn, far, 9)
    for y in rows:
      for x in columns:
        if x in 0 ..< far.width and y in 0 ..< far.height:
          inc seen
          let shares = image.slowShares(
            (x.float64, x.float64 + 1), (y.float64, y.float64 + 1), put
          )
          for channel in 0 .. 3:
            let got = drawn.rgba[4 * (y * far.width + x) + channel].float64
            doAssert abs(got - shares[channel]) <= 1.01, name
  doAssert seen > 10_000 and mixed > 200, $(seen, mixed)

block noRimOfAKey:
  # A white disc on a ground of (1, 2, 3), which the key names, over white. The symbol of 96
  # pixels shows nothing of the ground at 12 pixels, nor at any other size.
  const Side = 96
  let shape = disc(Side, '\1', '\0')
  var data = ""
  for inside in shape.data:
    data.add(if inside == '\1': "\xFF\xFF\xFF" else: "\1\2\3")
  let
    symbol = Sample(width: Side, height: Side, channels: 3, data: data)
    file = file([symbol], "/Mask[1 1 2 2 3 3]")
  for size in [12.0, 96, 48, 31.7, 20, 7.3, 3]:
    var b = initDrawBuilder(Page)
    b.flood([255'u8, 255, 255])
    b.place(symbol.source, [size, 0, 0, size, 0.3, -size - 0.4])
    let
      list = b.finish()
      view = view(98, 98)
      drawn = list.draw(list.read(file, view), view)
      alone = symbol.one([size, 0, 0, size, 0.3, -size - 0.4])
      middle = int(size / 2)
      shown = alone.draw(alone.read(file, view), view)
    doAssert drawn.rgba.allIt(it == 255), "a rim at " & $size & " pixels"
    doAssert shown.alpha(98, middle, middle) > 200, "and the disc is there"
    if size == 12:
      doAssert shown.alpha(98, 0, 0) == 0, "the corner is seen through"

block fineMaskOverOnePixel:
  # One gray pixel with a mask of 8 rows: the rows of the picture are not alike.
  let
    sample = plain('\xFF')
    mask =
      Sample(width: 1, height: 8, channels: 1, data: "\0\x20\x40\x60\x80\xA0\xC0\xFF")
    list = sample.one([8.0, 0, 0, 8, 0, -8])
    drawn = list.draw(list.read(sample.masked(mask), view(8, 8)), view(8, 8))
  doAssert drawn.column(8, 3) == @[0, 32, 64, 96, 128, 160, 192, 255]

block rowsThatAMaskLacks:
  # A mask with data for 3 rows is, to the byte, the one whose other rows are written out as
  # opaque. What its dictionary claims takes no memory: one of 40 million rows, which took
  # 547 MB, raises the peak by next to nothing.
  const
    Side = 16
    Claimed = 40_000_000
    Ways: array[8, Matrix] = [
      [16.0, 0, 0, 16, 0, -16], # Upright.
      [16.0, 0, 0, -16, 0, 0], # Mirrored.
      [0.0, 16, -16, 0, 16, -16], # Turned by a quarter, either way.
      [0.0, -16, 16, 0, 0, 0],
      [16.0, 0, 0, 9000, 0, -9000], # Enlarged: the picture shows its upper end.
      [0.0, 16, -9000, 0, 9000, -16],
      [0.6, 0, 0, 0.6, 5.2, -5.8], # Within one pixel.
      [21.0, 0, 0, 23, -7.3, -19.6], # Cut by the edges.
    ]
  var random = initRand(52)
  let
    sample = random.noise(Side, Side, 3)
    data = random.noise(Side, 3, 1).data
    view = view(Side, Side)

  proc drawn(m: Matrix, height: int, data: string, inKnockout: bool): Picture =
    var b = initDrawBuilder(Page)
    if inKnockout:
      discard b.beginGroup(knockout = true)
      b.flood([byte 200, 30, 90])
    b.place(sample.source, m)
    if inKnockout:
      b.endGroup()
    let
      list = b.finish()
      mask = Sample(width: Side, height: height, channels: 1, data: data)
    result = list.draw(list.read(sample.masked(mask), view), view)
    doAssert result.skipped[dkImage] == 0

  for i, m in Ways:
    for inKnockout in [false, true]:
      for height in [4, 40, 4000]:
        let written = data & repeat('\xFF', Side * (height - 3))
        doAssert m.drawn(height, data, inKnockout) ==
          m.drawn(height, written, inKnockout), $i & ": " & $height
      when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
        let before = getMaxMem()
        discard m.drawn(Claimed, data, inKnockout)
        let grown = getMaxMem() - before
        doAssert grown < 1 shl 22, $i & ": took " & $grown & " bytes"
  # The data lies under a millionth of the first row of pixels.
  let list = sample.one(Ways[0])
  doAssert Ways[0].drawn(Claimed, data, false) ==
    list.draw(list.read(file([sample]), view), view)

block maskSizedForTheWindow:
  # The mask is as fine as the view needs by its own size. A nearer view reads it finer
  # although the image is whole already, and a farther one halves both where they are held.
  var random = initRand(6)
  let
    sample = random.noise(10, 10, 3)
    mask = random.noise(300, 200, 1)
    id = 0
    list = sample.one([20.0, 0, 0, 20, 0, -20])
    shown = list.shown([])
    file = sample.masked(mask)
    middle = view(20, 20)
    near = view(20, 20, [4.0, 0, 0, -4, 0, 0])
    far = view(20, 20, [0.1, 0, 0, -0.1, 0, 0])
  var
    r = openPdf(file)
    other = fileOf(["<</Type/Catalog>>"]).passingFor(r)
    images: PageImages
  proc sizes(images: PageImages): (int, int) =
    (images[id].colour.halvings, images[id].alpha.halvings)

  images.load(r, list, shown, middle)
  doAssert images.sizes == (0, 2), $images.sizes
  images.load(other, list, shown, near)
  doAssert images.refusal(id) != "" and images.sizes == (0, 2), "a nearer view reads"
  # Refused once, it is never asked for finer: not even by a file that has it.
  images.load(r, list, shown, near)
  doAssert images.sizes == (0, 2)
  images.load(r, list, shown, far)
  images.load(r, list, shown, near)
  doAssert images.sizes == (0, 2), "as fine as it was held, and no finer"
  images = PageImages()
  images.load(r, list, shown, near)
  doAssert images.sizes == (0, 0)
  for view in [middle, far]:
    images.load(other, list, shown, view)
    doAssert images.refusal(id) == "", "a farther view reads nothing"
    var alone: PageImages
    alone.load(r, list, shown, view)
    doAssert images[id] == alone[id]
    doAssert list.draw(images, view) == list.draw(alone, view)
  doAssert images.sizes == (1, 5), $images.sizes
  # A mask of the image's size goes with it, step by step.
  let
    large = random.noise(200, 120, 3)
    same = random.noise(200, 120, 1)
    second = large.one([40.0, 0, 0, 24, 0, -24])
  var
    reader = openPdf(large.masked(same))
    held: PageImages
    sameMark = fileOf(["<</Type/Catalog>>"]).passingFor(reader)
  for scale in [6.0, 2.4, 1.0, 0.3, 0.05]:
    let view = view(20, 20, [scale, 0, 0, -scale, 0, 0])
    if scale == 6:
      held.load(reader, second, shown, view)
    else:
      held.load(sameMark, second, shown, view)
    var alone: PageImages
    alone.load(reader, second, shown, view)
    doAssert held.refusal(id) == "" and held[id] == alone[id], $scale
    doAssert held[id].isByAlpha

block oneMaskUnderMany:
  # Three images of three sizes with one mask. Each has it by its own size or not.
  var random = initRand(9)
  let mask = random.noise(6, 6, 1)
  var
    bodies = @["<</Type/Catalog>>"]
    b = initDrawBuilder(Page)
    sources: seq[DrawImage]
  for i, side in [6, 3, 30]:
    let sample = random.noise(side, side, 1)
    bodies.add streamObject(Gray8 & "/SMask 5 0 R", sample.data)
    sources.add sample.source(i)
    b.place(sources[i], [6.0, 0, 0, 6, 7 * i.float64, -6])
  bodies.add streamObject("/Width 6/Height 6" & Gray8, mask.data)
  let
    list = b.finish()
    images = list.read(fileOf(bodies), view(20, 6))
    drawn = list.draw(images, view(20, 6))
  for i, source in sources:
    doAssert images[i].isByAlpha == (i == 0) and images[i].faults == {}
    for y in 0 ..< 6:
      for x in 0 ..< 6:
        doAssert drawn.alpha(20, 7 * i + x, y) == mask.data[6 * y + x].int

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
  doAssert images[0].colour.width == 5, "one row asks for all"
  doAssert halved[0].colour.width == 3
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
    mixer = Mixer()
    rgba = newSeq[byte](4 * 64 * 64)
  let lay = images[0].lay(list.images[0].m, far.toPixels, 1)
  painter.paint(
    images[0],
    lay,
    1,
    rgba,
    mixer,
    PixelBox(right: 64, bottom: 64),
    PixelBox(right: 64, bottom: 64),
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
    doAssert images[0].colour.halvings == halvings, $size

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
      id = 0
    var
      r = openPdf(file([sample]))
      other = fileOf(["<</Type/Catalog>>"]).passingFor(r) # Has no image to read.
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
    id = 0
    list = sample.one([40.0, 0, 0, 24, 0, -24])
    shown = list.shown([])
    far = view(20, 20, [0.25, 0, 0, -0.25, 0, 0]) # 10 pixels wide: 20 cells a pixel.
    near = view(20, 20, [4.0, 0, 0, -4, 0, 0])
    moved = view(20, 20, [4.0, 0, 0, -4, -30, -10])
    middle = view(20, 20, [1.0, 0, 0, -1, 0, 0]) # 5 cells a pixel.
    farthest = view(20, 20, [0.1, 0, 0, -0.1, 0, 0])
  var
    r = openPdf(file([sample]))
    other = fileOf(["<</Type/Catalog>>"]).passingFor(r)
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

func listOf(sources: openArray[DrawImage]): DrawList =
  ## Images of 20 x 15 points side by side, in the order given.
  var b = initDrawBuilder(Page)
  for i, source in sources:
    b.place(source, [20.0, 0, 0, 15, 22 * i.float64, -15])
  b.finish()

block byPlaceInTheList:
  # `nothing` has no image: whatever is read from it is refused.
  var random = initRand(11)
  let
    samples = [random.noise(40, 30, 1), random.noise(40, 30, 1)]
    a = samples[0].source(0)
    b = samples[1].source(1)
    page = listOf([a, b])
    swapped = listOf([b, a])
    shorter = listOf([a])
    view = view(44, 16)
    shown = page.shown([])
  var
    r = openPdf(file(samples))
    nothing = fileOf(["<</Type/Catalog>>"]).passingFor(r)
    images, alone: PageImages
  images.load(r, page, shown, view)
  alone.load(r, swapped, shown, view)
  let drawn = page.draw(images, view)
  # No such place.
  for index in [-1, 2, int.high, int.low]:
    doAssert index notin images and images.refusal(index) == "", $index
    doAssertRaises KeyError:
      discard images[index].rows
  # The list built again: the same pictures, and nothing is read.
  let again = listOf([a, b])
  images.load(nothing, again, shown, view)
  doAssert images.refusal(0) == "" and images.refusal(1) == ""
  doAssert again.draw(images, view) == drawn
  # Another list, not loaded for: nothing is painted for a source that is not there.
  var other = swapped.draw(images, view)
  doAssert other.skipped[dkImage] == 2 and other.rgba.allIt(it == 0)
  var larger = a
  inc larger.width
  other = listOf([larger]).draw(images, view)
  doAssert other.skipped[dkImage] == 1, "another size is another source"
  # Loaded for it, it is read anew. What it does not show and has elsewhere is let go.
  var probe = images
  probe.load(r, swapped, shown, view)
  doAssert probe[0] == alone[0] and probe[1] == alone[1]
  doAssert swapped.draw(probe, view) == swapped.draw(alone, view)
  probe = images
  probe.load(r, swapped, shown, view.shifted(0, 0, 0, 0))
  doAssert 0 notin probe and 1 notin probe
  probe = images
  probe.load(nothing, shorter, shown, view)
  doAssert 0 in probe and 1 notin probe and probe.refusal(0) == ""

block refusedByPlace:
  let
    samples = [plain('a', 10, 10), plain('b', 10, 10)]
    sources = [samples[0].source(0), samples[1].source(1)]
    list = listOf(sources)
    shown = list.shown([])
    view = view(44, 16)
  var
    r = openPdf(file(samples), PdfLimits(maxImageBytes: 150))
    sound = file(samples).passingFor(r)
    images: PageImages
  images.load(r, list, shown, view)
  let refusal = images.refusal(1)
  doAssert refusal != ""
  images.load(sound, listOf(sources), shown, view)
  doAssert images.refusal(1) == refusal and 1 notin images, "not read again"

block walks:
  # Views nearer, farther and elsewhere, of one page and now and then of another with the
  # same `PageImages`: always what a fresh one gives.
  var random = initRand(12)
  let
    samples = [random.noise(64, 48, 3), random.noise(48, 64, 3)]
    sources = [samples[0].source(0), samples[1].source(1)]
    pages = [listOf(sources), listOf([sources[1], sources[0]]), listOf([sources[1]])]
    shown = pages[0].shown([])
  var r = openPdf(
    fileOf(
      [
        "<</Type/Catalog>>",
        streamObject(Rgb8, samples[0].data),
        streamObject(Rgb8, samples[1].data),
      ]
    )
  )
  for walk in 0 ..< 300:
    var images: PageImages
    for step in 0 ..< 5:
      let
        list = pages[
          if random.rand(3) == 0:
            1 + random.rand(1)
          else:
            0
        ]
        scale = [0.2, 0.5, 1.0, 2.0, 4.0][random.rand(4)]
        view =
          view(24, 16, [scale, 0, 0, -scale, -random.rand(20.0), -random.rand(8.0)])
      var alone: PageImages
      images.load(r, list, shown, view)
      alone.load(r, list, shown, view)
      let name = $walk & "/" & $step
      doAssert list.draw(images, view) == list.draw(alone, view), name
      for i in 0 ..< list.sources.len:
        if i in alone:
          doAssert images[i] == alone[i], name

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
    doAssert (i in images) == (i == 0), $i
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
    plane = images[0].colour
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
  doAssert held[1][0].colour.halvings == 1
  doAssert held[0][0].colour == held[1][0].colour, "not left whole"

const ScanSize = "/Type/XObject/Subtype/Image/Width 64/Height 40"

proc draw(image, other: string, pixels: int): Picture =
  ## A page of 64 by 40 that `image` covers. `other` is the object 6 that it can name.
  var r = openPdf(
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1>>",
        "<</Type/Page/Parent 2 0 R/MediaBox[0 0 64 40]/Contents 4 0 R" &
          "/Resources<</XObject<</Scan 5 0 R>>>>>>",
        streamObject("", "64 0 0 40 0 0 cm /Scan Do"),
        image,
        other,
      ]
    )
  )
  let
    list = r.drawList(r.page(r.readPages, 0)).list
    scale = pixels / 64
    view = PictureView(
      toPixels: [scale, 0, 0, -scale, 0, 40 * scale],
      width: pixels,
      height: pixels * 5 div 8,
    )
  var images: PageImages
  images.load(r, list, list.shown([]), view)
  doAssert 0 in images, images.refusal(0)
  result = list.draw(images, view)
  doAssert result.skipped[dkImage] == 0

block faxOnAPage:
  # From the content of a page to its pixels: a scan of 64 by 40, black in its upper left
  # quarter, whole, halved in its data, and as the soft mask of a black image.
  let
    rows =
      newSeqWith(20, "1".repeat(32) & "0".repeat(32)) & newSeqWith(20, "0".repeat(64))
    data = rows.encode(CcittParams(k: -1, columns: 64)).toBytes
    fax = substr(data.toOpenArrayChar(0, data.high))
    packed =
      "/ColorSpace/DeviceGray/BitsPerComponent 1/Filter/CCITTFaxDecode" &
      "/DecodeParms<</K -1/Columns 64>>"
  for pixels in [128, 64, 16]:
    let
      whole = streamObject(ScanSize & packed, fax).draw("null", pixels)
      half =
        streamObject(ScanSize & packed, fax[0 ..< 3] & "\0\0\0").draw("null", pixels)
      masked = streamObject(ScanSize & Gray8 & "/SMask 6 0 R", "\0".repeat(64 * 40))
        .draw(streamObject(ScanSize & packed, fax), pixels)
    for y in 0 ..< pixels * 5 div 8:
      for x in 0 ..< pixels:
        let
          at = 4 * (y * pixels + x)
          isBlack = 2 * x < pixels and 16 * y < 5 * pixels
          gray = if isBlack: 0'u8 else: 255'u8
        doAssert whole.rgba[at .. at + 3] == [gray, gray, gray, 255], $(pixels, x, y)
        doAssert masked.rgba[at + 3] == gray, $(pixels, x, y)
    doAssert half.alpha(pixels, 0, 0) == 255
    doAssert half.alpha(pixels, 0, pixels * 5 div 8 - 1) == 0, "made up"

block jbig2OnAPage:
  # The same page packed as JBIG2, with its letter among the shared ones, and what is left out.
  let
    letter = Letter(width: 32, height: 20, pixels: blank(32, 20, 1))
    layout = Layout(corner: 1)
    data =
      info(64, 40) &
      segment(
        6,
        2,
        layout.textHeader(64, 40, 1) & layout.encodeText([letter], [(0, 0, 0)]),
        @[1],
      )
    letters = streamObject("", dictionary(1, [letter]))
    packed =
      "/ColorSpace/DeviceGray/BitsPerComponent 1/Filter/JBIG2Decode" &
      "/DecodeParms<</JBIG2Globals 6 0 R>>"
  for pixels in [128, 64, 16]:
    let whole = streamObject(ScanSize & packed, data).draw(letters, pixels)
    for y in 0 ..< pixels * 5 div 8:
      for x in 0 ..< pixels:
        let
          at = 4 * (y * pixels + x)
          gray = if 2 * x < pixels and 16 * y < 5 * pixels: 0'u8 else: 255'u8
        doAssert whole.rgba[at .. at + 3] == [gray, gray, gray, 255], $(pixels, x, y)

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
    lay = images[0].lay(m, turned.toPixels, 1)
  var
    c = initCoverage(20, 20, turned.toPixels)
    clips = initClips(c)
    painter = ImagePainter()
    mixer = Mixer()
    rgba = newSeq[byte](4 * 400)
    steps: array[2, int]
  for i in 0 .. 1:
    doAssert clips.select(c, list, clip)
    clips.paint(c, list, painter, images[0], lay, 1, rgba, mixer)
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
    mixer = Mixer()
    rgba = newSeq[byte](4 * 32 * 32)
  for place in list.images:
    let lay = images[0].lay(place.m, tile.toPixels, 0.5)
    painter.paint(
      images[0],
      lay,
      0.5,
      rgba,
      mixer,
      PixelBox(right: 32, bottom: 32),
      PixelBox(right: 32, bottom: 32),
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

block loadCopiesNothing:
  # A `load` that reads nothing copies no held image. The loop of `forgetStrangers` copied
  # each one, with its pixels (3 MB here), at every call. Counted by allocations, which
  # `nimAllocStats` (tpictureimage.nims) tallies: the list's bookkeeping takes 10 here and
  # the loop with a copy of each held image takes 11. Peak bytes cannot be read from Nim.
  privateAccess(AllocStats)
  let
    sample =
      Sample(width: 1000, height: 1000, channels: 3, data: repeat('\x40', 3_000_000))
    samples = [sample, sample, sample]
  var b = initDrawBuilder(Page)
  for i in 0 .. 2:
    b.place(samples[i].source(i), [1000.0, 0, 0, 1000, 1000.0 * i.float64, 0])
  let
    list = b.finish()
    shown = list.shown([])
    whole = view(3000, 1000, [1.0, 0, 0, -1, 0, 1000])
  var
    r = openPdf(file(samples))
    images: PageImages
  images.load(r, list, shown, whole)
  doAssert images[2].colour.bytes.len == 3_000_000
  let before = getAllocStats()
  images.load(r, list, shown, whole)
  let used = (getAllocStats() - before).allocCount
  doAssert used <= 10, "a held image was copied: " & $used & " allocations"
