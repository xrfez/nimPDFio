## With the optional picture module absent, the public import fails.
## Disabled stroke dispatch loses cap area. Removing the pick margin, pen
## validation, mitre limit or dash validation fails below. So does
## widening a thin pen to a pixel, drawing its round caps without their area, taking
## the inner side of a wide pen's short turns past the centre, a pick margin that
## follows the mitre limit, and work that grows faster than the length of the lines.
## Inflating a thin pen changes the smooth ring. Inflating a wide pen by two
## pixels pushes tight turns past the width bound.
## Restoring the dash budget skips a 1024-pixel line and a finely digitised path.
## Stepping a fine pattern lets its phase affect the pixels. Treating coincident
## points as dash segments loses the round dot.
import std/[assertions, math, random]
import nimPDFio/[geometry, draw/list, draw/build, picture/picture]
import nimPDFio/picture/[coverage, stroke]

const
  Page = Box(x0: -100, y0: -100, x1: 100, y1: 100)
  View = PictureView(toPixels: IdentityMatrix, width: 16, height: 16)

proc stroke(
    b: var DrawBuilder,
    style: StrokeStyle,
    dashes: openArray[float32] = [],
    alpha = 1'f32,
) =
  b.addItem(
    DrawItem(
      kind: dkStroke,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [255'u8, 255, 255])),
      style: b.addStyle(style, dashes),
      alpha: alpha,
    )
  )

proc chain(
    points: openArray[Point],
    style: StrokeStyle,
    dashes: openArray[float32] = [],
    page = Page,
    alpha = 1'f32,
): DrawList =
  var b = initDrawBuilder(page)
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.stroke(style, dashes, alpha)
  result = b.finish()

proc render(list: DrawList, view = View): seq[byte] =
  picture(list, list.shown([]), view, view.width * view.height).rgba

proc alphaArea(rgba: openArray[byte]): float64 =
  for i in 0 ..< rgba.len div 4:
    result += rgba[4 * i + 3].float64 / 255

proc alphaArea(list: DrawList): float64 =
  list.render().alphaArea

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
  proc skipped(style: StrokeStyle, dashes: openArray[float32], points = Line): int =
    let l = chain(points, style, dashes)
    picture(l, l.shown([]), View, 256).skipped[dkStroke]

  doAssert skipped(StrokeStyle(width: 1, pen: [0'f32, 0, 0, 1]), []) == 1,
    "singular pen"
  doAssert skipped(StrokeStyle(width: 1), [8'f32, -1]) == 1, "negative dash"
  doAssert skipped(StrokeStyle(width: 1), [0'f32, 0], [Line[0], Line[0]]) == 1,
    "empty dash period"

block subpixelDashes:
  const
    WidePage = Box(x0: -1, y0: 0, x1: 1025, y1: 10)
    Points = [Point(y: 4), Point(x: 1024, y: 4)]
    Style = StrokeStyle(width: 2)
  let
    list = chain(Points, Style, [0.001'f32, 0.001], WidePage)
    view = PictureView(toPixels: IdentityMatrix, width: 1024, height: 8)
    img = picture(list, list.shown([]), view, 1024 * 8)
    solid = chain(Points, Style, page = WidePage).render(view)
    ratio = img.rgba.alphaArea / solid.alphaArea
  doAssert img.skipped[dkStroke] == 0 and abs(ratio - 0.5) <= 0.02,
    "fine dashes paint half of the solid stroke's ink"
  for x in [0, 512]:
    var tile = view
    tile.width = 512
    tile.toPixels[4] -= x.float64
    let small = list.render(tile)
    for row in 0 ..< view.height:
      let
        wholeAt = (row * view.width + x) * 4
        tileAt = row * tile.width * 4
        count = tile.width * 4
      doAssert img.rgba[wholeAt ..< wholeAt + count] == small[tileAt ..< tileAt + count],
        "fine dashes agree byte for byte in the whole view and both halves"

  # A line whose box meets the picture, but whose outline passes by it.
  let outside = chain(
    [Point(x: -50, y: 20), Point(x: 20, y: -50)],
    StrokeStyle(width: 1),
    [1e-30'f32, 1e-30],
  )
  let blank = picture(outside, outside.shown([]), View, 256)
  doAssert blank.rgba.alphaArea == 0 and blank.skipped[dkStroke] == 0,
    "a fine stroke outside the picture paints nothing"

block dashThreshold:
  const
    WidePage = Box(x0: 0, y0: 0, x1: 1000, y1: 10)
    Points = [Point(y: 4), Point(x: 1000, y: 4)]
    Style = StrokeStyle(width: 2)
    Pattern = [3'f32, 2]
  let
    solid = chain(Points, Style, page = WidePage)
    dashed = chain(Points, Style, Pattern, WidePage)
    phased = chain(Points, StrokeStyle(width: 2, dashPhase: 2), Pattern, WidePage)
  var ratios: array[2, float64]
  for i, scale in [0.18, 0.22]:
    let
      view = PictureView(toPixels: [scale, 0, 0, scale, 0, 2], width: 240, height: 5)
      pixels = dashed.render(view)
    ratios[i] = pixels.alphaArea / solid.render(view).alphaArea
    doAssert abs(ratios[i] - 0.6) <= 0.03,
      "dash ink stays near 60 percent across the threshold"
    doAssert (phased.render(view) == pixels) == (i == 0),
      "only dashes below the threshold lose their phase"
  doAssert abs(ratios[1] - ratios[0]) <= 0.03, "no ink jump at the dash threshold"

block dashCapInk:
  for cap, extra in [0.0, PI / 4, 1.0]:
    let
      style = StrokeStyle(width: 0.5, cap: cap.uint8)
      solid = chain(Line, style).alphaArea
      dashed = chain(Line, style, [0.2'f32, 0.7], alpha = 2).alphaArea
      want = (0.2 + style.width * extra) / 0.9
    doAssert abs(dashed / solid - want) <= 0.02,
      "fine dash ink includes cap area and starts with clamped alpha"
  let
    round = StrokeStyle(width: 2, cap: 1)
    solid = chain(Line, round, alpha = 0.4)
    dashed = chain(Line, round, [0'f32, 0.7], alpha = 0.4)
  doAssert dashed.render == solid.render,
    "fine round dashes cover at most the solid stroke"

block manyDashSegments:
  const Segments = 1_100_000
  var b = initDrawBuilder(Page)
  b.moveTo(Line[0])
  for i in 1 .. Segments:
    b.lineTo(Point(x: Line[0].x + 6 * i.float64 / Segments.float64, y: Line[0].y))
  b.stroke(StrokeStyle(width: 2), [3'f32, 2])
  let list = b.finish()
  for (x, width, ink) in [(0.0, 16, 8.0), (0.0, 8, 6.0), (8.0, 8, 2.0)]:
    let
      view = PictureView(toPixels: [1.0, 0, 0, 1, -x, 0], width: width, height: 16)
      img = picture(list, list.shown([]), view, width * 16)
    doAssert img.skipped[dkStroke] == 0 and abs(img.rgba.alphaArea - ink) <= 0.01,
      "a path of 1,100,000 short dashed segments is drawn in every view"

block coincidentDash:
  let
    points = [Line[0], Line[0]]
    round = StrokeStyle(width: 2, cap: 1, dashPhase: 4)
    dashed = chain(points, round, [3'f32, 2])
  doAssert dashed.render == chain(points, round).render,
    "coincident points in a dashed contour still draw a round dot"

block turningPen:
  let list = chain(
    [Point(x: 2, y: 4), Point(x: 12, y: 4), Point(x: 12, y: 12)],
    StrokeStyle(width: 1, pen: [2'f32, 0, 0, 0.25]),
  )
  let pixels = list.render()
  doAssert pixels[(4 * 16 + 4) * 4 + 3] == 32 and pixels[(9 * 16 + 12) * 4 + 3] == 255,
    "a stretched pen changes projected width at a turn"

func sampled(points: openArray[Point], style: StrokeStyle, x, y: int): float64 =
  ## The coverage of a pixel by 24 x 24 samples, in bytes. The turns have to be gentle:
  ## a disc stands for each join and is cut off with the line at its ends.
  const Samples = 24
  let
    r = style.width.float64 / 2
    beyond = [0.0, r, r][style.cap]
  func along(a, b: Point, px, py: float64): tuple[ahead, beside, length: float64] =
    let (dx, dy) = (b.x.float64 - a.x, b.y.float64 - a.y)
    result.length = hypot(dx, dy)
    result.ahead = ((px - a.x) * dx + (py - a.y) * dy) / result.length
    result.beside = abs((px - a.x) * dy - (py - a.y) * dx) / result.length

  for i in 0 ..< Samples * Samples:
    let
      px = x.float64 + ((i mod Samples).float64 + 0.5) / Samples
      py = y.float64 + ((i div Samples).float64 + 0.5) / Samples
      first = along(points[0], points[1], px, py)
      last = along(points[^2], points[^1], px, py)
    var inside = false
    if first.ahead >= -beyond and last.ahead <= last.length + beyond:
      if style.cap == 2:
        inside =
          (first.ahead <= 0 and first.beside <= r) or
          (last.ahead >= last.length and last.beside <= r)
      for j in 1 .. points.high:
        let s = along(points[j - 1], points[j], px, py)
        inside = inside or (s.beside <= r and s.ahead in 0.0 .. s.length)
      for j, p in points:
        if j in 1 ..< points.high or style.cap == 1:
          inside = inside or hypot(px - p.x, py - p.y) <= r
    result += inside.ord.float64 * 255 / (Samples * Samples)

block smoothRing:
  const
    Radius = 5.0
    Sides = 120
  var points: array[Sides, Point]
  for i in 0 ..< Sides:
    let angle = TAU * i.float64 / Sides.float64
    points[i] = Point(x: 8 + Radius * cos(angle), y: 8 + Radius * sin(angle))
  for width in [0.18'f32, 0.9, 1.5, 2, 3]:
    var b = initDrawBuilder(Page)
    b.moveTo(points[0])
    for i in 1 ..< Sides:
      b.lineTo(points[i])
    b.closePath()
    b.stroke(StrokeStyle(width: width, join: 1))
    let
      angle = PI / Sides.float64
      perimeter = 2 * Sides.float64 * Radius * sin(angle)
      # The outer corners are round and the inset corners are mitres.
      union = perimeter * width + (PI - Sides.float64 * tan(angle)) * (width / 2) ^ 2
    doAssert abs(b.finish().alphaArea - union) <= union * 0.01,
      "smooth ring ink stays within one percent of its union"

block tightTurns:
  const
    Start = 2.0
    Finish = 14.0
  var points = @[Point(x: Start, y: 7.4)]
  for i in 0 .. 60:
    points.add(Point(x: 3 + 0.16 * i.float32, y: 7.4 + 0.3 * float32(i mod 2)))
  points.add(Point(x: Finish, y: 7.4))
  for width in [1.5'f32, 2]:
    let
      style = StrokeStyle(width: width, cap: 1, join: 1)
      ink = chain(points, style).alphaArea
    var union = 0.0
    for y in 5 .. 10:
      for x in 0 ..< View.width:
        union += points.sampled(style, x, y) / 255
    doAssert ink >= union * 0.99, "tight turns keep at least 99 percent of the union"
    doAssert ink <= union + (Finish - Start),
      "tight turns gain at most a pixel of width"

block widths:
  # The rule for thin pens ends at one pixel. No width stands out on either side.
  var r = initRand(11)
  for width in [0.1'f32, 0.5, 0.9, 1.1, 2]:
    for cap in 0'u8 .. 2:
      for (count, step) in [(4, 3.0), (40, 0.25)]:
        var
          points = @[Point(x: 4, y: 7)]
          angle = r.rand(0.5)
        while points.len < count:
          points.add(
            Point(
              x: points[^1].x + step * cos(angle), y: points[^1].y + step * sin(angle)
            )
          )
          angle += r.rand(0.3) - 0.15
        let
          style = StrokeStyle(width: width, cap: cap, join: 1)
          rgba = chain(points, style).render
        for i in 0 ..< 256:
          let want = points.sampled(style, i mod 16, i div 16)
          doAssert abs(rgba[4 * i + 3].float64 - want) <= 10,
            "a pen covers its true width"

block thinPens:
  # Turns, caps and dots of a pen under a pixel keep their weight without a shape.
  let turn = [Point(x: 4, y: 8), Point(x: 10, y: 8), Point(x: 10, y: 3)]
  for (join, corner) in [(0'u8, 0.0), (1, PI / 16 - 0.25), (2, -0.125)]:
    let list = chain(turn, StrokeStyle(width: 0.8, join: join))
    doAssert abs(list.alphaArea - (8.8 + 0.64 * corner)) < 0.02, "area of a thin corner"
  let round = StrokeStyle(width: 0.8, cap: 1, join: 1)
  doAssert abs(chain(Line, round).alphaArea - (4.8 + 0.16 * PI)) < 0.02,
    "thin round caps keep their area"
  doAssert abs(chain([Line[0], Line[0]], round).alphaArea - 0.16 * PI) < 0.02,
    "a thin dot keeps its area"
  let back = chain([Line[0], Line[1], Point(x: 10, y: 7)], round)
  doAssert abs(back.alphaArea - (5.6 + 0.16 * PI + 0.64 * (PI / 16 - 0.25))) < 0.02

  # A wiggling line of short steps, where each joint overlaps its neighbours.
  var wiggle: seq[Point] = @[]
  for i in 0 .. 60:
    wiggle.add(Point(x: 3 + 0.16 * i.float32, y: 7.4 + 0.1 * float32(i mod 2)))
  let
    style = StrokeStyle(width: 0.9, join: 1)
    rgba = chain(wiggle, style).render
  for i in 0 ..< 256:
    doAssert abs(rgba[4 * i + 3].float64 - wiggle.sampled(style, i mod 16, i div 16)) <=
      30, "a dense line does not get darker at its joints"

block smallCircle:
  # The inner outline turns inside out and must not cut a hole.
  var points: seq[Point] = @[]
  for i in 0 .. 40:
    let angle = TAU * i.float64 / 40
    points.add(Point(x: 8 + 0.5 * cos(angle), y: 8 + 0.5 * sin(angle)))
  for join in 0'u8 .. 2:
    let list = chain(points, StrokeStyle(width: 8, join: join))
    doAssert abs(list.alphaArea - PI * 4.5 * 4.5) < 1.5,
      "a wide pen fills a small circle"

block closedPoint:
  proc dots(cap, join: uint8, closes: int, dashes: openArray[float32] = []): float64 =
    var b = initDrawBuilder(Page)
    b.moveTo(Point(x: 8, y: 8))
    for i in 0 ..< closes:
      b.closePath()
    b.stroke(StrokeStyle(width: 2, cap: cap, join: join), dashes)
    result = b.finish().alphaArea

  doAssert abs(dots(1, 0, 1) - PI) < 0.04, "a closed point with round caps is a dot"
  doAssert abs(dots(1, 0, 1, [3'f32, 1]) - PI) < 0.04, "whatever its dashes"
  doAssert dots(1, 0, 0) == 0, "a lone move paints nothing"
  doAssert dots(0, 1, 1) == 0 and dots(2, 1, 1) == 0, "other caps paint nothing"
  var b = initDrawBuilder(Page)
  b.moveTo(Point(x: 2, y: 2))
  b.lineTo(Point(x: 6, y: 2))
  b.closePath()
  b.closePath()
  b.stroke(StrokeStyle(width: 2, cap: 1, join: 2))
  doAssert abs(b.finish().alphaArea - 8) < 0.04, "a second close adds no dot"

block unboundedMitre:
  var view = View
  view.toPixels = [0.1, 0, 0, 0.1, 0, 0]
  let list = chain(Line, StrokeStyle(width: 2, miterLimit: 3e38))
  doAssert picture(list, list.shown([]), view, 256).skipped[dkStroke] == 0,
    "a mitre limit does not widen the search for items"

block hairlineCorners:
  # A mitre would reach five pixels beyond the box of this item.
  let
    list = chain(
      [Point(x: 1, y: 7), Point(x: 8, y: 8), Point(x: 1, y: 9)], StrokeStyle(width: 0)
    )
    whole = list.render
  for i in 0 ..< 256:
    let tile = PictureView(
      toPixels: [1.0, 0, 0, 1, -float64(i mod 16), -float64(i div 16)],
      width: 1,
      height: 1,
    )
    doAssert list.render(tile) == whole[4 * i ..< 4 * i + 4], "a hairline has no spikes"

block work:
  # Counted, not timed: rows, pixels and groups visited.
  proc steps(
      strokes: int, at = 0'f32, shape = 1'u8, dashes: openArray[float32] = []
  ): int =
    var
      b = initDrawBuilder(Page)
      r = initRand(3)
    for i in 0 ..< strokes:
      var p = Point(x: at + r.rand(64.0), y: r.rand(64.0))
      b.moveTo(p)
      for j in 0 ..< 6:
        p = Point(
          x: at + r.rand(64.0) * 0.1 + (p.x - at) * 0.9, y: p.y * 0.9 + r.rand(6.4)
        )
        b.lineTo(p)
    # One line on the left keeps the whole picture in the item's box.
    b.moveTo(Point(x: 1, y: 1))
    b.lineTo(Point(x: 1, y: 63))
    b.stroke(StrokeStyle(width: 0.7, cap: shape, join: 2 - shape), dashes)
    let list = b.finish()
    var
      c = initCoverage(64, 64, IdentityMatrix)
      s: Stroker
      points: seq[Vec] = @[]
      rgba = newSeq[byte](4 * 64 * 64)
    c.begin(list.items[0].box, Page)
    let ink = s.stroke(c, list, list.items[0], IdentityMatrix, 64, 64, points)
    c.paint(false, [0'u8, 0, 0], ink, rgba)
    result = c.steps

  let (few, many) = (steps(2_000), steps(20_000))
  doAssert many < 20_000 * 6 * 30, "a dense stroke costs a few steps for each segment"
  doAssert many < 11 * few, "and no more for each if there are ten times as many"
  doAssert steps(2_000, 70) < 300, "what lies right of the picture costs nothing"
  doAssert few.float64 < 1.2 * steps(2_000, shape = 0).float64,
    "round caps and joins of a thin pen cost next to nothing"
  for pattern in [[3'f32, 2], [0.001'f32, 0.001]]:
    let
      short = steps(2_000, dashes = pattern)
      long = steps(20_000, dashes = pattern)
    doAssert long > short and long < 11 * short,
      "work for visible and fine dashes grows linearly"

block longDashes:
  # A line of a million dashes, seen through tiles at its middle.
  var b = initDrawBuilder(Box(x0: -2e6, y0: -2e6, x1: 2e6, y1: 2e6))
  b.moveTo(Point(x: -1e6, y: -7e5))
  b.lineTo(Point(x: 1e6, y: 7e5))
  b.lineTo(Point(x: 1e6, y: 8e5))
  b.stroke(StrokeStyle(width: 1.5, cap: 1), [1.3'f32, 1.1])
  let
    list = b.finish()
    whole = list.render
  doAssert list.alphaArea > 10
  for i in 0 ..< 256:
    let tile = PictureView(
      toPixels: [1.0, 0, 0, 1, -float64(i mod 16), -float64(i div 16)],
      width: 1,
      height: 1,
    )
    doAssert list.render(tile) == whole[4 * i ..< 4 * i + 4],
      "a dash starts at the same place in every tile"
