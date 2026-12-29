## Runs alone: every random dashed scene has to be drawn within fifty seconds.
## With the optional picture module absent, the public import fails.
## Disabled stroke dispatch loses cap area. Removing the pick margin, pen
## validation, mitre limit or dash validation fails below. So does
## widening a thin pen to a pixel, drawing its round caps without their area, taking
## the inner side of a wide pen's short turns past the centre, a pick margin that
## follows the mitre limit, and work that grows faster than the length of the lines.
## Inflating a thin pen changes the smooth ring. Inflating a wide pen by two
## pixels pushes tight turns past the width bound.
## Restoring the dash budget skips a 1024-pixel line and a finely digitised path.
## Treating coincident points as dash segments loses the round dot.
## A dashed stroke fails below when a pattern too fine to see is stepped, or is
## judged where the pen stretches it most; when a gap is closed under square or thin
## round caps; when a corner's caps are joined across the gap; when a closed contour
## is joined across a gap, or split though one dash covers it; when a zero dash at the
## phase is dropped; when the smaller stretch cancels; when dashes outside the tile are
## outlined, straight or bent, or judged by the widest reach; and when a square dot is left out or takes
## the direction of another line.
## The walk along a dashed stroke fails below without its limit, or with a limit that
## leaves out the contours; when a dash begins on the end of a line; when a dot is drawn
## on the end of an open line; when a tiny negative phase stays a whole period; when far
## dashes are not cut; when a dash in progress is dropped out of sight; when a mitre's
## tip is taken for out of sight; and when the place in the pattern is worked out for
## each tile instead of walked, which also never came to an end.
## The contour's rounding allowance fails below when it is left out of a closed seam,
## of a corner, or of the end of an open line. So does an allowance large enough to
## swallow the last gap of a whole-number line far from the origin, or to change the
## ink of a finely digitised line.
##
## Of lines under a pixel wide, each of these was broken alone, and the block named failed:
##
## thinStrength: the rule left out, one rule taken for another, a hairline faded
## thinDefault: another rule put first, or left out of `initPictureView`
## squeezedPens: the mirroring part of the pen left out, a mirrored pen taken for a turned
##   one, a pen that rounding makes flat taken for one that cannot be used
## thinMitres: the mitre limit kept, or lowered for the widest or the narrowest side alone
## thinDashes: dashes measured with the widened pen
import std/[assertions, math, monotimes, options, random, times]
import nimPDFio/[geometry, draw/list, draw/build, picture/picture]
from nimPDFio/doc/pages import PdfBox, PdfPage
import nimPDFio/picture/[blending, coverage, stroke]

const
  Page = Box(x0: -100, y0: -100, x1: 100, y1: 100)
  View = PictureView(toPixels: IdentityMatrix, width: 16, height: 16, thinLines: tlArea)
    ## By `tlArea` the ink of a thin line is its area, as that of a wide one is.

proc stroke(b: var DrawBuilder, style: StrokeStyle, dashes: openArray[float32] = []) =
  b.addItem(
    DrawItem(
      kind: dkStroke,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [255'u8, 255, 255])),
      style: b.addStyle(style, dashes),
      alpha: 1,
    )
  )

proc chain(
    points: openArray[Point],
    style: StrokeStyle,
    dashes: openArray[float32] = [],
    page = Page,
): DrawList =
  var b = initDrawBuilder(page)
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.stroke(style, dashes)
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
  doAssert thin.render(tile)[3] == 64,
    "a quarter of a pixel shows as a half, in two rows"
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
  doAssert img.skipped[dkStroke] == 0 and img.rgba == solid,
    "dashes too fine to see are the solid stroke"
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

block dashLimit:
  # Dashes and gaps of [3 2] average a quarter of a pixel at a scale of 0.1.
  const
    WidePage = Box(x0: 0, y0: 0, x1: 2000, y1: 40)
    Points = [Point(y: 20), Point(x: 2000, y: 20)]
    Style = StrokeStyle(width: 10)
  proc ink(dashes: openArray[float32], scale: float): tuple[share: float, same: bool] =
    let
      view = PictureView(toPixels: [scale, 0, 0, scale, 0, 0], width: 240, height: 5)
      solid = chain(Points, Style, page = WidePage).render(view)
      dashed = chain(Points, Style, dashes, WidePage).render(view)
    result = (dashed.alphaArea / solid.alphaArea, dashed == solid)

  # An odd count is the same pattern written twice.
  for pattern in [@[3'f32, 2], @[3'f32, 2, 3, 2], @[2.5'f32]]:
    doAssert ink(pattern, 0.09).same, "a pattern below the limit is drawn solid"
    let share = if pattern.len == 1: 0.5 else: 0.6
    doAssert abs(ink(pattern, 0.11).share - share) <= 0.02,
      "a pattern above the limit is drawn dash by dash"

block closedGaps:
  # A square hairline cap is half a device pixel. A page gap of 4 stays open.
  let
    hairView = PictureView(toPixels: IdentityMatrix, width: 48, height: 8)
    hair = StrokeStyle(width: 0, cap: 2)
    hairLine = [Point(y: 4), Point(x: 40, y: 4)]
    solidHair = chain(hairLine, hair).render(hairView).alphaArea
    openHair = chain(hairLine, hair, [4'f32, 4]).render(hairView).alphaArea
  doAssert openHair < solidHair * 0.75, "a hairline's square caps leave its gaps open"

  # Two thin round caps reach less than a page unit. A gap of 2 stays open.
  let
    thin = StrokeStyle(width: 0.8, cap: 1)
    thinLine = [Point(x: 4, y: 4), Point(x: 12, y: 4)]
  doAssert chain(thinLine, thin, [2'f32, 2]).alphaArea <
    chain(thinLine, thin).alphaArea - 1, "thin round caps leave a gap open"

  # Those of a wide one are discs, with a notch between them.
  let wide = chain(
    [Point(x: -96.5, y: 8), Point(x: 100, y: 8)],
    StrokeStyle(width: 12, cap: 1),
    [100'f32, 9],
  )
  doAssert wide.render[(2 * 16 + 8) * 4 + 3] == 0, "wide round caps close no gap"

  # The end of a line opens the gap it stops in, but not the one before.
  let square = StrokeStyle(width: 2, cap: 2)
  for (length, ink) in [(3.5'f32, 10.0), (4.5'f32, 13.0)]:
    let list = chain([Line[0], Point(x: 4 + length, y: 8)], square, [3'f32, 1])
    doAssert abs(list.alphaArea - ink) < 0.01, "a line ends with its last dash"
  let late = chain(Line, StrokeStyle(width: 2, cap: 2, dashPhase: 3), [3'f32, 1])
  doAssert abs(late.alphaArea - 14) < 0.01, "a gap never begins a line"

block openGapsAtCorners:
  # Square width 10, [35 10], through the corner at (50, 40). Viewers stop at x = 51.
  let
    cornerView = PictureView(toPixels: [1.0, 0, 0, 1, 0, -30], width: 96, height: 40)
    corner = chain(
        [Point(x: 10, y: 40), Point(x: 50, y: 40), Point(x: 10, y: 52)],
        StrokeStyle(width: 10, cap: 2),
        [35'f32, 10],
      )
      .render(cornerView)
  var maxX = -1
  for y in 0 ..< cornerView.height:
    for x in 0 ..< cornerView.width:
      if corner[(y * cornerView.width + x) * 4 + 3] > 0:
        maxX = max(maxX, x)
  doAssert maxX == 51, "caps across a gap do not invent a mitre"

  # Perimeter 32. One dash that covers it stays one outline; a gap at the seam does not.
  proc ring(dashes: openArray[float32], phase = 0.0): seq[byte] =
    var b = initDrawBuilder(Page)
    b.moveTo(Point(x: 5, y: 4))
    for p in [(12'f32, 4'f32), (12, 12), (4, 12), (4, 4)]:
      b.lineTo(Point(x: p[0], y: p[1]))
    b.closePath()
    b.stroke(StrokeStyle(width: 2, cap: 2, dashPhase: phase), dashes)
    result = b.finish().render()

  let solidRing = ring([])
  doAssert ring([40'f32, 1]) == solidRing,
    "one dash around a closed contour stays one outline"
  doAssert ring([40'f32, 1], -1e-20) == solidRing, "a phase just under zero is no phase"
  doAssert ring([30.5'f32, 1.5]).alphaArea < solidRing.alphaArea - 0.2,
    "a gap at the seam is not joined"

block dashFindings:
  # Phase 20 lands on the zero dash of [8 12 0 20]. Dropping it loses a 6 x 6 square.
  let phaseView = PictureView(toPixels: [1.0, 0, 0, 1, 6, -4], width: 96, height: 16)
  let phase = chain(
      [Point(y: 8), Point(x: 79, y: 8)],
      StrokeStyle(width: 6, cap: 2, dashPhase: 20),
      [8'f32, 12, 0, 20],
    )
    .render(phaseView)
  doAssert abs(phase.alphaArea - 240) < 1, "a zero dash at the phase is drawn"

  # |det| / widest. Cancellation used to turn this hairline solid (area 15).
  let hairView = PictureView(toPixels: IdentityMatrix, width: 4, height: 20)
  let hairLine = [Point(x: 1, y: 2), Point(x: 1, y: 17)]
  let
    stretched =
      chain(hairLine, StrokeStyle(width: 0, pen: [1e17'f32, 0, 0, 1]), [3'f32, 2])
    plain = chain(hairLine, StrokeStyle(width: 0), [3'f32, 2])
  doAssert abs(stretched.render(hairView).alphaArea - plain.render(hairView).alphaArea) <
    0.01, "the smaller stretch comes from the determinant"

  var hostile = newSeq[float32](100_000)
  for i in 0 ..< 99_999:
    hostile[i] = 0.000005
  hostile[^1] = 100_000
  let
    short = [Point(x: 8, y: 8), Point(x: 9, y: 8)]
    solid = chain(short, StrokeStyle(width: 1))
  doAssert abs(chain(short, StrokeStyle(width: 1), hostile).alphaArea - 0.25) < 0.01,
    "a pattern of many tiny dashes is drawn dash by dash"

  # The pattern counts once more for each contour, however short that is.
  proc repeated(contours: int, dashes: openArray[float32]): seq[byte] =
    var b = initDrawBuilder(Page)
    for i in 1 .. contours:
      let x = if i == contours: 8'f32 else: 80
      b.moveTo(Point(x: x, y: 8))
      b.lineTo(Point(x: x + 1, y: 8))
    b.stroke(StrokeStyle(width: 1), dashes)
    result = b.finish().render

  doAssert repeated(41, hostile) != solid.render and
    repeated(42, hostile) == solid.render,
    "a hostile pattern past the limit is drawn solid"

  proc drawn(list: DrawList): int =
    var
      c = initCoverage(64, 64, IdentityMatrix)
      s: Stroker
      points: seq[Vec] = @[]
    c.begin(c.under(list.items[0].box, 2))
    s.stroke(c, list, list.items[0], IdentityMatrix, 64, 64, points, tlVisible)
    result = s.drawn

  for k in [1'f32, 1e5]:
    let upright = chain(
      [Point(x: 8, y: -1e6), Point(x: 8, y: 1e6)],
      StrokeStyle(width: 1, cap: 2, pen: [k, 0, 0, 1], dashPhase: 300),
      [300'f32, 300],
      Box(x0: -1e7, y0: -1e7, x1: 1e7, y1: 1e7),
    )
    doAssert upright.drawn == 1,
      "dashes outside the tile are left out by each axis, not the widest reach"
  let stairs = [Point(x: 90, y: 8), Point(x: 95, y: 8), Point(x: 95, y: 13)]
  doAssert chain(stairs, StrokeStyle(width: 1), [7'f32, 1]).drawn == 0,
    "a dash that turns a corner outside the tile is left out"

block dashEnds:
  let round = StrokeStyle(width: 2, cap: 1)
  doAssert abs(chain(Line, round, [0'f32, 3]).alphaArea - 2 * PI) < 0.1,
    "no dot is drawn on the end of an open line"

  # The matrix makes some of these lines longer than their whole periods by an ulp.
  for i in 0 ..< 240:
    let
      scale = 1 + i.float / 100
      periods = 1 + i mod 4
      list = chain(
        [Point(x: 2, y: 2), Point(x: 2 + 5 * periods.float32, y: 2)], round, [3'f32, 2]
      )
      view = PictureView(toPixels: [scale, 0, 0, scale, 0, 0], width: 80, height: 16)
      ink = periods.float * (6 + PI) * scale * scale
    doAssert abs(list.render(view).alphaArea - ink) < 0.02 * ink,
      "no dash begins on the end of its line"

  # One dash longer than the line is the line, cut where numbers lose its width.
  let
    far = Box(x0: -1e19, y0: -1e19, x1: 1e19, y1: 1e19)
    ends = [Point(x: -1e18, y: -1e18), Point(x: 1e18, y: 1e18)]
    line = chain(ends, round, page = far).render
  doAssert line.alphaArea > 0 and chain(ends, round, [1e19'f32, 1], far).render == line,
    "a dash that reaches far out keeps its width"

block dashCount:
  # A grid of 100 lines, dashed over three fifths of their length.
  var b = initDrawBuilder(Box(x0: 0, y0: 0, x1: 400, y1: 400))
  for i in 0 ..< 100:
    b.moveTo(Point(x: 0, y: 4 * i.float32 + 2))
    b.lineTo(Point(x: 400, y: 4 * i.float32 + 2))
  b.stroke(StrokeStyle(width: 0.5), [3'f32, 2])
  let grid =
    PictureView(toPixels: IdentityMatrix, width: 400, height: 400, thinLines: tlArea)
  doAssert abs(b.finish().render(grid).alphaArea - 12_000) <= 120,
    "a grid of 16,000 dashes keeps its gaps"

  # [1 1] passes as many dashes and gaps as the line is long, and two more.
  proc long(length: float32, dashes: openArray[float32]): seq[byte] =
    chain(
      [Point(x: 0, y: 8), Point(x: length, y: 8)],
      StrokeStyle(width: 2),
      dashes,
      Box(x0: 0, y0: 0, x1: 1e7, y1: 16),
    ).render

  doAssert long(4_194_304, [1'f32, 1]) == long(4_194_304, []),
    "a line past the limit is solid"
  doAssert abs(long(4_194_302, [1'f32, 1]).alphaArea - 16) < 0.01,
    "a line at the limit is drawn dash by dash"

block squareDots:
  let
    long = [Point(x: -50, y: 8), Point(x: 50, y: 8)]
    square = StrokeStyle(width: 2, cap: 2)
  doAssert abs(chain(long, square, [0'f32, 4]).alphaArea - 16) < 0.01,
    "dashes without length show their square caps"

  # A contour that starts on a slope and ends on a level line, a dot at its seam.
  const Dot = Point(x: 4, y: 4)
  var b = initDrawBuilder(Page)
  b.moveTo(Dot)
  b.lineTo(Point(x: 34, y: 44))
  b.lineTo(Point(x: 34, y: 4))
  b.closePath()
  b.stroke(square, [0'f32, 31])
  let
    along = [Point(x: 3.4, y: 3.2), Point(x: 4.6, y: 4.8)]
    dots = b.finish().render()
    want = chain(along, StrokeStyle(width: 2)).render()
  for i in 0 ..< 256:
    doAssert abs(dots[4 * i + 3].int - want[4 * i + 3].int) <= 2,
      "a square dot points along the line it stands on"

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

proc steps(list: DrawList): int =
  ## The rows, pixels and groups visited for the first item in 64 x 64 pixels.
  var
    c = initCoverage(64, 64, IdentityMatrix)
    s: Stroker
    points: seq[Vec] = @[]
    rgba = newSeq[byte](4 * 64 * 64)
    mixer = Mixer()
  c.begin(c.under(list.items[0].box, 2))
  s.stroke(c, list, list.items[0], IdentityMatrix, 64, 64, points, tlVisible)
  c.paint(false, [0'u8, 0, 0], 1, rgba, mixer)
  result = c.steps

block work:
  # Counted, not timed.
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
    result = b.finish().steps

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

block fineDashWork:
  let upright = [Point(x: 8, y: 0), Point(x: 8, y: 16)]
  proc stretched(k: float32, dashes: openArray[float32]): DrawList =
    chain(upright, StrokeStyle(width: 1, pen: [k, 0, 0, 1 / k]), dashes)

  doAssert stretched(1e5, [3'f32, 2]).render == stretched(1e5, []).render,
    "a pattern too fine along its line is solid, however far the pen stretches it"
  doAssert stretched(1e5, [3'f32, 2]).steps <= stretched(1e2, [3'f32, 2]).steps,
    "and takes no more work"

  var many = newSeq[float32](100_000)
  for d in many.mitems:
    d = 1 / 100_000
  let style = StrokeStyle(width: 2)
  doAssert chain(Line, style, many).steps <= chain(Line, style, [0.5'f32, 0.5]).steps,
    "the count of numbers in a pattern adds no work"

block closedGapTiles:
  # A run broken in sight ends its sides elsewhere, which moves a few pixels by a byte.
  for i in 0 ..< 120:
    let
      slope = 0.31 + 0.017 * i.float
      list = chain(
        [Point(x: -90, y: 8 - 98 * slope), Point(x: 99, y: 8 + 91 * slope)],
        StrokeStyle(width: 9, cap: 2, dashPhase: 0.37 * i.float),
        [40'f32, 2],
      )
      whole = list.render
    for corner in 0 ..< 16:
      let
        (x, y) = (4 * (corner mod 4), 4 * (corner div 4))
        view =
          PictureView(toPixels: [1.0, 0, 0, 1, -x.float, -y.float], width: 4, height: 4)
        tile = list.render(view)
      for row in 0 ..< 4:
        let at = 4 * ((y + row) * 16 + x)
        doAssert whole[at ..< at + 16] == tile[16 * row ..< 16 * row + 16],
          "closed gaps look the same in every tile"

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
  for corner in 0 ..< 16:
    let
      (x, y) = (4 * (corner mod 4), 4 * (corner div 4))
      view =
        PictureView(toPixels: [1.0, 0, 0, 1, -x.float, -y.float], width: 4, height: 4)
      tile = list.render(view)
    for row in 0 ..< 4:
      let at = 4 * ((y + row) * 16 + x)
      doAssert whole[at ..< at + 16] == tile[16 * row ..< 16 * row + 16],
        "a dash starts at the same place in every tile"

type Scene = object
  list: DrawList
  toPixels: Matrix

proc tilesAgree(scene: Scene, width, height, side: int): bool =
  ## Whether square tiles show the same bytes as the whole picture.
  let whole = scene.list.render(
    PictureView(toPixels: scene.toPixels, width: width, height: height)
  )
  result = true
  for y in 0 ..< height div side:
    for x in 0 ..< width div side:
      var view = PictureView(toPixels: scene.toPixels, width: side, height: side)
      view.toPixels[4] -= float64(x * side)
      view.toPixels[5] -= float64(y * side)
      let tile = scene.list.render(view)
      for row in 0 ..< side:
        let at = 4 * ((y * side + row) * width + x * side)
        result =
          result and
          whole.toOpenArray(at, at + 4 * side - 1) ==
          tile.toOpenArray(4 * side * row, 4 * side * (row + 1) - 1)

proc randomPath(b: var DrawBuilder, r: var Rand, scale: float, wholeNumbers: bool) =
  ## Up to three contours in and around the picture, with coincident points, level and
  ## upright lines, curves and, in some paths, points far outside.
  proc coordinate(r: var Rand): float32 =
    let v = r.rand(-20.0 .. 120.0) / scale
    result =
      if wholeNumbers:
        round(v)
      else:
        v

  let far = r.rand(11)
  for contour in 0 .. r.rand(2):
    var last = Point(x: r.coordinate, y: r.coordinate)
    b.moveTo(last)
    for i in 0 .. r.rand(5):
      var p = Point(x: r.coordinate, y: r.coordinate)
      case r.rand(13)
      of 0:
        p = last
      of 1:
        p.y = last.y
      of 2:
        p.x = last.x
      else:
        discard
      if far == 0 and r.rand(2) == 0:
        p = Point(x: p.x * 1e3, y: p.y * 1e3)
      elif far == 1 and r.rand(4) == 0:
        p = Point(x: p.x * 1e4, y: p.y * 1e4 + 13)
      if r.rand(7) == 0:
        b.cubicTo(
          Point(x: r.coordinate, y: r.coordinate),
          Point(x: r.coordinate, y: r.coordinate),
          p,
        )
      else:
        b.lineTo(p)
      last = p
    if r.rand(2) == 0:
      b.closePath()

proc randomScene(seed: int, wholeNumbers: bool): Scene =
  ## Any path, pattern, phase and pen. Dashes and gaps of no length are common.
  var
    r = initRand(seed)
    b = initDrawBuilder(Box(x0: -3e7, y0: -3e7, x1: 3e7, y1: 3e7))
  let
    s = r.sample([0.5, 1.0, 1.3, 2.0, 3.7])
    x =
      if wholeNumbers:
        r.rand(8).float
      else:
        r.rand(8.0)
    y =
      if wholeNumbers:
        r.rand(8).float
      else:
        r.rand(8.0)
  result.toPixels =
    case r.rand(9)
    of 0:
      [0.0, s, -s, 0, 90 + x, y]
    of 1:
      [s, 0.0, 0, -s, x, 90 + y]
    of 2:
      [s * 0.8, s * 0.6, -s * 0.6, s * 0.8, 40 + x, y - 20]
    else:
      [s, 0.0, 0, s, x, y]
  b.randomPath(r, s, wholeNumbers)
  var dashes: seq[float32] = @[]
  for i in 0 .. r.rand(4):
    dashes.add(
      if wholeNumbers:
        r.sample([0'f32, 0, 1, 2, 3, 5, 8, 26])
      else:
        r.sample([0'f32, 0, 0.5, 1, 3, 8, 13.7, 26, 40.25])
    )
  if sum(dashes) == 0:
    dashes[0] = 3
  let style = StrokeStyle(
    width: r.sample([0'f32, 0.4, 1, 2, 3, 6, 11]),
    pen: r.sample(
      [
        [1'f32, 0, 0, 1],
        [1'f32, 0, 0, 1],
        [2'f32, 0, 0, 0.5],
        [1'f32, 0.5, -0.3, 1.2],
        [1'f32, 0, 0, -1],
      ]
    ),
    miterLimit: r.sample([1'f32, 2, 10, 30]),
    cap: r.rand(2).uint8,
    join: r.rand(2).uint8,
    dashPhase:
      r.sample([0'f32, sum(dashes), dashes[0], -r.rand(50.0), r.rand(60.0), 1000.5]),
  )
  b.stroke(style, dashes)
  result.list = b.finish()

proc cornerScene(seed: int): Scene =
  ## Level and upright lines of whole periods, so that corners fall on ends of dashes.
  var
    r = initRand(seed)
    b = initDrawBuilder(Box(x0: -1e4, y0: -1e4, x1: 1e4, y1: 1e4))
    at = Point(x: r.rand(-8 .. 8).float32, y: r.rand(-8 .. 8).float32)
  let
    s = r.sample([0.7, 1.1, 1.3, 1.7, 2.3])
    turn =
      if r.rand(2) == 0:
        0.0
      else:
        r.rand(TAU)
    unit = r.sample([2.5, 5, 10])
  result.toPixels = [
    s * cos(turn),
    s * sin(turn),
    -s * sin(turn),
    s * cos(turn),
    48 + r.rand(8.0),
    48 + r.rand(8.0),
  ]
  b.moveTo(at)
  for i in 0 .. r.rand(3 .. 14):
    let step = unit * r.rand(1 .. 6).float * r.sample([-1.0, 1])
    if i mod 2 == 0:
      at.x += step
    else:
      at.y += step
    b.lineTo(at)
  b.stroke(
    StrokeStyle(
      width: r.sample([1'f32, 2, 3]),
      cap: r.rand(2).uint8,
      join: r.rand(2).uint8,
      dashPhase: r.sample([0'f32, 2.5, 5, 10]),
    ),
    r.sample(
      [@[3'f32, 2], @[2.5'f32, 2.5], @[5'f32], @[1'f32, 4], @[0'f32, 5], @[4'f32, 1]]
    ),
  )
  result.list = b.finish()

block dashAllowance:
  ## A turned line of whole periods, through the builder, at the failing view scale.
  const
    ViewScale = 1.5
    S2 = ViewScale * ViewScale
    UserLine = [(0.0, 0.0), (20.0, 0.0)]
    Rect = [(0.0, 0.0), (20.0, 0.0), (20.0, 8.0), (0.0, 8.0)]
    Near = [0.0, 1000.0]

  proc turnedInk(
      user: openArray[(float64, float64)],
      closed: bool,
      deg: int,
      place, scale: float64,
      style: StrokeStyle,
      dashes: openArray[float32],
  ): float64 =
    let
      t = degToRad(deg.float64)
      cs = cos(t)
      sn = sin(t)
      ox = place * (cs + sn) + 10
      oy = place * (cs - sn) + 10
    var
      pts: seq[Point] = @[]
      lo = Point(x: float32(Inf), y: float32(Inf))
    for (ux, uy) in user:
      let
        x = ux + ox
        y = uy + oy
      pts.add Point(x: float32(cs * x - sn * y), y: float32(sn * x + cs * y))
      lo = Point(x: min(lo.x, pts[^1].x), y: min(lo.y, pts[^1].y))
    var
      b =
        initDrawBuilder(Box(x0: lo.x - 50, y0: lo.y - 50, x1: lo.x + 50, y1: lo.y + 50))
      turned = style
    turned.pen = [float32(cs), float32(sn), float32(-sn), float32(cs)]
    b.moveTo(pts[0])
    for i in 1 ..< pts.len:
      b.lineTo(pts[i])
    if closed:
      b.closePath()
    b.stroke(turned, dashes)
    let
      drawing = b.finish()
      side = max(80, int(scale * 40) + 8)
      view = PictureView(
        toPixels: [
          scale, 0, 0, scale, -scale * (float64(lo.x) - 8), -scale * (float64(lo.y) - 8)
        ],
        width: side,
        height: side,
      )
    result = drawing.render(view).alphaArea

  template overTurns(places: openArray[float64], note: string, wrong: untyped) =
    for place {.inject.} in places:
      var bad = 0
      for deg {.inject.} in 0 .. 90:
        if wrong:
          inc bad
      doAssert bad == 0, note & " at " & $int(place) & ": " & $bad & " of 91"

  overTurns(
    [0.0, 1000.0, 5_000_000.0], "a closed dash of the contour's length is joined"
  ):
    let
      dashed =
        turnedInk(Rect, true, deg, place, ViewScale, StrokeStyle(width: 1.5), [56'f32])
      solid = turnedInk(Rect, true, deg, place, ViewScale, StrokeStyle(width: 1.5), [])
    abs(dashed - solid) > 0.3

  overTurns(Near, "no fifth dot on an open line"):
    let ink = turnedInk(
      UserLine, false, deg, place, ViewScale, StrokeStyle(width: 2, cap: 1), [3'f32, 2]
    )
    abs(ink / (4 * (6 + PI) * S2) - 1) > 0.02

  overTurns(Near, "a dash that ends on a corner does not turn it"):
    let ink =
      turnedInk(Rect, true, deg, place, ViewScale, StrokeStyle(width: 1.5), [4'f32])
    abs(ink - 7 * 4 * 1.5 * S2) > 0.5

  overTurns(Near, "an open dotted line has five dots"):
    let ink = turnedInk(
      UserLine, false, deg, place, ViewScale, StrokeStyle(width: 2, cap: 1), [0'f32, 4]
    )
    abs(ink / (5 * PI * S2) - 1) > 0.03

  let far = turnedInk(
    UserLine, false, 0, 5_000_000, ViewScale, StrokeStyle(width: 2, cap: 1), [3'f32, 2]
  )
  doAssert abs(far / (4 * (6 + PI) * S2) - 1) <= 0.02,
    "a whole-number line far from the origin keeps its last gap"
  var fine: seq[(float64, float64)] = @[]
  for i in 0 .. 800:
    fine.add((i.float64 * 0.025, 0.0))
  let digitised =
    turnedInk(fine, false, 0, 10_000, ViewScale, StrokeStyle(width: 1), [3'f32, 2])
  doAssert abs(digitised / (12 * S2) - 1) <= 0.01,
    "a finely digitised line far out keeps its pattern"
  doAssert abs(
    chain(
      [Point(x: 8, y: 8), Point(x: 8, y: 8)], StrokeStyle(width: 2, cap: 1), [0'f32, 4]
    ).alphaArea - PI
  ) < 0.04, "a line that is a single point keeps its dot"

block dashTiles:
  const
    Seeds = 300
    MostTime = initDuration(seconds = 50) # On the clock: the steps are the hot loop.
  type Maker = enum
    anywhere
    wholeNumbers
    cornersOnDashEnds

  for maker in Maker:
    for seed in 1 .. Seeds:
      let
        scene =
          case maker
          of anywhere:
            randomScene(seed, wholeNumbers = false)
          of wholeNumbers:
            randomScene(seed, wholeNumbers = true)
          of cornersOnDashEnds:
            cornerScene(seed)
        start = getMonoTime()
        agree = scene.tilesAgree(96, 96, 32)
      doAssert agree, "tiles equal the whole picture: " & $maker & " " & $seed
      doAssert getMonoTime() - start < MostTime,
        "a dashed scene is drawn in time: " & $maker & " " & $seed

block dashWalk:
  # A pattern without gaps, round a path whose lines leave the picture.
  let
    start = getMonoTime()
    noGaps = Scene(
      toPixels: IdentityMatrix,
      list: chain(
        [
          Point(x: 1, y: 27),
          Point(x: 100, y: 27),
          Point(x: 130, y: 42.2),
          Point(x: 90, y: 51.2),
          Point(x: 1, y: 42.2),
        ],
        StrokeStyle(width: 1),
        [6'f32, 0],
        Box(x0: 0, y0: 0, x1: 200, y1: 100),
      ),
    )
  doAssert noGaps.tilesAgree(32, 64, 16) and
    getMonoTime() - start < initDuration(seconds = 50), "a pattern without gaps ends"
  doAssert abs(
    noGaps.list.render(PictureView(toPixels: IdentityMatrix, width: 32, height: 64)).alphaArea -
      62
  ) < 1, "and is drawn"

  # Both corners fall on the end of a gap, out of sight of the tile the path returns to.
  for cap in 1'u8 .. 2:
    let returning = Scene(
      toPixels: [1.1, 0, 0, 1.1, 0, 0],
      list: chain(
        [Point(x: 2, y: 2), Point(x: 32, y: 2), Point(x: 32, y: 17), Point(x: 2, y: 17)],
        StrokeStyle(width: 2, cap: cap),
        [3'f32, 2],
      ),
    )
    doAssert returning.tilesAgree(32, 32, 16), "a path comes back at the same dash"

  # The tip of a mitre is seen, but neither of its lines.
  let
    sharp = [Point(x: 60, y: 2), Point(x: 24, y: 8), Point(x: 60, y: 14)]
    solid = chain(sharp, StrokeStyle(width: 6, miterLimit: 10)).render
  doAssert solid.alphaArea > 10 and
    chain(sharp, StrokeStyle(width: 6, miterLimit: 10, dashPhase: 20), [200'f32, 5]).render ==
    solid, "a dash turns a corner out of sight"

func shown(rule: ThinLines, width: float): float =
  ## How strong a line looks that is `width` pixels wide.
  if width == 0:
    1.0
  elif width >= 1 or rule == tlArea:
    width
  elif rule == tlFull:
    1.0
  else:
    sqrt(width)

const
  LineLength = 60.0
  Loose = 0.011
    ## Each pixel is rounded to one part in 255, and a line lies on up to three.

proc inkOfLine(
    style: StrokeStyle,
    degrees: float,
    rule: ThinLines,
    scale = 1.0,
    turn = 0.0,
    squeeze = 1.0,
    dashes: openArray[float32] = [],
): float =
  ## The ink for each pixel of length of a line that lies at an angle in the picture. The
  ## page is turned by `turn` degrees under it, and its height is then squeezed.
  let
    (dir, page) = (degToRad(degrees), degToRad(turn))
    m: Matrix = [
      scale * cos(page),
      scale * squeeze * sin(page),
      -scale * sin(page),
      scale * squeeze * cos(page),
      50.0,
      50.0,
    ]
    back = m.inverse.get
    (x, y) = (0.5 * LineLength * cos(dir), 0.5 * LineLength * sin(dir))
    list = chain(
      [back.apply(50 - x, 50.3 - y), back.apply(50 + x, 50.3 + y)],
      style,
      dashes,
      Box(x0: -1e6, y0: -1e6, x1: 1e6, y1: 1e6),
    )
    view = PictureView(toPixels: m, width: 100, height: 100, thinLines: rule)
    drawn = picture(list, list.shown([]), view, 10_000)
  doAssert drawn.skipped[dkStroke] == 0
  result = drawn.rgba.alphaArea / LineLength

template checkInk(ink, expected: float, what: untyped) =
  let (got, wanted) = (ink, expected)
  doAssert abs(got - wanted) < Loose, $what & ": " & $got & ", not " & $wanted

block thinStrength:
  const Widths = [
    0.0, 0.01, 0.02, 0.05, 0.08, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35, 0.4, 0.5, 0.6, 0.7,
    0.8, 0.9, 1, 1.5, 2,
  ]
  for rule in ThinLines:
    for width in Widths:
      for degrees in [0.0, 10, 45]:
        checkInk(
          inkOfLine(StrokeStyle(width: width.float32), degrees, rule),
          rule.shown(width),
          (rule, width, degrees),
        )

block thinScales:
  # Only the width in pixels counts, not how the page comes to it.
  for rule in ThinLines:
    for scale in [0.01, 0.1, 0.5, 1, 7, 100]:
      for turn in [0.0, 30, 90]:
        checkInk(
          inkOfLine(StrokeStyle(width: float32(0.3 / scale)), 10, rule, scale, turn),
          rule.shown(0.3),
          (rule, scale, turn),
        )
    # A view that squeezes the page: the line is thin although its pen is not.
    checkInk(
      inkOfLine(StrokeStyle(width: 2), 0, rule, squeeze = 0.1),
      rule.shown(0.2),
      (rule, "squeezed view"),
    )

block thinDefault:
  let page = PdfPage(cropBox: PdfBox(right: 16, top: 16), userUnit: 1)
  doAssert PictureView(width: 16).thinLines == tlVisible, "a view made by hand"
  doAssert page.initPictureView.thinLines == tlVisible
  for rule in ThinLines:
    doAssert page.initPictureView(thinLines = rule).thinLines == rule

block squeezedPens:
  # Pens that are wide along one direction and narrow across it, seen along both.
  for rule in ThinLines:
    for turn in [0.0, 25, 90, 160]:
      let (c, s) = (cos(degToRad(turn)), sin(degToRad(turn)))
      for squeeze in [0.01, -0.01, 0.3, -1, 1]:
        for width in [0.5, 2]:
          let style = StrokeStyle(
            width: width.float32,
            pen: [c.float32, s.float32, float32(-squeeze * s), float32(squeeze * c)],
          )
          checkInk(
            inkOfLine(style, turn, rule),
            rule.shown(width * abs(squeeze)),
            (rule, turn, squeeze, width, "narrow"),
          )
          checkInk(
            inkOfLine(style, turn + 90, rule),
            rule.shown(width),
            (rule, turn, squeeze, width, "wide"),
          )
    # Widened, the narrow side of this pen is lost in the rounding of the wide one.
    let flat = StrokeStyle(width: 1, pen: [20'f32, 0, 0, 1e-37])
    checkInk(inkOfLine(flat, 90, rule), 20.0, (rule, "flat pen"))

block thinDashes:
  # Dashes keep their lengths on the page, however wide the pen is painted.
  for rule in ThinLines:
    for pattern in [[0.4'f32, 0.4], [0.7'f32, 0.5], [3'f32, 3], [5'f32, 1]]:
      for degrees in [0.0, 10]:
        checkInk(
          inkOfLine(StrokeStyle(width: 0.1), degrees, rule, dashes = pattern),
          rule.shown(0.1) * float(pattern[0] / (pattern[0] + pattern[1])),
          (rule, pattern, degrees),
        )

block thinUnder:
  # What lies around a line changes nothing about its strength.
  type Around = enum
    Alone
    Clipped
    HalfClear
    Grouped

  for rule in ThinLines:
    for around in Around:
      var
        b = initDrawBuilder(Page)
        clip = WholePage
      case around
      of Clipped:
        b.moveTo(Point(x: 7, y: 0))
        b.lineTo(Point(x: 16, y: 0))
        b.lineTo(Point(x: 16, y: 16))
        b.lineTo(Point(x: 7, y: 16))
        b.closePath()
        clip = b.addPathClip(WholePage, b.endPath())
      of Grouped:
        clip = b.beginGroup(alpha = 0.5)
      else:
        discard
      b.moveTo(Line[0])
      b.lineTo(Line[1])
      b.addItem(
        DrawItem(
          kind: dkStroke,
          data: b.endPath().int32,
          clip: clip,
          paint: b.addPaint(Paint(rgb: [255'u8, 255, 255])),
          style: b.addStyle(StrokeStyle(width: 0.25)),
          alpha: if around == HalfClear: 0.5 else: 1,
        )
      )
      if around == Grouped:
        b.endGroup()
      var view = View
      view.thinLines = rule
      let ink = b.finish().render(view).alphaArea / 6
      checkInk(
        ink, rule.shown(0.25) * (if around == Alone: 1.0 else: 0.5), (rule, around)
      )

proc tilesAgree(list: DrawList, whole: PictureView): bool =
  ## Whether every pixel, painted as a tile of its own, is that of the whole picture.
  let rgba = list.render(whole)
  result = true
  for i in 0 ..< whole.width * whole.height:
    var tile = whole
    (tile.width, tile.height) = (1, 1)
    tile.toPixels[4] -= float64(i mod whole.width)
    tile.toPixels[5] -= float64(i div whole.width)
    result = result and list.render(tile) == rgba[4 * i ..< 4 * i + 4]

block thinMitres:
  # Tips so sharp that those of the widened pen would reach pixels beyond the item's box, by
  # which a tile finds it.
  proc tips(ends: array[3, Point], limit, width: float32, squeeze = 1.0): bool =
    ## Whether the tiles agree for every rule, in a view that squeezes the page's height.
    let list = chain(ends, StrokeStyle(width: width, miterLimit: limit))
    result = true
    for rule in ThinLines:
      let view = PictureView(
        toPixels: [1.0, 0, 0, squeeze, 0, 8], width: 16, height: 16, thinLines: rule
      )
      result = result and list.tilesAgree(view)

  for limit in [10'f32, 30, 100]:
    for width in [0.05'f32, 0.1, 0.25, 0.5]:
      let ends = [Point(x: 1, y: -0.3), Point(x: 8, y: 0), Point(x: 1, y: 0.3)]
      doAssert ends.tips(limit, width), $(limit, width)
  # Here the narrow side of the pen alone limits the mitre, and there the wide side.
  let
    upwards = [Point(x: 7.5, y: -70), Point(x: 8, y: 0), Point(x: 8.5, y: -70)]
    across = [Point(x: 1, y: -1.8), Point(x: 8, y: 0), Point(x: 1, y: 1.8)]
  doAssert upwards.tips(30, 0.5, squeeze = 0.1), "a tip along the narrow side"
  doAssert across.tips(30, 0.05, squeeze = 0.02), "a tip along the wide side"
