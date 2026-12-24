## Clips of any shape in a page picture. Without clipmask.nim every path clip is counted
## as skipped and the first block fails.
## Multiplying the clips of a chain, a hard mask edge, the wrong fill rule, a soft rectangle, and a rectangle that vanishes when thin fail below. So do
## a rectangle that takes a pixel for a rounding error, one that shows beside the page, a
## mask worked out for each item, one kept past its bound, the wrong one let go, a chain
## started from the wrong mask, a clip that depends on the tile, a clip of text or a path
## that the list lacks when it is not counted, and a mask that does not fit.
## curveBytes fails when a stretch of a curve left of the frame is left out like one above
## it, when one outside a clip at an angle is left out, or one that passes a side of the
## square that pixel coordinates can hold. Its angled clip also fails when a curve
## wholly to either side of the frame is walked step by step. Its last path fails
## without the capacity check for batches of vertices. curveWork fails when every
## step of every curve is worked out.
## The turned rectangle fails without edge cutting. curveBytes fails when distant
## vertices are passed directly to the pixel edge loop.
import std/[assertions, math, random]
import nimPDFio/[geometry, draw/list, draw/build, picture/picture]
import nimPDFio/picture/[clipmask, coverage]

const
  Size = 150
  Tile = 64
  Page = Box(x0: -1000, y0: -1000, x1: 1000, y1: 1000)
  View = PictureView(toPixels: IdentityMatrix, width: Size, height: Size)
  Turned =
    PictureView(toPixels: [0.8, 0.6, -0.6, 0.8, 47.3, -31.6], width: Size, height: Size)

type Shape = seq[seq[Point]] ## Closed contours.

func at(x, y: float64): Point =
  Point(x: x.float32, y: y.float32)

func rect(x0, y0, x1, y1: float64): seq[Point] =
  @[at(x0, y0), at(x1, y0), at(x1, y1), at(x0, y1)]

func star(): seq[Point] =
  ## Its middle has the winding number two.
  for i in 0 .. 4:
    let angle = 4 * PI * i.float64 / 5
    result.add(at(75 + 60 * cos(angle), 75 + 60 * sin(angle)))

const
  Triangle = @[at(20.3, 15.2), at(130.7, 60.1), at(40.4, 128.9)]
  Diamond = @[at(75, 20.5), at(129.5, 75), at(75, 129.5), at(20.5, 75)]
  Square = rect(20.5, 20.5, 129.5, 129.5)
  Hole = rect(50.25, 50.25, 99.75, 99.75)
  Backwards = @[Hole[3], Hole[2], Hole[1], Hole[0]]

proc add(b: var DrawBuilder, shape: Shape, close = true) =
  for points in shape:
    b.moveTo(points[0])
    for i in 1 ..< points.len:
      b.lineTo(points[i])
    if close:
      b.closePath()

proc addCircle(b: var DrawBuilder, x, y, r: float64) =
  const K = 0.5522847498
  func on(a, c: float64): Point =
    at(x + r * a, y + r * c)

  b.moveTo(on(1, 0))
  b.cubicTo(on(1, K), on(K, 1), on(0, 1))
  b.cubicTo(on(-K, 1), on(-1, K), on(-1, 0))
  b.cubicTo(on(-1, -K), on(-K, -1), on(0, -1))
  b.cubicTo(on(K, -1), on(1, -K), on(1, 0))
  b.closePath()

proc fill(b: var DrawBuilder, clip = WholePage, evenOdd = false, alpha = 1'f32) =
  b.addItem(
    DrawItem(
      kind: dkFill,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [255'u8, 100, 0])),
      evenOdd: evenOdd,
      alpha: alpha,
      clip: clip,
    )
  )

proc flood(b: var DrawBuilder, clip: ClipId, alpha = 1'f32) =
  ## Fill far more than the picture through a clip.
  b.add(@[rect(-900, -900, 900, 900)])
  b.fill(clip, alpha = alpha)

proc clip(
    b: var DrawBuilder, shape: Shape, parent = WholePage, evenOdd = false, close = true
): ClipId =
  b.add(shape, close)
  b.addPathClip(parent, b.endPath(), evenOdd)

func alpha(rgba: openArray[byte], x, y: int, width = Size): int =
  rgba[4 * (y * width + x) + 3].int

proc checkTiles(list: DrawList, whole: Picture, view: PictureView) =
  for top in countup(0, view.height - 1, Tile):
    for left in countup(0, view.width - 1, Tile):
      var tile = view
      tile.width = min(Tile, view.width - left)
      tile.height = min(Tile, view.height - top)
      tile.toPixels[4] -= left.float64
      tile.toPixels[5] -= top.float64
      let part = picture(list, list.shown([]), tile, Tile * Tile)
      for y in 0 ..< tile.height:
        let
          first = 4 * ((top + y) * view.width + left)
          row = 4 * y * tile.width
        doAssert part.rgba.toOpenArray(row, row + 4 * tile.width - 1) ==
          whole.rgba.toOpenArray(first, first + 4 * tile.width - 1),
          "a tile is its part of the whole"

proc draw(list: DrawList, view = View): seq[byte] =
  ## The picture, which also has to come out the same in tiles, with nothing skipped.
  let img = picture(list, list.shown([]), view, view.width * view.height)
  doAssert img.skipped == default(typeof(img.skipped)), "a path clip is painted"
  checkTiles(list, img, view)
  result = img.rgba

proc flooded(b: sink DrawBuilder, clip: ClipId, view = View): seq[byte] =
  b.flood(clip)
  result = b.finish().draw(view)

proc through(shape: Shape, evenOdd = false, view = View, close = true): seq[byte] =
  var b = initDrawBuilder(Page)
  let id = b.clip(shape, evenOdd = evenOdd, close = close)
  result = flooded(b, id, view)

proc filled(shape: Shape, evenOdd = false, view = View): seq[byte] =
  var b = initDrawBuilder(Page)
  b.add(shape)
  b.fill(evenOdd = evenOdd)
  result = b.finish().draw(view)

func isBlank(rgba: openArray[byte]): bool =
  result = true
  for value in rgba:
    result = result and value == 0

func smaller(a, b: seq[byte]): seq[byte] =
  ## The smaller coverage. Both are of one opaque colour.
  for i in 0 ..< a.len:
    result.add(min(a[i], b[i]))

block sameAsTheFill:
  for view in [View, Turned]:
    var
      clipped = initDrawBuilder(Page)
      plain = initDrawBuilder(Page)
    clipped.addCircle(75, 75, 60.3)
    plain.addCircle(75, 75, 60.3)
    let circle = clipped.addPathClip(WholePage, clipped.endPath())
    plain.fill()
    let fill = plain.finish().draw(view)
    doAssert flooded(clipped, circle, view) == fill, "a circle is as soft as its fill"
    var soft = 0
    for i in 0 ..< Size * Size:
      soft += ord(fill[4 * i + 3] in 1'u8 .. 254'u8)
    doAssert soft > 100, "the edge of a circle is soft"
    doAssert through(@[Diamond], view = view) == filled(@[Diamond], view = view),
      "a turned square is as soft as its fill"

block rules:
  for shape in [@[star()], @[Square, Hole], @[Square, Backwards]]:
    for evenOdd in [false, true]:
      doAssert through(shape, evenOdd) == filled(shape, evenOdd),
        "a clip has the rule of its own"
  doAssert through(@[star()]).alpha(75, 75) == 255
  doAssert through(@[star()], evenOdd = true).alpha(75, 75) == 0
  doAssert through(@[Square, Hole]).alpha(75, 75) == 255
  doAssert through(@[Square, Backwards]).alpha(75, 75) == 0

block repeated:
  for shape in [Diamond, Triangle]:
    let once = through(@[shape])
    for count in [2, 5]:
      var
        b = initDrawBuilder(Page)
        id = WholePage
      for i in 0 ..< count:
        id = b.clip(@[shape], id)
      doAssert flooded(b, id) == once, "the same clip again changes nothing"

block opacity:
  # Half a pixel under half a pixel of clip leaves a quarter, and the opacity halves it.
  let half = rect(10, 10, 20.5, 20)
  for (alpha, want) in [(1'f32, 64), (0.5'f32, 32)]:
    var b = initDrawBuilder(Page)
    let id = b.clip(@[half])
    b.add(@[half])
    b.fill(id, alpha = alpha)
    let rgba = b.finish().draw()
    doAssert rgba.alpha(20, 15) == want, "an item is multiplied by its clip once"
    doAssert rgba.alpha(15, 15) == int(round(255 * alpha))

block sharedEdge:
  for edge in [50.25'f32, 50.5]:
    var b = initDrawBuilder(Page)
    for sides in [(10'f32, edge), (edge, 90'f32)]:
      let id =
        b.addClip(WholePage, ckRect, Box(x0: sides[0], y0: 10, x1: sides[1], y1: 90))
      b.flood(id)
    let rgba = b.finish().draw()
    for x in 0 ..< Size:
      doAssert rgba.alpha(x, 50) == (if x in 10 .. 89: 255 else: 0),
        "strips beside each other show no seam"

block thinRectangles:
  func columns(rgba: seq[byte], y: int): seq[int] =
    for x in 0 ..< Size:
      if rgba.alpha(x, y) != 0:
        doAssert rgba.alpha(x, y) == 255
        result.add(x)

  func rows(rgba: seq[byte], x: int): seq[int] =
    for y in 0 ..< Size:
      if rgba.alpha(x, y) != 0:
        result.add(y)

  # The last two lie on the border of a pixel and of a tile.
  for (low, width, column) in [
    (50.3, 0.01, 50), (50.3, 0.0, 50), (50.0, 0.0, 50), (64.0, 0.0, 64)
  ]:
    var b = initDrawBuilder(Page)
    let id = b.addClip(
      WholePage, ckRect, Box(x0: low, y0: 10, x1: float32(low + width), y1: 90)
    )
    doAssert flooded(b, id).columns(50) == @[column], "a thin clip keeps one column"
    b = initDrawBuilder(Page)
    let flat = b.addClip(
      WholePage, ckRect, Box(x0: 10, y0: low, x1: 90, y1: float32(low + width))
    )
    doAssert flooded(b, flat).rows(50) == @[column], "a flat clip keeps one row"

  # Edges within 1/1000 pixel of a border do not touch what lies beyond.
  for (low, high, first, last) in [
    (9.9995'f32, 20.0005'f32, 10, 19), (9.998'f32, 20.002'f32, 9, 20)
  ]:
    var b = initDrawBuilder(Page)
    let
      id = b.addClip(WholePage, ckRect, Box(x0: low, y0: low, x1: high, y1: high))
      rgba = flooded(b, id)
      across = rgba.columns(15)
      down = rgba.rows(15)
    doAssert across[0] == first and across[^1] == last, "columns touched"
    doAssert down[0] == first and down[^1] == last, "rows touched"

  # What touches the page's edge from outside has nothing to show.
  var b = initDrawBuilder(Box(x1: 100, y1: 100))
  let id = b.addClip(WholePage, ckRect, Box(x0: 100, y0: 0, x1: 120, y1: 100))
  doAssert flooded(b, id).isBlank, "no column beside the page"

block withoutArea:
  let away = rect(2000, 10, 2100, 90)
  for shape in [
    @[@[at(10, 10), at(90, 70)]],
    @[@[at(50.5, 10), at(50.5, 90)]],
    @[@[at(50, 50)]],
    @[away],
    @[],
  ]:
    doAssert through(shape).isBlank, "a clip without area or off the page shows nothing"
  for shape in [Triangle, Diamond]:
    doAssert through(@[shape], close = false) == filled(@[shape]),
      "an open clip closes by itself"

block insideOneAnother:
  # Ten circles, each a little beside the last one, in a turned view as well.
  for view in [View, Turned]:
    var
      b = initDrawBuilder(Page)
      id = WholePage
      want: seq[byte] = @[]
    for i in 0 ..< 10:
      let (x, y) = (70 + 1.3 * i.float64, 80 - 0.7 * i.float64)
      b.addCircle(x, y, 50)
      id = b.addPathClip(id, b.endPath())
      var alone = initDrawBuilder(Page)
      alone.addCircle(x, y, 50)
      alone.fill()
      let one = alone.finish().draw(view)
      want =
        if i == 0:
          one
        else:
          want.smaller(one)
    doAssert flooded(b, id, view) == want, "the smallest coverage counts"

block mixedChains:
  # Rectangles between paths. At an angle they are as soft as their fills.
  let inner = Box(x0: 40.4, y0: 30.6, x1: 100.2, y1: 110.3)
  var b = initDrawBuilder(Page)
  let id = b.clip(@[star()], b.addClip(b.clip(@[Diamond]), ckRect, inner))
  b.flood(id)
  let list = b.finish()
  var want = filled(@[Diamond]).smaller(filled(@[star()]))
  for i in 0 ..< Size * Size:
    if i mod Size notin 40 .. 100 or i div Size notin 30 .. 110:
      for at in 4 * i .. 4 * i + 3:
        want[at] = 0
  doAssert list.draw() == want, "a rectangle takes whole pixels between paths"
  want = filled(@[Diamond], view = Turned).smaller(filled(@[star()], view = Turned))
  let box = filled(@[rect(40.4, 30.6, 100.2, 110.3)], view = Turned)
  for i, value in list.draw(Turned):
    doAssert abs(value.int - min(want[i], box[i]).int) <= 1, "a turned one is soft"

block pageAtAnAngle:
  # The page itself bounds what a path clip shows.
  var
    b = initDrawBuilder(Box(x0: 40, y0: 40, x1: 100, y1: 100))
    plain = initDrawBuilder(Page)
  plain.add(@[rect(40, 40, 100, 100)])
  plain.fill()
  let
    id = b.clip(@[rect(0, 0, 150, 150)])
    want = plain.finish().draw(Turned)
  for i, value in flooded(b, id, Turned):
    doAssert abs(value.int - want[i].int) <= 1, "the edge of a turned page is soft"

block strokes:
  var
    b = initDrawBuilder(Page)
    style = b.addStyle(StrokeStyle(width: 400))
  let id = b.clip(@[Triangle])
  b.add(@[@[at(-300, 75), at(400, 75)]], close = false)
  b.addItem(
    DrawItem(
      kind: dkStroke,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [255'u8, 100, 0])),
      style: style,
      clip: id,
    )
  )
  doAssert b.finish().draw() == filled(@[Triangle]), "a stroke is clipped as a fill is"

block notPainted:
  # Text and masks cannot be painted yet, wherever they stand in a chain. Neither can a
  # path that the list does not hold.
  for kind in [ckText, ckMask, ckPath]:
    var b = initDrawBuilder(Page)
    let bad = b.addClip(WholePage, kind, Page, data = if kind == ckPath: 7 else: 0)
    for id in [bad, b.clip(@[Diamond], bad)]:
      b.flood(id)
    b.flood(b.addClip(b.clip(@[Diamond]), kind, Page, data = 99))
    let
      list = b.finish()
      img = picture(list, list.shown([]), View, Size * Size)
    doAssert img.skipped[dkFill] == 3 and img.rgba.isBlank,
      "what is left out is counted"

type Work = object ## The work space and the clips of one picture.
  c: Coverage
  clips: Clips

proc initWork(size = Tile): Work =
  result = Work(c: initCoverage(size, size, IdentityMatrix))
  result.clips = initClips(result.c)

proc cost(w: var Work, list: DrawList, id: ClipId): int =
  ## The steps to select a clip. One that is kept costs none.
  let before = w.c.steps
  doAssert w.clips.select(w.c, list, id)
  result = w.c.steps - before

block inTurns:
  # Counted, not timed.
  var b = initDrawBuilder(Page)
  let ids = [b.clip(@[Diamond]), b.clip(@[Triangle])]
  for i in 0 ..< 10_000:
    let (x, y) = (float64(i mod 140), float64(i div 100))
    b.add(@[rect(x, y, x + 3.5, y + 2.5)])
    b.fill(ids[i mod 2])
  let list = b.finish()
  discard list.draw()
  var
    w = initWork(Size)
    masks, painting, plain = 0
    rgba = newSeq[byte](4 * Size * Size)
  for clipped in [true, false]:
    for item in list.items:
      if clipped:
        masks += w.cost(list, item.clip)
      else:
        doAssert w.cost(list, WholePage) == 0
      let before = w.c.steps
      w.clips.begin(w.c, item.box)
      w.c.fill(list.verbs(PathId(item.data)), list.points(PathId(item.data)))
      w.clips.paint(w.c, false, [0'u8, 0, 0], 1, rgba)
      if clipped:
        painting += w.c.steps - before
      else:
        plain += w.c.steps - before
  doAssert masks < 20 * Size, "two clips are worked out once each"
  doAssert painting <= plain, "a mask adds no steps to an item"

block whatIsKept:
  # Few pixels each, so that only their number is bounded.
  var
    b = initDrawBuilder(Page)
    ids: seq[ClipId] = @[]
  for i in 0 .. 64:
    let (x, y) = (float64(i mod 8) * 7, float64(i div 8) * 6)
    ids.add(b.clip(@[@[at(x, y), at(x + 1, y), at(x, y + 1)]]))
  # These take a whole tile each.
  let wide = rect(-10, -10, 80, 80)
  var large: seq[ClipId] = @[]
  for i in 0 .. 4:
    large.add(b.clip(@[wide]))
  large.add(b.clip(@[wide], large[2]))
  let list = b.finish()

  var w = initWork(1024)
  for i in 0 .. 63:
    doAssert w.cost(list, ids[i]) > 0
  doAssert w.cost(list, ids[0]) == 0, "64 clips are kept"
  doAssert w.cost(list, ids[64]) > 0
  doAssert w.cost(list, ids[0]) == 0, "the clip used last stays"
  doAssert w.cost(list, ids[1]) > 0, "the clip used longest ago goes"

  w = initWork()
  for i in 0 .. 3:
    doAssert w.cost(list, large[i]) > 0
  doAssert w.cost(list, large[0]) == 0, "four bytes are kept for each pixel"
  doAssert w.cost(list, large[4]) > 0
  doAssert w.cost(list, large[0]) == 0
  doAssert w.cost(list, large[1]) > 0, "a fifth whole mask takes the oldest one's place"

  w = initWork()
  for i in [2, 0, 1, 3]:
    discard w.cost(list, large[i])
  doAssert w.cost(list, large[5]) > 0
  doAssert w.cost(list, large[2]) == 0, "an enclosing clip in use is not let go"

block fromAnEnclosingClip:
  # Each step inwards costs one path more, and making room moves the outer masks about.
  var
    b = initDrawBuilder(Page)
    ids = @[WholePage]
    others: seq[ClipId] = @[]
  for i in 0 ..< 60:
    b.addCircle(75 + 0.4 * i.float64, 75, 60)
    ids.add(b.addPathClip(ids[^1], b.endPath()))
    others.add(b.clip(@[rect(i.float64, 0, i.float64 + 0.5, 9)]))
  for i in 0 ..< 60:
    for id in [others[i], ids[i + 1]]:
      let x = 2.0 * i.float64
      b.add(@[rect(x, 0, x + 2, 150)])
      b.fill(id)
  let
    list = b.finish()
    whole = list.draw()
  for i in [1, 30, 59]:
    var alone = initDrawBuilder(Page)
    var id = WholePage
    for k in 0 .. i:
      alone.addCircle(75 + 0.4 * k.float64, 75, 60)
      id = alone.addPathClip(id, alone.endPath())
    let want = flooded(alone, id)
    for y in 10 ..< Size:
      doAssert whole.alpha(2 * i, y) == want.alpha(2 * i, y),
        "inner masks start from outer"
  var w = initWork(Size)
  let first = w.cost(list, ids[1])
  doAssert w.cost(list, ids[20]) > 15 * first
  doAssert w.cost(list, ids[21]) < 2 * first, "only the new link is worked out"

block farLarger:
  # A circle of a million pixels, seen from its edge and from its middle.
  const Radius = 1e6
  var b = initDrawBuilder(Box(x0: -4e6, y0: -4e6, x1: 4e6, y1: 4e6))
  b.addCircle(0, 0, Radius)
  let id = b.addPathClip(WholePage, b.endPath())
  b.add(@[rect(-3e6, -3e6, 3e6, 3e6)])
  b.fill(id)
  let
    list = b.finish()
    edge =
      PictureView(toPixels: [1.0, 0, 0, 1, 75 - Radius, 75], width: Size, height: Size)
    rgba = list.draw(edge)
  for y in 0 ..< Size:
    doAssert rgba.alpha(70, y) == 255 and rgba.alpha(80, y) == 0, "one side shows"
  for value in list.draw(View).toOpenArray(0, 3):
    doAssert value in [255'u8, 100, 0]
  var w = initWork(Size)
  doAssert w.cost(list, id) < 20 * Size, "what lies outside the tile costs little"

block manyRectangles:
  # A million in one clip: the work of filling them, and the same picture.
  var
    clipped = initDrawBuilder(Page)
    plain = initDrawBuilder(Page)
  for i in 0 ..< 1_000_000:
    let (x, y) = (float64(i mod 1000) * 0.15, float64(i div 1000) * 0.15)
    for b in [addr clipped, addr plain]:
      b[].add(@[rect(x, y, x + 0.1, y + 0.1)])
  let id = clipped.addPathClip(WholePage, clipped.endPath())
  plain.fill()
  clipped.flood(id)
  let
    under = clipped.finish()
    fills = plain.finish()
    path = PathId(0)
  doAssert picture(under, under.shown([]), View, Size * Size).rgba ==
    picture(fills, fills.shown([]), View, Size * Size).rgba
  var
    w = initWork(Size)
    c = initCoverage(Size, Size, IdentityMatrix)
    rgba = newSeq[byte](4 * Size * Size)
  c.begin(c.pixels)
  c.fill(fills.verbs(path), fills.points(path))
  c.paint(false, [0'u8, 0, 0], 1, rgba)
  doAssert w.cost(under, id) <= c.steps + Size, "a clip costs what its fill does"

block masksThatDoNotFit:
  # The painting loops run without checks.
  let area = PixelBox(left: 2, top: 2, right: 6, bottom: 6)
  var
    c = initCoverage(8, 8, IdentityMatrix)
    rgba = newSeq[byte](4 * 64)
    short = newSeq[byte](15)
  c.begin(area)
  doAssertRaises AssertionDefect:
    c.paint(false, [0'u8, 0, 0], 1, rgba, short, area)
  doAssertRaises AssertionDefect:
    c.lower(false, short)
  c.begin(c.pixels)
  doAssertRaises AssertionDefect:
    c.paint(false, [0'u8, 0, 0], 1, rgba, newSeq[byte](16), area)

block emptyBoxes:
  for m in [IdentityMatrix, Turned.toPixels]:
    var
      c = initCoverage(8, 8, m)
      rgba = newSeq[byte](4 * 64)
    doAssert c.under(EmptyBox, 2) == PixelBox(), "an empty box has no pixels"
    c.begin(c.pixels, EmptyBox)
    c.everywhere()
    c.paint(false, [255'u8, 0, 0], 1, rgba)
    doAssert rgba.isBlank, "an empty clip shows nothing"

# Curves far enlarged

proc ring(b: var DrawBuilder, curves: int, radius: float64) =
  ## A closed ring of curves that bulge outwards by a tenth of the radius.
  template on(r, angle: float64): Point =
    at(r * cos(angle), r * sin(angle))

  b.moveTo(on(radius, 0.0))
  for i in 0 ..< curves:
    let
      a = 2 * PI * i.float64 / curves.float64
      step = 2 * PI / curves.float64
    b.cubicTo(
      on(1.1 * radius, a + step / 3),
      on(1.1 * radius, a + 2 * step / 3),
      on(
        radius,
        if i == curves - 1:
          0.0
        else:
          a + step,
      ),
    )
  b.closePath()

block curveBytes:
  # A path is laid curve by curve, and of a curve only what can cross the frame. Each
  # mask is held against that of the same contours unrolled whole: no byte may differ,
  # at any scale, under a clip at an angle, or past what a pixel coordinate can hold.
  for side in [-1.0, 1.0]:
    # The control points straddle the frame's top, but lie wholly to one side of
    # the frame and within all four sides of the angled clip.
    let
      m = [64.0, 48, -48, 64, 0, 0]
      pts = [
        at(4 * side, -3 * side),
        at(5 * side, -3.75 * side - 2),
        at(6 * side, -4.5 * side + 2),
        at(7 * side, -5.25 * side),
      ]
    var c = initCoverage(Size, Size, m)
    c.begin(c.pixels, Page)
    c.fill([pvMove, pvCubic], pts)
    doAssert c.looks == 1,
      "a curve beside the frame inside an angled clip costs one look, side " & $side

  const
    Scales = [1.0, 40, 1e3, 1e6, 1e8, 1e11, 1e27]
    RandomPaths = 240
  var
    rng = initRand(2026)
    points, placed: seq[Vec] = @[]
    unrolled, looked: int # Without a clip at an angle.
  for round in 0 .. RandomPaths:
    template anywhere(): Point =
      at(rng.rand(-60.0 .. 60.0), rng.rand(-60.0 .. 60.0))

    var
      b = initDrawBuilder(Page)
      closed = false
    let batches = round == RandomPaths
    for contour in 0 .. rng.rand(2):
      if not closed or rng.rand(2) > 0: # A contour can go on from a closed one.
        b.moveTo(anywhere())
      for segment in 0 .. (if batches: 40 else: rng.rand(3)):
        if rng.rand(2) == 0:
          b.lineTo(anywhere())
        else:
          b.cubicTo(anywhere(), anywhere(), anywhere())
      if batches:
        b.cubicTo(at(-8192, 8192), at(-8192, -8192), at(8, 0))
      closed = rng.rand(1) == 0
      if closed:
        b.closePath()
    let
      id = b.endPath()
      list = b.finish()
      scale =
        if batches:
          1.0 / 64
        else:
          Scales[round mod Scales.len]
      turn = rng.rand(-3.0 .. 3.0)
      (co, si) = (cos(turn) * scale, sin(turn) * scale)
      aim =
        # The frame shows the page's origin, a vertex of the path, or any place.
        if scale > 1e20:
          at(0, 0)
        elif round mod 2 == 0:
          list.points(id)[rng.rand(list.points(id).high)]
        else:
          anywhere()
      m = [
        co,
        si,
        -si,
        co,
        Size / 2 - (co * aim.x - si * aim.y),
        Size / 2 - (si * aim.x + co * aim.y),
      ]
      place =
        if round mod 4 == 0:
          Vec(x: rng.rand(-90.0 .. 90.0), y: rng.rand(-90.0 .. 90.0))
        else:
          Vec()
      left = rng.rand(Size - 2)
      top = rng.rand(Size - 2)
      area = PixelBox(
        left: left,
        top: top,
        right: rng.rand(left + 1 .. Size),
        bottom: rng.rand(top + 1 .. Size),
      )
      reach = rng.rand(1.0 .. 400.0) / (if round mod 3 == 0: 1.0 else: scale)
      clip =
        Box(x0: aim.x - reach, y0: aim.y - reach, x1: aim.x + reach, y1: aim.y + reach)
      evenOdd = round mod 5 == 0
    var c = initCoverage(Size, Size, m)
    for sided in [false, true]:
      var masks: array[2, seq[byte]]
      for whole in [false, true]:
        if sided:
          c.begin(area, clip)
        else:
          c.begin(area)
        if whole:
          for closed in contours(list.verbs(id), list.points(id), m, points):
            placed.setLen(0)
            for p in points:
              placed.add(p + place)
            c.polygon(placed)
            if not sided:
              unrolled += points.len
        else:
          let before = c.looks
          c.fill(list.verbs(id), list.points(id), m, place)
          if not sided:
            looked += c.looks - before
        masks[whole.ord] = newSeq[byte](area.width * area.height)
        for value in masks[whole.ord].mitems:
          value = 255
        c.lower(evenOdd, masks[whole.ord])
      doAssert masks[0] == masks[1],
        "a path laid curve by curve is the path unrolled: round " & $round &
          (if sided: " under a clip at an angle" else: "")
  doAssert 2 * looked < unrolled, "most steps of curves far enlarged are left out"

block curveWork:
  # 4,096 curves of 8,192 steps each at this scale: a curve costs its steps near the
  # tile and one look at the rest, for a fill and for a clip, wherever the tile lies.
  const
    Curves = 4096
    Scale = 1e8
    Small = 8
  var b = initDrawBuilder(Page)
  b.ring(Curves, 50)
  let
    id = b.endPath()
    clip = b.addClip(WholePage, ckPath, Page, data = id.int32)
    list = b.finish()
  for (x, y) in [(50.0, 0.0), (45.0, 45.0), (0.0, 0.0)]:
    # On, beside and inside the ring.
    var
      c = initCoverage(Small, Small, [Scale, 0, 0, Scale, 4 - Scale * x, 4 - Scale * y])
      clips = initClips(c)
    c.begin(c.pixels)
    c.fill(list.verbs(id), list.points(id))
    c.clear()
    doAssert c.looks < 2 * Curves, "a curve beside the tile costs one look"
    let before = c.looks
    doAssert clips.select(c, list, clip)
    doAssert c.looks - before < 2 * Curves, "a clip costs what its fill does"
