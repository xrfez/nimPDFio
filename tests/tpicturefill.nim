## With the optional picture module absent, the public import fails.
## Removing dimension or view validation, group/paint filtering or the clip breaks
## the checks below. Smoothing both fills as one item erases the seam. Dropping
## points under half a pixel apart, summing windings without folding them, cutting
## edges to the pixels a tile
## shows without keeping what lies left of it, and cutting a distant edge to a clip
## at an angle before it is folded into the range of the pixel coordinates.
## removed size check (pageimages.nim:75): viewSizes failed
## removed rounding allowance (pageimages.nim:79): viewSizes failed
## With the left edge of a tile not taken from the matrix, tilesMakeTheView failed.
import std/[assertions, math, options, random, sequtils]
import nimPDFio
import nimPDFio/[geometry, reader, doc/pages, draw/interpret]
import nimPDFio/[draw/list, draw/build, picture/picture]

const
  Page = Box(x0: -100, y0: -100, x1: 100, y1: 100)
  Pixel = PictureView(toPixels: IdentityMatrix, width: 1, height: 1)

proc polygon(b: var DrawBuilder, points: openArray[Point]) =
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.closePath()

proc fill(
    b: var DrawBuilder,
    evenOdd = false,
    alpha = 1'f32,
    vis = Always,
    clip = WholePage,
    rgb: array[3, byte] = [255'u8, 0, 0],
) =
  b.addItem(
    DrawItem(
      kind: dkFill,
      data: b.endPath().int32,
      evenOdd: evenOdd,
      paint: b.addPaint(Paint(rgb: rgb)),
      alpha: alpha,
      vis: vis,
      clip: clip,
    )
  )

proc area(list: DrawList, view = Pixel): float64 =
  let img = picture(list, list.shown([]), view, 10_000)
  for at in 0 ..< view.width * view.height:
    result += img.rgba[4 * at + 3].float64 / 255

func winding(points: openArray[Point], x, y: float64): int =
  var a = points[^1]
  for b in points:
    if (a.y <= y) != (b.y <= y) and
        a.x + (y - a.y) * (b.x - a.x) / (b.y.float64 - a.y) > x:
      result += (if b.y > a.y: 1 else: -1)
    a = b

func sampled(points: openArray[Point], evenOdd: bool, x, y: int): float64 =
  ## The coverage of a pixel by 24 x 24 samples, in bytes. Off by 6 at most.
  const Samples = 24
  for i in 0 ..< Samples * Samples:
    let
      w = points.winding(
        x.float64 + ((i mod Samples).float64 + 0.5) / Samples,
        y.float64 + ((i div Samples).float64 + 0.5) / Samples,
      )
      inside =
        if evenOdd:
          (w and 1) != 0
        else:
          w != 0
    result += inside.ord.float64 * 255 / (Samples * Samples)

proc alphas(points: openArray[Point], evenOdd = false, size = 12): seq[int] =
  var b = initDrawBuilder(Page)
  b.polygon(points)
  b.fill(evenOdd)
  let
    list = b.finish()
    view = PictureView(toPixels: IdentityMatrix, width: size, height: size)
    img = picture(list, list.shown([]), view, size * size)
  for i in 0 ..< size * size:
    result.add(img.rgba[4 * i + 3].int)

func round(at: Point, radius: float64, count: int, bumps = 0.0): seq[Point] =
  ## A circle with three bumps, given by `count` points.
  for i in 0 ..< count:
    let
      angle = TAU * i.float64 / count.float64
      r = radius * (1 + bumps * sin(3 * angle))
    result.add(Point(x: at.x + r * cos(angle), y: at.y + r * sin(angle)))

block empty:
  let list = default(DrawList)
  doAssert picture(list, [], Pixel, 1).rgba == @[0'u8, 0, 0, 0]
  doAssert picture(list, [], PictureView(width: 0, height: 7), 0).rgba.len == 0
  doAssertRaises ValueError:
    discard picture(list, [], Pixel, 0)
  doAssertRaises ValueError:
    discard picture(list, [], PictureView(width: -1, height: 0), 1)
  let large =
    PictureView(width: int.high div 4 + 1, height: 1, toPixels: IdentityMatrix)
  doAssertRaises ValueError:
    discard picture(list, [], large, Natural.high)
  let wide = PictureView(width: int32.high.int + 1, height: 1, toPixels: IdentityMatrix)
  doAssertRaises ValueError:
    discard picture(list, [], wide, Natural.high)
  doAssertRaises ValueError:
    discard picture(list, [], PictureView(width: 1, height: 1), 1)

block exact:
  var b = initDrawBuilder(Page)
  b.polygon([Point(x: 0.5), Point(x: 1, y: 0.5), Point(x: 0.5, y: 1), Point(y: 0.5)])
  b.fill()
  doAssert abs(b.finish().area - 0.5) <= 0.5 / 255, "tilted square covers half a pixel"

  b = initDrawBuilder(Page)
  b.polygon([Point(), Point(x: 0.4), Point(y: 0.5)])
  b.fill()
  # Vertices are rounded to 1/65536 pixel, which decides the tie at 25.5.
  doAssert abs(b.finish().area - 0.1) <= 0.51 / 255, "subpixel triangle covers a tenth"

block sharedEdges:
  let
    topLeft = Point()
    topRight = Point(x: 1)
    bottomLeft = Point(y: 1)
    bottomRight = Point(x: 1, y: 1)
    black = [0'u8, 0, 0]
  var b = initDrawBuilder(Page)
  b.polygon([topLeft, topRight, bottomRight])
  b.fill(rgb = black)
  b.polygon([topLeft, bottomRight, bottomLeft])
  b.fill(rgb = black)
  doAssert abs(b.finish().area * 255 - 191) <= 2,
    "two opaque fills leave a seam through the middle of a pixel"

  b = initDrawBuilder(Page)
  b.polygon([topLeft, topRight, bottomRight, bottomLeft])
  b.fill(rgb = black)
  b.polygon([topRight, Point(x: 2), Point(x: 2, y: 1), bottomRight])
  b.fill(rgb = black)
  let view = PictureView(toPixels: IdentityMatrix, width: 2, height: 1)
  doAssert b.finish().area(view) == 2, "fills meeting on a pixel border stay opaque"

block winding:
  # A pentagram has five tips and a pentagon with winding number two.
  var star: array[5, Point]
  for i in 0 .. 4:
    let angle = 4 * PI * i.float64 / 5
    star[i] = Point(x: float32(5 + 4 * cos(angle)), y: float32(5 + 4 * sin(angle)))
  let view = PictureView(toPixels: [10.0, 0, 0, 10, 0, 0], width: 100, height: 100)
  for evenOdd in [false, true]:
    var b = initDrawBuilder(Page)
    b.polygon(star)
    b.fill(evenOdd)
    let list = b.finish()
    let signedArea = 40 * sin(PI / 5)
    let innerRadius = 4 * cos(2 * PI / 5) / cos(PI / 5)
    let inner = 2.5 * innerRadius * innerRadius * sin(2 * PI / 5)
    let expected = signedArea - (if evenOdd: 2 * inner else: inner)
    # Each of the five crossings can shift half a pixel's area.
    doAssert abs(list.area(view) - 100 * expected) < 2.5, "pentagram winding"

  for evenOdd in [false, true]:
    var b = initDrawBuilder(Page)
    b.polygon([Point(), Point(x: 1), Point(x: 1, y: 1), Point(y: 1)])
    b.polygon(
      [
        Point(x: 0.25, y: 0.25),
        Point(x: 0.25, y: 0.75),
        Point(x: 0.75, y: 0.75),
        Point(x: 0.75, y: 0.25),
      ]
    )
    b.fill(evenOdd)
    doAssert abs(b.finish().area - 0.75) <= 0.5 / 255, "hole inside a single pixel"

block layersAndTiles:
  proc scene(withLayer: bool): DrawList =
    var b = initDrawBuilder(Page)
    let layer = b.addRule(voLayer, layer = LayerId(0))
    let clip = b.addClip(WholePage, ckRect, Box(x0: 0.25, y0: 0.25, x1: 4.25, y1: 3.75))
    b.polygon([Point(x: -1, y: -1), Point(x: 7), Point(x: 5, y: 6), Point(y: 5)])
    b.fill(clip = clip, alpha = 0.5)
    if withLayer:
      b.polygon([Point(), Point(x: 5), Point(x: 6, y: 4), Point(y: 4)])
      b.fill(vis = layer, alpha = 0.75, rgb = [0'u8, 255, 10])
    result = b.finish()

  let list = scene(true)
  let reduced = scene(false)
  let view =
    PictureView(toPixels: [1.25, 0.375, -0.5, -1.25, 1.25, 6.5], width: 9, height: 8)
  let whole = picture(list, list.shown([true]), view, 72)
  doAssert whole.rgba != picture(list, list.shown([false]), view, 72).rgba
  doAssert picture(list, list.shown([false]), view, 72).rgba ==
    picture(reduced, reduced.shown([]), view, 72).rgba,
    "off matches a list without the layer"
  for y in 0 ..< 8:
    for x in 0 ..< 9:
      var tile = Pixel
      tile.toPixels = view.toPixels
      tile.toPixels[4] -= x.float64
      tile.toPixels[5] -= y.float64
      let at = (y * 9 + x) * 4
      doAssert picture(list, list.shown([true]), tile, 1).rgba ==
        whole.rgba[at .. at + 3], "transformed tiles match the whole picture"

block clipAndComposite:
  var b = initDrawBuilder(Page)
  b.polygon([Point(), Point(x: 1), Point(x: 1, y: 1), Point(y: 1)])
  b.fill(rgb = [0'u8, 0, 255])
  let clip = b.addClip(WholePage, ckRect, Box(x0: 0.25, y0: 0, x1: 1, y1: 1))
  b.polygon([Point(), Point(x: 1), Point(x: 1, y: 1), Point(y: 1)])
  b.fill(clip = clip, alpha = 0.5)
  let list = b.finish()
  doAssert picture(list, list.shown([]), Pixel, 1).rgba == @[128'u8, 0, 127, 255],
    "a rectangular clip takes its pixel whole, and opacity composites in paint order"

block unsupported:
  var b = initDrawBuilder(Page)
  let rect = Box(x0: 0, y0: 0, x1: 2, y1: 2)
  b.addItem(DrawItem(kind: dkImage, box: rect))
  let clip = b.addClip(WholePage, ckText, rect)
  b.polygon([Point(), Point(x: 1), Point(y: 1)])
  b.fill(clip = clip)
  # A group under such a clip is left out with all in it, whatever its blend mode is, also
  # with the groups in it.
  discard b.beginGroup(clip, blend = bmMultiply, knockout = true)
  discard b.beginGroup(isolated = true)
  b.addItem(DrawItem(kind: dkGlyphs, box: rect))
  b.endGroup()
  b.polygon([Point(), Point(x: 1), Point(y: 1)])
  b.fill()
  b.endGroup()
  let list = b.finish()
  let img = picture(list, list.shown([]), Pixel, 1)
  for (kind, count) in [
    (dkImage, 1), (dkFill, 2), (dkGlyphs, 1), (dkGroupBegin, 2), (dkGroupEnd, 2)
  ]:
    doAssert img.skipped[kind] == count, "unsupported picked items are counted by kind"
  doAssert img.rgba == @[0'u8, 0, 0, 0]

block distant:
  var b = initDrawBuilder(Box(x0: -2e30, y0: -2e30, x1: 2e30, y1: 2e30))
  b.polygon(
    [Point(x: -1e30, y: -1e30), Point(x: 1e30, y: 1e30), Point(x: -1e30, y: 1e30)]
  )
  b.fill()
  doAssert abs(b.finish().area - 0.5) <= 0.5 / 255,
    "distant diagonal retains its intercept"

block invalidVisibility:
  var b = initDrawBuilder(Page)
  b.polygon([Point(), Point(x: 1), Point(y: 1)])
  b.fill()
  doAssertRaises ValueError:
    discard picture(b.finish(), [], Pixel, 1)

block transformedPageClip:
  var b = initDrawBuilder(Box(x1: 1, y1: 1))
  b.polygon([Point(x: -2, y: -2), Point(x: 4, y: -2), Point(y: 4)])
  b.fill()
  let view = PictureView(toPixels: [0.5, 0.5, -0.5, 0.5, 0.5, 0], width: 1, height: 1)
  doAssert abs(b.finish().area(view) - 0.5) <= 0.5 / 255,
    "the rotated page clips to a diamond"

block overlapping:
  var b = initDrawBuilder(Page)
  for x in [0'f32, 1.5]:
    b.polygon([Point(x: x), Point(x: x + 3), Point(x: x + 3, y: 1), Point(x: x, y: 1)])
  b.fill()
  let view = PictureView(toPixels: IdentityMatrix, width: 6, height: 1)
  doAssert abs(b.finish().area(view) - 4.5) <= 0.5 / 255,
    "overlapping contours paint just once"

block unsupportedPaint:
  var b = initDrawBuilder(Page)
  b.polygon([Point(), Point(x: 1), Point(y: 1)])
  let path = b.endPath().int32
  let colour = b.addPaint(Paint())
  let pattern = b.addPaint(Paint(kind: pkTiling))
  b.addItem(DrawItem(kind: dkFill, data: path, paint: pattern))
  discard b.beginGroup(b.addClip(WholePage, ckText, Page), knockout = true)
  b.addItem(DrawItem(kind: dkFill, data: path, paint: colour))
  b.endGroup()
  let list = b.finish()
  let img = picture(list, list.shown([]), Pixel, 1)
  doAssert img.skipped[dkFill] == 2 and img.rgba[3] == 0, "unsupported paint is counted"

block bands:
  var b = initDrawBuilder(Page)
  for y in [0'f32, 0.75]:
    b.polygon(
      [Point(y: y), Point(x: 1, y: y), Point(x: 1, y: y + 0.25), Point(y: y + 0.25)]
    )
  b.fill()
  doAssert abs(b.finish().area - 0.5) <= 0.5 / 255,
    "one composite across a gap within a row"

block crossings:
  # The two halves of a bow tie wind in opposite directions. They cancel within the
  # pixel where its edges cross, and nowhere else.
  let points = [Point(), Point(x: 9, y: 9), Point(y: 9), Point(x: 9)]
  for i, alpha in points.alphas(size = 9):
    let want = points.sampled(false, i mod 9, i div 9)
    if i == 4 * 9 + 4:
      doAssert alpha == 0 and abs(want - 127.5) < 6, "a crossing cancels its own pixel"
    else:
      doAssert abs(alpha.float64 - want) <= 6, "a crossing leaves its neighbours alone"

block manyEdges:
  # A pixel is inexact only if edges that do not follow each other pass through it.
  func passes(a, b: Point, x, y: int): bool =
    # Clip the edge to a pixel a little larger than the real one.
    var lo = 0.0
    var hi = 1.0
    for (start, stop, low) in [(a.x, b.x, x), (a.y, b.y, y)]:
      let
        d = stop.float64 - start
        u = (low.float64 - 0.01 - start) / d
        v = (low.float64 + 1.01 - start) / d
      lo = max(lo, min(u, v))
      hi = min(hi, max(u, v))
    result = lo <= hi

  var
    r = initRand(5)
    compared = 0
  for shape in 0 ..< 12:
    var points: seq[Point] = @[]
    for i in 0 ..< 7:
      points.add(Point(x: r.rand(12.0), y: r.rand(12.0)))
    let evenOdd = shape mod 2 == 1
    for i, alpha in points.alphas(evenOdd):
      var through: seq[int] = @[]
      for j in 0 ..< points.len:
        if passes(points[j], points[(j + 1) mod points.len], i mod 12, i div 12):
          through.add(j)
      if through.len < 2 or
          (through.len == 2 and through[1] - through[0] in [1, points.len - 1]):
        inc compared
        doAssert abs(alpha.float64 - points.sampled(evenOdd, i mod 12, i div 12)) <= 6,
          "one boundary through a pixel is exact"
  doAssert compared > 1000

block shortEdges:
  # Edges of a quarter pixel, in a path of few and of many points.
  for (radius, count) in [(0.6, 13), (0.9, 22), (4.0, 300)]:
    let points = round(Point(x: 6.3, y: 5.9), radius, count, 0.2)
    for i, alpha in points.alphas:
      doAssert abs(alpha.float64 - points.sampled(false, i mod 12, i div 12)) <= 6,
        "every point of a finely digitised outline counts"

block sharedEdge:
  # Both areas follow the same finely digitised edge, in opposite directions.
  var left, right: seq[Point]
  for i in 0 .. 120:
    let y = i.float32 / 10
    left.add(Point(x: float32(6 + 2 * sin(y) + 0.1 * cos(40 * y)), y: y))
  for i in countdown(left.high, 0):
    right.add(left[i])
  left.add([Point(y: 12), Point()])
  right.add([Point(x: 12), Point(x: 12, y: 12)])
  let other = right.alphas
  for i, alpha in left.alphas:
    doAssert abs(alpha + other[i] - 255) <= 1, "shared edges give complementary areas"

block tinyDot:
  let points = round(Point(x: 6.5, y: 5.5), 0.15, 40)
  doAssert points.alphas[5 * 12 + 6] == 18, "a dot under a pixel keeps its area"

block farTile:
  var b = initDrawBuilder(Box(x0: -2e30, y0: -2e30, x1: 2e30, y1: 2e30))
  b.polygon(
    [Point(x: -1e30, y: -1e30), Point(x: 1e30, y: 1e30), Point(x: -1e30, y: 1e30)]
  )
  b.fill()
  let tile = PictureView(toPixels: [1.0, 0, 0, 1, -1, 0], width: 1, height: 1)
  doAssert b.finish().area(tile) == 0, "distant diagonal follows the tile origin"

block alphaRange:
  for (alpha, painted) in [(2'f32, 255'u8), (-1'f32, 0'u8)]:
    var b = initDrawBuilder(Page)
    b.polygon([Point(), Point(x: 1), Point(x: 1, y: 1), Point(y: 1)])
    b.fill(alpha = alpha)
    let list = b.finish()
    let img = picture(list, list.shown([]), Pixel, 1)
    doAssert img.skipped[dkFill] == 0 and img.rgba[3] == painted,
      "finite alpha is cut to its range"

block turnedClips:
  # The page is turned by 30 degrees around the middle of the picture.
  const Size = 12
  let
    (s, c) = (0.5, cos(PI / 6))
    view = PictureView(
      toPixels: [c, s, -s, c, 6 - 6 * c + 6 * s, 6 - 6 * s - 6 * c],
      width: Size,
      height: Size,
    )
    clip = Box(x0: 2.5, y0: 3.25, x1: 9, y1: 8)
  proc turned(x, y: float32): Point =
    view.toPixels.apply(x, y)

  let corners = [
    turned(clip.x0, clip.y0),
    turned(clip.x1, clip.y0),
    turned(clip.x1, clip.y1),
    turned(clip.x0, clip.y1),
  ]
  # The far corners of the second triangle lie 1e24 points away.
  for reach in [40'f32, 1e24]:
    var b = initDrawBuilder(Box(x0: -2e30, y0: -2e30, x1: 2e30, y1: 2e30))
    let id = b.addClip(WholePage, ckRect, clip)
    b.polygon(
      [Point(x: -reach, y: -reach), Point(x: reach, y: -reach), Point(y: reach)]
    )
    b.fill(clip = id)
    let
      list = b.finish()
      img = picture(list, list.shown([]), view, Size * Size)
    for i in 0 ..< Size * Size:
      doAssert abs(
        img.rgba[4 * i + 3].float64 - corners.sampled(false, i mod Size, i div Size)
      ) <= 6, "a turned clip cuts its own shape"
    for i in 0 ..< Size * Size:
      var tile = view
      tile.width = 1
      tile.height = 1
      tile.toPixels[4] -= float64(i mod Size)
      tile.toPixels[5] -= float64(i div Size)
      doAssert picture(list, list.shown([]), tile, 1).rgba ==
        img.rgba[4 * i ..< 4 * i + 4], "tiles agree under a turned clip"

  # Only one side of this clip is near, and both its ends are not.
  var b = initDrawBuilder(Box(x0: 6, y0: -1e30, x1: 1e30, y1: 1e30))
  b.polygon(
    [
      Point(x: -50, y: -50),
      Point(x: 50, y: -50),
      Point(x: 50, y: 50),
      Point(x: -50, y: 50),
    ]
  )
  b.fill()
  doAssert abs(b.finish().area(view) - 72) < 0.1, "half the picture lies in the clip"

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func name(text: string): PdfObject =
  toPdf(PdfName(text))

func numbers(values: openArray[int]): PdfObject =
  toPdf(values.mapIt(toPdf(it)))

proc linkedSquare(rotation: int, crop = [50, 30, 250, 180]): string =
  ## A file with a red square from (70, 50) to (130, 70) and a link on it.
  var w = initPdfWriter()
  let
    tree = w.reserve()
    content = w.add(toPdf(initPdfDict(@[]), "1 0 0 rg 70 50 60 20 re f"))
    link = dict({"Subtype": name("Link"), "Rect": numbers([70, 50, 130, 70])})
    page = w.add(
      dict(
        {
          "Type": name("Page"),
          "Parent": toPdf(tree),
          "MediaBox": numbers([0, 0, 300, 200]),
          "CropBox": numbers(crop),
          "Rotate": toPdf(rotation),
          "UserUnit": toPdf(1.5),
          "Contents": toPdf(content),
          "Annots": toPdf(@[link]),
        }
      )
    )
  w.put(
    tree,
    dict({"Type": name("Pages"), "Kids": toPdf(@[toPdf(page)]), "Count": toPdf(1)}),
  )
  w.finish(w.add(dict({"Type": name("Catalog"), "Pages": toPdf(tree)})))
  w.take()

block viewOfTurnedPage:
  # 4/3 pixels a point make 2 pixels a unit. The square is 40 and 40 pixels from the left
  # and lower edge of the crop box of 400 x 300 pixels, 120 wide and 40 high.
  let expected = {
    0: ([400, 300], [40, 220, 160, 260]),
    90: ([300, 400], [40, 40, 80, 160]),
    180: ([400, 300], [240, 40, 360, 80]),
    270: ([300, 400], [220, 240, 260, 360]),
  }
  for (rotation, sought) in expected:
    let (size, place) = sought
    var r = openPdf(linkedSquare(rotation))
    let pages = r.readPages
    let page = r.page(pages, 0)
    let list = r.drawList(page).list
    let view = page.initPictureView(4 / 3)
    doAssert [view.width, view.height] == size, $rotation
    var names = PdfNames()
    let link = r.annotations(pages, names, page)[0].box.get
    let
      a = view.toPixels.apply(link.left, link.bottom)
      b = view.toPixels.apply(link.right, link.top)
    let corners = [min(a.x, b.x), min(a.y, b.y), max(a.x, b.x), max(a.y, b.y)]
    for i, side in corners:
      doAssert abs(side - place[i].float32) < 1e-3, $rotation & ": " & $corners
    let drawn = picture(list, list.shown([]), view, 200_000)
    var found = [int.high, int.high, 0, 0]
    for at in 0 ..< view.width * view.height:
      if drawn.rgba[4 * at + 3] > 127:
        let (x, y) = (at mod view.width, at div view.width)
        found = [
          min(found[0], x), min(found[1], y), max(found[2], x + 1), max(found[3], y + 1)
        ]
    doAssert found == place, $rotation & ": " & $found

block tilesMakeTheView:
  var r = openPdf(linkedSquare(90))
  let page = r.page(r.readPages, 0)
  let list = r.drawList(page).list
  # 150 x 200 units at 1.05 pixels a unit: 157.5 and 210 pixels.
  let view = page.initPictureView(0.7)
  doAssert view.width == 158 and view.height == 210
  let whole = picture(list, list.shown([]), view, 100_000).rgba
  var covered = 0
  for top in countup(0, view.height - 1, 64):
    for left in countup(0, view.width - 1, 64):
      let tile = PictureTile(
        left: left,
        top: top,
        width: min(64, view.width - left),
        height: min(64, view.height - top),
      )
      let
        part = page.initPictureView(0.7, some(tile))
        pixels = picture(list, list.shown([]), part, 100_000).rgba
      for row in 0 ..< tile.height:
        let start = 4 * ((top + row) * view.width + left)
        doAssert pixels[4 * row * tile.width ..< 4 * (row + 1) * tile.width] ==
          whole[start ..< start + 4 * tile.width], $tile
        covered += tile.width
  doAssert covered == view.width * view.height

func plainPage(width: float64, userUnit = 1.0): PdfPage =
  PdfPage(
    cropBox: PdfBox(left: 0, bottom: 0, right: width, top: width), userUnit: userUnit
  )

block viewSizes:
  # 432 * (150 / 72) is a hair over 900 in float64.
  doAssert plainPage(432).initPictureView(150 / 72).width == 900
  doAssert plainPage(10).initPictureView(0.15).width == 2
  doAssert plainPage(0).initPictureView.width == 0
  let huge = plainPage(200, userUnit = 75_000).initPictureView
  doAssert huge.width == 15_000_000 and huge.height == 15_000_000
  for scale in [1e9, 1e300, 0.0, NaN]:
    doAssertRaises ValueError:
      discard plainPage(200).initPictureView(scale)
  # A tile side below 0 is stored. picture refuses it; no check is added here.
  for tile in [PictureTile(width: -3, height: 4), PictureTile(width: 4, height: -3)]:
    let under = plainPage(100).initPictureView(tile = some(tile))
    doAssert under.width == tile.width and under.height == tile.height
    doAssertRaises ValueError:
      discard picture(default(DrawList), [], under, 1)

block cropBeyondMedia:
  var r = openPdf(linkedSquare(0, crop = [-100, -100, 900, 900]))
  let view = r.page(r.readPages, 0).initPictureView
  # The media box of 300 x 200 units, of 1.5 points each.
  doAssert view.width == 450 and view.height == 300
