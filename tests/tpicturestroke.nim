## With the optional picture module absent, the public import fails.
## Disabled stroke dispatch loses cap area. Removing the pick margin, pen
## validation, mitre limit, dash validation or dash budget fails below.
## Sharing one projected width across turns or subpaths loses the wider arm.
import std/[assertions, math]
import nimPDFio/[geometry, draw/list, draw/build, picture/picture]

const
  Page = Box(x0: -100, y0: -100, x1: 100, y1: 100)
  View = PictureView(toPixels: IdentityMatrix, width: 16, height: 16)

proc stroke(b: var DrawBuilder, style: StrokeStyle, dashes: openArray[float32] = []) =
  b.addItem(
    DrawItem(
      kind: dkStroke,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [255'u8, 255, 255])),
      style: b.addStyle(style, dashes),
    )
  )

proc chain(
    points: openArray[Point], style: StrokeStyle, dashes: openArray[float32] = []
): DrawList =
  var b = initDrawBuilder(Page)
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.stroke(style, dashes)
  result = b.finish()

proc render(list: DrawList, view = View): seq[byte] =
  picture(list, list.shown([]), view, view.width * view.height).rgba

proc alphaArea(list: DrawList): float64 =
  let rgba = list.render()
  for i in 0 ..< rgba.len div 4:
    result += rgba[4 * i + 3].float64 / 255

const Line = [Point(x: 4, y: 8), Point(x: 10, y: 8)]

block caps:
  for cap, expected in [12.0, 12 + PI, 16]:
    let list = chain(Line, StrokeStyle(width: 2, cap: cap.uint8))
    doAssert abs(list.alphaArea - expected) < 0.04, "area of butt, round or square cap"

block joins:
  let points = [Point(x: 4, y: 8), Point(x: 10, y: 8), Point(x: 10, y: 2)]
  for join, expected in [24.0, 23 + PI / 4, 23.5]:
    let list = chain(points, StrokeStyle(width: 2, join: join.uint8))
    doAssert abs(list.alphaArea - expected) < 0.04, "area of mitre, round or bevel join"
  doAssert chain(points, StrokeStyle(width: 2, miterLimit: 1)).render ==
    chain(points, StrokeStyle(width: 2, join: 2)).render,
    "mitre limit falls back to bevel"

block dashes:
  let phased = chain(Line, StrokeStyle(width: 2, dashPhase: 7), [8'f32, 2])
  doAssert abs(phased.alphaArea - 8) < 0.01,
    "dash longer than line wraps through its gap"
  doAssert phased.render ==
    chain(Line, StrokeStyle(width: 2, dashPhase: -3), [8'f32, 2]).render
  doAssert chain(Line, StrokeStyle(width: 2, dashPhase: 8), [1'f32, 2, 3]).render ==
    chain(Line, StrokeStyle(width: 2, dashPhase: 8), [1'f32, 2, 3, 1, 2, 3]).render
  doAssert chain(Line, StrokeStyle(width: 2, dashPhase: 2), [2'f32, 8]).alphaArea == 0

block penAndHairlines:
  doAssert abs(chain(Line, StrokeStyle(width: 2, pen: [3'f32, 0, 0, 2])).alphaArea - 24) <
    0.01
  doAssert abs(chain(Line, StrokeStyle(width: 0.25)).alphaArea - 1.5) < 0.03
  doAssert abs(chain(Line, StrokeStyle(width: 0)).alphaArea - 6) < 0.03
  let list = chain(Line, StrokeStyle(width: 0))
  let tile = PictureView(toPixels: [1.0, 0, 0, 1, -6, -7], width: 1, height: 1)
  doAssert list.render(tile)[3] == 128,
    "a hairline on the neighbouring tile contributes coverage"

block cuspAndLong:
  var b = initDrawBuilder(Page)
  b.moveTo(Point(x: 4, y: 8))
  b.cubicTo(Point(x: 20, y: 8), Point(x: 20, y: 8), Point(x: 4, y: 8))
  b.stroke(StrokeStyle(width: 2, join: 1))
  let rgba = b.finish().render()
  doAssert rgba[(7 * 16 + 11) * 4 + 3] == 255, "a reversing cubic keeps its excursion"

  b = initDrawBuilder(Page)
  b.moveTo(Line[0])
  for i in 1 ..< 1_000_000:
    b.lineTo(Point(x: float32(4 + 6 * i.float64 / 999_999), y: 8))
  b.stroke(StrokeStyle(width: 2))
  doAssert b.finish().render == chain(Line, StrokeStyle(width: 2)).render,
    "a million collinear points rasterize like one segment"

block outsideAndThin:
  let hair = chain([Point(x: 4, y: 7.75), Point(x: 10, y: 7.75)], StrokeStyle(width: 0))
  let tile = PictureView(toPixels: [1.0, 0, 0, 1, -6, -8], width: 1, height: 1)
  doAssert hair.render(tile)[3] == 64,
    "pick includes the hairline beyond the tile boundary"
  let thin = chain(Line, StrokeStyle(width: 0.25))
  doAssert thin.render(tile)[3] == 32, "subpixel width fades both rows"
  let far = chain([Point(x: -1e30, y: 8), Point(x: 1e30, y: 8)], StrokeStyle(width: 2))
  doAssert abs(far.alphaArea - 32) < 0.01, "distant endpoints span the view"
  let diagonal =
    chain([Point(x: -1e30, y: -1e30), Point(x: 1e30, y: 1e30)], StrokeStyle(width: 2))
  doAssert diagonal.render[(8 * 16 + 8) * 4 + 3] == 255,
    "offsets survive on a distant diagonal"

block closedAndDots:
  var b = initDrawBuilder(Page)
  b.moveTo(Point(x: 4, y: 4))
  b.lineTo(Point(x: 12, y: 4))
  b.lineTo(Point(x: 12, y: 12))
  b.lineTo(Point(x: 4, y: 12))
  b.closePath()
  b.stroke(StrokeStyle(width: 2), [40'f32, 3])
  doAssert abs(b.finish().alphaArea - 64) < 0.01, "closed dash has four joins"
  let dots = chain(Line, StrokeStyle(width: 2, cap: 1), [0'f32, 4])
  doAssert abs(dots.alphaArea - 2 * PI) < 0.06, "zero length round dashes are dots"
  let dot = chain([Line[0], Line[0]], StrokeStyle(width: 2, cap: 1))
  doAssert abs(dot.alphaArea - PI) < 0.04, "a zero length round stroke leaves a disk"

block strokeTiles:
  let pts = [Point(x: 1, y: 3), Point(x: 9, y: 5), Point(x: 6, y: 9)]
  let list =
    chain(pts, StrokeStyle(width: 2, cap: 1, join: 1, dashPhase: 0.3), [5'f32, 2])
  let view = PictureView(toPixels: [0.75, 0.5, 0.25, -1, 1, 10], width: 16, height: 16)
  let whole = list.render(view)
  for y in 0 .. 1:
    for x in 0 .. 1:
      var tile = view
      tile.width = 8
      tile.height = 8
      tile.toPixels[4] -= float64(x * 8)
      tile.toPixels[5] -= float64(y * 8)
      let small = list.render(tile)
      for row in 0 ..< 8:
        let pos = ((y * 8 + row) * 16 + x * 8) * 4
        doAssert whole[pos ..< pos + 32] == small[row * 32 ..< row * 32 + 32],
          "stroke tiles agree"

block penDirections:
  var b = initDrawBuilder(Page)
  b.moveTo(Point(x: 2, y: 4))
  b.lineTo(Point(x: 8, y: 4))
  b.moveTo(Point(x: 12, y: 6))
  b.lineTo(Point(x: 12, y: 12))
  b.stroke(StrokeStyle(width: 1, pen: [2'f32, 0, 0, 0.25]))
  let pixels = b.finish().render()
  doAssert pixels[(4 * 16 + 4) * 4 + 3] == 32 and pixels[(9 * 16 + 12) * 4 + 3] == 255,
    "a stretched pen preserves each subpath's projected width"

block invalidStyle:
  proc skipped(style: StrokeStyle, dashes: openArray[float32]): int =
    let l = chain(Line, style, dashes)
    picture(l, l.shown([]), View, 256).skipped[dkStroke]

  doAssert skipped(StrokeStyle(width: 1, pen: [0'f32, 0, 0, 1]), []) == 1,
    "singular pen"
  doAssert skipped(StrokeStyle(width: 1), [8'f32, -1]) == 1, "negative dash"
  doAssert skipped(StrokeStyle(width: 1), [0'f32, 0]) == 1, "empty dash period"
  doAssert skipped(StrokeStyle(width: 1), [0'f32, 0.00001]) == 1, "dash step limit"

block turningPen:
  let list = chain(
    [Point(x: 2, y: 4), Point(x: 12, y: 4), Point(x: 12, y: 12)],
    StrokeStyle(width: 1, pen: [2'f32, 0, 0, 0.25]),
  )
  let pixels = list.render()
  doAssert pixels[(4 * 16 + 4) * 4 + 3] == 32 and pixels[(9 * 16 + 12) * 4 + 3] == 255,
    "a stretched pen changes projected width at a turn"
