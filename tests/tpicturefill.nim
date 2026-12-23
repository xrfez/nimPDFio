## With the optional picture module absent, the public import fails.
## Removing dimension or view validation, group/paint filtering, clip edges or
## crossing splits breaks the checks below. Applying the tile offset before
## intersecting distant edges loses the origin of a one-pixel tile.
import std/[assertions, math]
import nimPDFio/[geometry, draw/list, draw/build, picture/picture]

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
  let img = picture(list, list.shown([]), view, 256)
  for at in 0 ..< view.width * view.height:
    result += img.rgba[4 * at + 3].float64 / 255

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
  doAssert abs(b.finish().area - 0.1) <= 0.5 / 255, "subpixel triangle covers a tenth"

block winding:
  # A pentagram has five tips and a pentagon with winding number two.
  var star: array[5, Point]
  for i in 0 .. 4:
    let angle = 4 * PI * i.float64 / 5
    star[i] = Point(x: float32(5 + 4 * cos(angle)), y: float32(5 + 4 * sin(angle)))
  let view = PictureView(toPixels: IdentityMatrix, width: 10, height: 10)
  for evenOdd in [false, true]:
    var b = initDrawBuilder(Page)
    b.polygon(star)
    b.fill(evenOdd)
    let list = b.finish()
    let signedArea = 40 * sin(PI / 5)
    let innerRadius = 4 * cos(2 * PI / 5) / cos(PI / 5)
    let inner = 2.5 * innerRadius * innerRadius * sin(2 * PI / 5)
    let expected = signedArea - (if evenOdd: 2 * inner else: inner)
    doAssert abs(list.area(view) - expected) < 0.08, "pentagram winding at crossings"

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
  doAssert picture(list, list.shown([]), Pixel, 1).rgba == @[96'u8, 0, 159, 255],
    "fractional clip and opacity composite in paint order"

block unsupported:
  var b = initDrawBuilder(Page)
  let rect = Box(x0: 0, y0: 0, x1: 2, y1: 2)
  b.addItem(DrawItem(kind: dkImage, box: rect))
  let clip = b.addClip(WholePage, ckPath, rect)
  b.polygon([Point(), Point(x: 1), Point(y: 1)])
  b.fill(clip = clip)
  discard b.beginGroup(isolated = true)
  b.addItem(DrawItem(kind: dkGlyphs, box: rect))
  b.endGroup()
  let list = b.finish()
  let img = picture(list, list.shown([]), Pixel, 1)
  for kind in [dkImage, dkFill, dkGlyphs, dkGroupBegin, dkGroupEnd]:
    doAssert img.skipped[kind] == 1, "unsupported picked items are counted by kind"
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
  for x in [0'f32, 0.25]:
    b.polygon(
      [Point(x: x), Point(x: x + 0.5), Point(x: x + 0.5, y: 1), Point(x: x, y: 1)]
    )
  b.fill()
  doAssert abs(b.finish().area - 0.75) <= 0.5 / 255,
    "overlapping contours paint just once"

block unsupportedPaint:
  var b = initDrawBuilder(Page)
  b.polygon([Point(), Point(x: 1), Point(y: 1)])
  let path = b.endPath().int32
  let colour = b.addPaint(Paint())
  let pattern = b.addPaint(Paint(kind: pkTiling))
  b.addItem(DrawItem(kind: dkFill, data: path, paint: colour, blend: bmMultiply))
  b.addItem(DrawItem(kind: dkFill, data: path, paint: pattern))
  discard b.beginGroup(knockout = true)
  b.addItem(DrawItem(kind: dkFill, data: path, paint: colour))
  b.endGroup()
  let list = b.finish()
  let img = picture(list, list.shown([]), Pixel, 1)
  doAssert img.skipped[dkFill] == 3 and img.rgba[3] == 0, "unsupported paint is counted"

block bands:
  var b = initDrawBuilder(Page)
  for y in [0'f32, 0.75]:
    b.polygon(
      [Point(y: y), Point(x: 1, y: y), Point(x: 1, y: y + 0.25), Point(y: y + 0.25)]
    )
  b.fill()
  doAssert abs(b.finish().area - 0.5) <= 0.5 / 255,
    "one composite across a gap within a row"

  b = initDrawBuilder(Page)
  b.polygon([Point(), Point(x: 1, y: 1), Point(y: 1), Point(x: 1)])
  b.fill()
  doAssert abs(b.finish().area - 0.5) <= 0.5 / 255, "crossed edges split the band"

block farTile:
  var b = initDrawBuilder(Box(x0: -2e30, y0: -2e30, x1: 2e30, y1: 2e30))
  b.polygon(
    [Point(x: -1e30, y: -1e30), Point(x: 1e30, y: 1e30), Point(x: -1e30, y: 1e30)]
  )
  b.fill()
  let tile = PictureView(toPixels: [1.0, 0, 0, 1, -1, 0], width: 1, height: 1)
  doAssert b.finish().area(tile) == 0, "distant diagonal follows the tile origin"
