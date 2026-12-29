## Clips of any shape in a page picture. Without clipmask.nim every path clip is counted
## as skipped and the first block fails.
## Multiplying the clips of a chain, a hard mask edge, the wrong fill rule, a soft
## rectangle, and a rectangle that vanishes when thin fail below. So do a rectangle that
## takes a pixel for a rounding error, one that shows beside the page, a mask worked out
## for each item, one kept past its bound, the wrong one let go, a chain started from the
## wrong mask, a clip that depends on the tile, a clip of text or a path that the list
## lacks when it is not counted, and a mask that does not fit.
## curveBytes fails when a stretch of a curve left of the frame is left out like one above
## it, when one outside a side of a clip at an angle is left out where it was, or when
## what lies beyond a corner of such a clip is left out and not moved into the corner.
## Its angled clip also fails when a curve wholly to either side of the frame is walked
## step by step. Its last path fails without the capacity check for batches of vertices.
## curveWork fails when every step of every curve is worked out, and curveSides when
## that is done to a curve outside a side of a clip at an angle, beyond a corner of it,
## or past the square that pixel coordinates can hold. curveCorners fails when what lies
## beyond a corner of a skewed clip is not moved into the corner before the later sides
## cut it. pastTheSquare fails when a stretch that passes a side of that square is judged
## by one look. It counts, because the vertex that `oneBand` keeps in place differs by
## less than a pixel coordinate can tell. movedPastTheSquare fails when a stretch that a
## side of the clip moves out of the square is judged without holding it to the square.
## thinClips and thinClipsOfAPicture fail when `lie` also asks how clear of a side the
## points moved onto the opposite one lie: a clip no wider than a pixel is then walked.
## They fail as well when `begin` treats a clip without area like any other, or `fill`
## goes through a path under one. curveBytes fails when such a clip leaves no frame for a
## mask, and curveCorners when a side is passed over though no point was moved.
## slantedMasks and slantedPictures fail when `layMoved` only holds the ends of a boundary
## to that square, without a vertex where it leaves it: the boundary then turns off the
## side of the clip, and ink shows beyond it. slantedMasks also fails for a strip 8 pixels
## wide and 2,000 points long, under lean 0 at 1e7 pixels a point, turned all round.
## dashBesideTile, seeThroughTiles and dashSums fail when a tile leaves out each dash that
## lies beside it, though a clip at an angle moves the dash onto its side, or when `Shift`
## finds no side in the frame. dashSums also fails when `reaches` or `shown` allows for no
## move, when either of `ways` or `lean` is zero, and when `shown` keeps what lies all
## beyond a side. dashWork fails when `reaches` keeps that, or takes a dash at the end of a
## line or around a corner for one that `shown` has judged. dashAfterAClip fails when
## `shift` goes by the clip of an item before.
## The turned rectangle fails without edge cutting. curveBytes fails when distant
## vertices are passed directly to the pixel edge loop.
import std/[assertions, importutils, math, random]
import nimPDFio/[geometry, draw/list, draw/build, picture/picture]
import nimPDFio/picture/[blending, clipmask, coverage, stroke]

privateAccess(Coverage) # For the sums that a byte of a picture is rounded from.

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

proc checkTiles(list: DrawList, whole: Picture, view: PictureView, size = Tile) =
  for top in countup(0, view.height - 1, size):
    for left in countup(0, view.width - 1, size):
      var tile = view
      tile.width = min(size, view.width - left)
      tile.height = min(size, view.height - top)
      tile.toPixels[4] -= left.float64
      tile.toPixels[5] -= top.float64
      let part = picture(list, list.shown([]), tile, size * size)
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
  # Text clips and missing masks and paths are counted as skipped, wherever they
  # stand in the chain.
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
  var mixer = Mixer()
  for clipped in [true, false]:
    for item in list.items:
      if clipped:
        masks += w.cost(list, item.clip)
      else:
        doAssert w.cost(list, WholePage) == 0
      let before = w.c.steps
      w.clips.begin(w.c, item.box)
      w.c.fill(list.verbs(PathId(item.data)), list.points(PathId(item.data)))
      w.clips.paint(w.c, false, [0'u8, 0, 0], 1, rgba, mixer)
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
    mixer = Mixer()
  c.begin(c.pixels)
  c.fill(fills.verbs(path), fills.points(path))
  c.paint(false, [0'u8, 0, 0], 1, rgba, mixer)
  doAssert w.cost(under, id) <= c.steps + Size, "a clip costs what its fill does"

block masksThatDoNotFit:
  # The painting loops run without checks.
  let area = PixelBox(left: 2, top: 2, right: 6, bottom: 6)
  var
    c = initCoverage(8, 8, IdentityMatrix)
    rgba = newSeq[byte](4 * 64)
    mixer = Mixer()
    short = newSeq[byte](15)
  c.begin(area)
  doAssertRaises AssertionDefect:
    c.paint(false, [0'u8, 0, 0], 1, rgba, mixer, short, area)
  doAssertRaises AssertionDefect:
    c.lower(false, short)
  c.begin(c.pixels)
  doAssertRaises AssertionDefect:
    c.paint(false, [0'u8, 0, 0], 1, rgba, mixer, newSeq[byte](16), area)

block emptyBoxes:
  for m in [IdentityMatrix, Turned.toPixels]:
    var
      c = initCoverage(8, 8, m)
      rgba = newSeq[byte](4 * 64)
      mixer = Mixer()
    doAssert c.under(EmptyBox, 2) == PixelBox(), "an empty box has no pixels"
    c.begin(c.pixels, EmptyBox)
    c.everywhere()
    c.paint(false, [255'u8, 0, 0], 1, rgba, mixer)
    doAssert rgba.isBlank, "an empty clip shows nothing"

# Curves far enlarged

proc ring(b: var DrawBuilder, curves: int, radius: float64, x = 0.0, y = 0.0) =
  ## A closed ring of curves that bulge outwards by a tenth of the radius.
  template on(r, angle: float64): Point =
    at(x + r * cos(angle), y + r * sin(angle))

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

block curveSides:
  # A clip at an angle moves what lies outside one of its sides onto that side, and
  # what lies beyond a corner into the corner. A curve there costs one look as well,
  # whichever sides it lies outside of and wherever the tile lies: only a curve that
  # passes the line of a side is halved, down to the steps that pass it. So does one
  # past the square that pixel coordinates can hold, also when the tile lies there.
  const
    Curves = 4096
    Small = 8
    Wide = Box(x0: 0, y0: -900, x1: 900, y1: 900)
    Quarter = Box(x0: 0, y0: 0, x1: 900, y1: 900)
    Narrow = Box(x0: -10, y0: -10, x1: 10, y1: 10)
  var b = initDrawBuilder(Page)
  b.ring(Curves, 50)
  let
    id = b.endPath()
    list = b.finish()
  for (clip, aim, scale) in [
    (Wide, at(25, 0), 1e8), # The left half of the ring lies outside one side.
    (Quarter, at(10, 10), 1e8), # Three quarters lie outside one side or two.
    (Narrow, at(0, 0), 1e8), # All of it lies outside, around the tile.
    (Narrow, at(10, 10), 1e8), # The tile shows a corner of the clip.
    (Wide, at(0, 10), 1e8), # The tile shows a side of the clip.
    (Page, at(0, 0), 1e9), # The ring lies past the square, the tile within it.
    (Page, at(50, 0), 1e9), # The tile lies past the square as well.
    (Wide, at(-50, 0), 1e11), # And outside the clip.
  ]:
    let
      (co, si) = (cos(0.5) * scale, sin(0.5) * scale)
      (x, y) = (aim.x.float64, aim.y.float64)
    for sided in [true, false]:
      var c = initCoverage(
        Small, Small, [co, si, -si, co, 4 - (co * x - si * y), 4 - (si * x + co * y)]
      )
      if sided:
        c.begin(c.pixels, clip)
      else:
        c.begin(c.pixels)
      c.fill(list.verbs(id), list.points(id))
      doAssert c.looks < 4 * Curves,
        "a curve costs one look wherever the sides of a clip at an angle put it: clip " &
          $clip & ", tile at " & $aim & ", scale " & $scale & ", sided " & $sided

proc mask(m: Matrix, clip: Box, list: DrawList, id: PathId, whole: bool): seq[byte] =
  ## A small tile's coverage by a path under a clip at an angle, the path laid curve by
  ## curve or unrolled whole.
  const Small = 8
  var c = initCoverage(Small, Small, m)
  c.begin(c.pixels, clip)
  if whole:
    var points: seq[Vec] = @[]
    for closed in contours(list.verbs(id), list.points(id), m, points):
      c.polygon(points)
  else:
    c.fill(list.verbs(id), list.points(id))
  result = newSeq[byte](Small * Small)
  for value in result.mitems:
    value = 255
  c.lower(false, result)

block curveCorners:
  # The sides of a skewed clip do not meet at right angles: a point moved onto one side
  # and then onto the next one comes to lie beside their corner, each at its own place.
  const Clip = Box(x0: -10, y0: -10, x1: 10, y1: 10)
  var b = initDrawBuilder(Page)
  b.ring(8, 50)
  let
    id = b.endPath()
    list = b.finish()
  for lean in [-1.5, 0.7]:
    for scale in [64.0, 1e6]:
      for (x, y) in [(-10.0, -10.0), (10.0, -10.0), (10.0, 10.0), (-10.0, 10.0)]:
        let
          (co, si) = (cos(0.5) * scale, sin(0.5) * scale)
          (upX, upY) = (lean * co - si, lean * si + co)
          m = [co, si, upX, upY, 4 - (co * x + upX * y), 4 - (si * x + upY * y)]
          laid = mask(m, Clip, list, id, whole = false)
        doAssert laid == mask(m, Clip, list, id, whole = true),
          "a corner of a skewed clip is one vertex: lean " & $lean & ", scale " & $scale &
            ", corner " & $(x, y)
        doAssert 0'u8 in laid and 255'u8 in laid, "the tile shows the corner"

block thinClips:
  # Points moved onto one side of a thin clip lie next to the opposite side as well, on
  # the line that the tile shows. Rings outside each side and around the clip, past its
  # corners, cost a look or two a curve. Of rings that touch it, the curves near it
  # bulge across the line of a side and back, and are halved there. Without an area
  # nothing is looked at.
  const
    Curves = 1024
    Small = 8
    Long = 10.0 # Half the clip's length, in page units.

  proc ringAt(x, y: float64, curves: int): tuple[list: DrawList, id: PathId] =
    var b = initDrawBuilder(Page)
    b.ring(curves, 20, x, y)
    result.id = b.endPath()
    result.list = b.finish()

  for (x, y, share) in [
    (-50.0, 0.0, 4),
    (50.0, 0.0, 4),
    (0.0, -50.0, 4),
    (0.0, 50.0, 4),
    (0.0, 0.0, 4),
    (20.0, 0.0, 16),
    (0.0, 20.0, 16),
  ]:
    let
      many = ringAt(x, y, Curves)
      few = ringAt(x, y, 8)
    for pixels in [0.0, 0.005, 0.5, 1, 2]:
      for flat in [false, true]:
        for atEnd in [false, true]:
          func scene(scale: float64): tuple[m: Matrix, clip: Box] =
            # A view turned by half a radian. The tile shows the clip's middle or end.
            let
              (co, si) = (cos(0.5) * scale, sin(0.5) * scale)
              thin = float32(pixels / scale)
              along = if atEnd: Long else: 0.0
              (aimX, aimY) =
                if flat:
                  (along, 0.0)
                else:
                  (0.0, along)
            result.m = [
              co, si, -si, co, 4 - (co * aimX - si * aimY), 4 - (si * aimX + co * aimY)
            ]
            result.clip =
              if flat:
                Box(x0: -Long, y0: 0, x1: Long, y1: thin)
              else:
                Box(x0: 0, y0: -Long, x1: thin, y1: Long)

          let what =
            $pixels & " pixels, flat " & $flat & ", end " & $atEnd & ", ring at " &
            $(x, y)
          for scale in [1e3, 1e7]:
            let (m, clip) = scene(scale)
            var c = initCoverage(Small, Small, m)
            c.begin(c.pixels, clip)
            c.fill(many.list.verbs(many.id), many.list.points(many.id))
            doAssert c.looks < (if pixels == 0: 1 else: share * Curves),
              "a thin clip costs what it shows: " & $c.looks & " looks, scale " & $scale &
                ", " & what
          for scale in [64.0, 1e3]:
            let
              (m, clip) = scene(scale)
              laid = mask(m, clip, few.list, few.id, whole = false)
            doAssert laid == mask(m, clip, few.list, few.id, whole = true),
              "a path under a thin clip is the path unrolled: scale " & $scale & ", " &
                what
            if pixels == 0:
              doAssert laid == newSeq[byte](Small * Small), "no area shows nothing"
            elif pixels >= 0.5 and (x, y) == (0.0, 0.0):
              doAssert laid != newSeq[byte](Small * Small), "a thin clip shows: " & what

block thinClipsOfAPicture:
  # The same through the clips of a drawing list, alone and inside a path clip, whose
  # mask has a byte for every pixel. The ring lies between the clip's ends: beyond its
  # corners a curve costs one look however thin the clip is.
  for pixels in [0.0, 0.005, 0.5, 1, 2]:
    for nested in [false, true]:
      const Curves = 1024
      var b = initDrawBuilder(Page)
      let
        outer =
          if nested:
            b.clip(@[Diamond])
          else:
            WholePage
        thin = Box(x0: 75, y0: -950, x1: float32(75 + pixels), y1: 950)
        id = b.addClip(outer, ckRect, thin)
      b.ring(Curves, 850, 75, 0)
      b.fill(id)
      let list = b.finish()
      doAssert list.draw(Turned).isBlank == (pixels == 0),
        "a clip shows by its area: " & $pixels & " pixels, nested " & $nested
      var
        c = initCoverage(Size, Size, Turned.toPixels)
        clips = initClips(c)
      doAssert clips.select(c, list, id)
      clips.begin(c, list.items[0].box)
      let
        before = c.looks
        path = PathId(list.items[0].data)
      c.fill(list.verbs(path), list.points(path))
      if not nested:
        doAssert c.looks - before < (if pixels == 0: 1 else: 4 * Curves),
          "an item under a thin clip costs what it shows: " & $(c.looks - before) &
            " looks, " & $pixels & " pixels"

const Edge = float64(1'i64 shl 33) ## Pixels from the page's origin that a Spot can hold.

block pastTheSquare:
  # A curve through each side of the square, far from the tile. What passes the side is
  # walked step by step, for the vertex there, and the rest costs a few looks.
  const
    Reach = 65536.0
    Clip = Box(x0: -1e5, y0: -1e5, x1: 1e5, y1: 1e5)
  for sided in [false, true]:
    for side in [-Edge, Edge]:
      for upright in [false, true]:
        var
          c = initCoverage(8, 8, IdentityMatrix)
          pts: seq[Point] = @[]
        for (away, along) in [
          (-Reach, -4000.0), (-Reach / 2, 9000.0), (Reach / 2, -9000.0), (Reach, 4000.0)
        ]:
          pts.add(
            if upright:
              at(along, side + away)
            else:
              at(side + away, along)
          )
        if sided:
          c.begin(c.pixels, Clip)
        else:
          c.begin(c.pixels)
        c.fill([pvMove, pvCubic], pts)
        doAssert c.looks in 17 .. 100,
          "only the steps at a side of the square are walked: " & $c.looks &
            " looks, side " & $side & ", upright " & $upright & ", sided " & $sided

block movedPastTheSquare:
  # The curve lies within the square and outside the clip. The clip's side moves it past
  # the square, whose side it then stands on, in the middle of the tile.
  const Side = 6074000896.0 # Half the square's diagonal, as a float32 holds it.
  let
    turn = sqrt(0.5)
    m = [turn, turn, -turn, turn, 4 - Edge, 4 + 35000.0]
    clip = Box(x0: Side, y0: -9e9, x1: 7e9, y1: 0)
  var b = initDrawBuilder(Page)
  b.moveTo(at(Side - 1e6, -Side - 20000))
  b.cubicTo(
    at(Side - 1.2e6, -Side - 40000),
    at(Side - 0.9e6, -Side - 60000),
    at(Side - 1.1e6, -Side - 80000),
  )
  b.closePath()
  let
    id = b.endPath()
    list = b.finish()
  doAssert mask(m, clip, list, id, whole = false) ==
    mask(m, clip, list, id, whole = true),
    "a curve that a clip moves past the square is held to its side"

# Slanted views against a slow count of windings

type
  Ink = enum
    inkFlood
    inkFill
    inkStrokes
    inkLetters

  Outline = object ## A polygon in the pixels of a view.
    points: seq[Vec]
    evenOdd: bool

  Sketch = object ## A drawing in a slanted view, and what has to show of it.
    b: DrawBuilder
    rng: Rand
    view: PictureView
    scale: float64 ## Pixels a point, before the slant.
    aim: Point ## What the middle of the picture shows.
    clips: seq[Outline] ## A pixel shows when it lies in all of these
    inks: seq[Outline] ## and in one of these.

const Middle = 20 ## Pixels from a side of a slanted picture to its middle.

func slantedView(scale, turn, lean: float64, mirrored: bool, aim: Point): PictureView =
  ## Slant the page to the side, turn it, and put `aim` in the middle.
  let
    (co, si) = (cos(turn) * scale, sin(turn) * scale)
    side = if mirrored: -1.0 else: 1.0
  var m = [side * co, side * si, lean * co - si, lean * si + co, 0, 0]
  let middle = m.pixel(aim)
  m[4] = floor(Middle - middle.x)
  m[5] = floor(Middle - middle.y)
  PictureView(toPixels: m, width: 2 * Middle, height: 2 * Middle)

func outline(s: Sketch, points: openArray[Vec], evenOdd = false): Outline =
  let m = s.view.toPixels
  result.evenOdd = evenOdd
  for p in points:
    result.points.add(m.linear(p) + Vec(x: m[4], y: m[5]))

func outline(s: Sketch, points: openArray[Point], evenOdd = false): Outline =
  var exact: seq[Vec] = @[]
  for p in points:
    exact.add(Vec(x: p.x, y: p.y))
  s.outline(exact, evenOdd)

proc beside(s: var Sketch, pixels: float64): Point =
  ## A point of the page at most so far from the middle, before the slant.
  let reach = pixels / s.scale
  at(s.aim.x + s.rng.rand(-reach .. reach), s.aim.y + s.rng.rand(-reach .. reach))

proc polygon(s: var Sketch): seq[Point] =
  for _ in 0 .. s.rng.rand(2 .. 5):
    result.add(s.beside(40))

proc addRectClip(s: var Sketch, parent: ClipId): ClipId =
  let
    reach = s.rng.sample([15.0, 60, 1000])
    (p, q) = (s.beside(reach), s.beside(reach))
    box =
      Box(x0: min(p.x, q.x), y0: min(p.y, q.y), x1: max(p.x, q.x), y1: max(p.y, q.y))
  s.clips.add(s.outline(rect(box.x0, box.y0, box.x1, box.y1)))
  result = s.b.addClip(parent, ckRect, box)

proc addPathClip(s: var Sketch, parent: ClipId): ClipId =
  ## Three of four reach around all that the picture shows.
  let
    points =
      if s.rng.rand(3) == 0:
        s.polygon
      else:
        rect(-1000, -1000, 1000, 1000)
    evenOdd = s.rng.rand(1) == 0
  s.clips.add(s.outline(points, evenOdd))
  result = s.b.clip(@[points], parent, evenOdd)

proc addStrokes(s: var Sketch, clip: ClipId) =
  ## Lines with straight ends, each of which covers a rectangle of the page.
  let width = 25 / s.scale
  for _ in 0 .. 1:
    let
      (p, q) = (s.beside(40), s.beside(40))
      length = hypot(q.x.float64 - p.x.float64, q.y.float64 - p.y.float64)
      out1 = (q.y.float64 - p.y.float64) / length * width / 2
      out2 = (p.x.float64 - q.x.float64) / length * width / 2
    s.b.add(@[@[p, q]], close = false)
    s.b.addItem(
      DrawItem(
        kind: dkStroke,
        data: s.b.endPath().int32,
        paint: s.b.addPaint(Paint(rgb: [255'u8, 100, 0])),
        style: s.b.addStyle(StrokeStyle(width: width.float32)),
        alpha: 1,
        clip: clip,
      )
    )
    s.inks.add(
      s.outline(
        [
          Vec(x: p.x + out1, y: p.y + out2),
          Vec(x: q.x + out1, y: q.y + out2),
          Vec(x: q.x - out1, y: q.y - out2),
          Vec(x: p.x - out1, y: p.y - out2),
        ]
      )
    )

proc addLetters(s: var Sketch, clip: ClipId) =
  const Shape = [at(0, 0), at(1, 0.125), at(0.75, 1), at(0.125, 0.75)]
  let em = float32(40 / s.scale)
  s.b.add(@[@Shape])
  let info = s.b.addGlyphInfo(GlyphInfo(outline: s.b.endPath().int32))
  var glyphs: seq[Glyph] = @[]
  for _ in 0 .. 2:
    let pen = s.beside(40)
    glyphs.add(Glyph(x: pen.x, y: pen.y, info: info))
    var letter: seq[Vec] = @[]
    for p in Shape:
      letter.add(Vec(x: pen.x, y: pen.y) + Vec(x: p.x, y: p.y) * em)
    s.inks.add(s.outline(letter))
  let run = GlyphRun(font: s.b.addFont(DrawFont()), m: [em, 0, 0, em])
  s.b.addItem(
    DrawItem(
      kind: dkGlyphs,
      box: Page,
      data: s.b.addGlyphRun(glyphs, run),
      paint: s.b.addPaint(Paint(rgb: [255'u8, 100, 0])),
      alpha: 1,
      clip: clip,
    )
  )

proc addInk(s: var Sketch, ink: Ink, clip: ClipId) =
  case ink
  of inkFlood:
    let points = rect(-1000, -1000, 1000, 1000)
    s.b.add(@[points])
    s.b.fill(clip)
    s.inks.add(s.outline(points))
  of inkFill:
    let points = s.polygon
    s.b.add(@[points])
    s.b.fill(clip)
    s.inks.add(s.outline(points))
  of inkStrokes:
    s.addStrokes(clip)
  of inkLetters:
    s.addLetters(clip)

func holds(o: Outline, p: Vec, clear: var bool): bool =
  ## Whether the windings around a point put it inside. `clear` turns false when an edge
  ## passes within 1.5 pixels.
  var winding = 0
  for i, a in o.points:
    let
      b = o.points[(i + 1) mod o.points.len]
      way = b - a
      along = (p - a).dot(way) / max(way.dot(way), 1e-300)
      off = a + way * max(0.0, min(along, 1.0)) - p
    clear = clear and off.dot(off) >= 1.5 * 1.5
    if (a.y <= p.y) != (b.y <= p.y) and a.x + way.x * ((p.y - a.y) / way.y) > p.x:
      winding += (if b.y > a.y: 1 else: -1)
  result =
    if o.evenOdd:
      winding mod 2 != 0
    else:
      winding != 0

proc wrongPixels(s: sink Sketch): int =
  ## Count the pixels clear of every edge that differ from the slow count. The tiles have
  ## to be the parts of the whole.
  let
    list = move(s.b).finish()
    img = picture(list, list.shown([]), s.view, s.view.width * s.view.height)
  doAssert img.skipped == default(typeof(img.skipped)), "everything is painted"
  checkTiles(list, img, s.view, Middle)
  for y in 0 ..< s.view.height:
    for x in 0 ..< s.view.width:
      let p = Vec(x: x.float64 + 0.5, y: y.float64 + 0.5)
      var
        clear = true
        shown = false
      for ink in s.inks:
        shown = ink.holds(p, clear) or shown
      for clip in s.clips:
        shown = clip.holds(p, clear) and shown
      if clear and img.rgba.alpha(x, y, s.view.width) != (if shown: 255 else: 0):
        inc result

proc initSketch(rng: Rand, scale, turn, lean: float64, mirrored: bool): Sketch =
  let aim = at(3.25, -7.5)
  Sketch(
    b: initDrawBuilder(Page),
    rng: rng,
    view: slantedView(scale, turn, lean, mirrored, aim),
    scale: scale,
    aim: aim,
  )

block slantedMasks:
  # A rectangle inside a path, or alone where the flood itself reaches past the square.
  # One long side runs through the middle of the picture, and with the edge laid askew
  # hundreds of pixels beyond that side showed.
  for (scale, lean, nested) in [
    (0.53, -2.07, true), (14.3, -2.18, true), (1e5, 3.0, true), (1e7, -2.18, false)
  ]:
    for step in 0 ..< 24:
      for (x0, y0, x1, y1) in [(-150.0, -50.0, 300.0, 0.0), (-300.0, 0.0, 150.0, 50.0)]:
        for mirrored in [false, true]:
          var s =
            initSketch(initRand(step), scale, step.float64 * PI / 12, lean, mirrored)
          let
            near = at(s.aim.x + x0 / scale, s.aim.y + y0 / scale)
            far = at(s.aim.x + x1 / scale, s.aim.y + y1 / scale)
            around =
              if nested:
                s.b.clip(@[rect(-1000, -1000, 1000, 1000)])
              else:
                WholePage
            inner = Box(x0: near.x, y0: near.y, x1: far.x, y1: far.y)
          s.clips.add(s.outline(rect(near.x, near.y, far.x, far.y)))
          s.addInk(inkFlood, s.b.addClip(around, ckRect, inner))
          let wrong = s.wrongPixels
          doAssert wrong == 0,
            "no ink outside a clip in a slanted view: " & $wrong & " pixels, scale " &
              $scale & ", lean " & $lean & ", step " & $step & ", mirrored " & $mirrored &
              ", nested " & $nested
  # A strip 8 pixels wide and 2,000 points long, so its ends lie far past the square of
  # 2^33 pixels at 1e7 pixels a point. Without the vertex `layMoved` adds where a boundary
  # leaves the square, the strip's edge shows beyond it.
  for step in 0 ..< 24:
    var s = initSketch(initRand(step), 1e7, 0.1 + step.float64 * 5.9 / 23, 0.0, false)
    let
      near = at(s.aim.x - 1000, s.aim.y - 4 / 1e7)
      far = at(s.aim.x + 1000, s.aim.y + 4 / 1e7)
      inner = Box(x0: near.x, y0: near.y, x1: far.x, y1: far.y)
    s.clips.add(s.outline(rect(near.x, near.y, far.x, far.y)))
    s.addInk(inkFlood, s.b.addClip(WholePage, ckRect, inner))
    let wrong = s.wrongPixels
    doAssert wrong == 0,
      "no ink outside a strip clip in a slanted view: " & $wrong & " pixels, step " &
        $step

block slantedPictures:
  # Every ink under every order of clips, with a mask and without one. Up to a million
  # pixels a point, where a float32 near the middle is still good to half a pixel.
  var rng = initRand(20261225)
  for round in 0 ..< 1000:
    let
      scale = pow(10, rng.rand(-0.3 .. 6.0))
      lean = rng.rand(-3.0 .. 3.0)
      kinds = [
        @[ckRect], @[ckRect, ckPath], @[ckPath, ckRect], @[ckRect, ckPath, ckRect]
      ][round div 4 mod 4]
      ink = Ink(round mod 4)
    var
      s = initSketch(rng, scale, rng.rand(-PI .. PI), lean, rng.rand(1) == 0)
      clip = WholePage
    for kind in kinds:
      clip =
        if kind == ckRect:
          s.addRectClip(clip)
        else:
          s.addPathClip(clip)
    s.addInk(ink, clip)
    rng = s.rng
    let wrong = s.wrongPixels
    doAssert wrong == 0,
      "a slanted picture is its slow count: " & $wrong & " pixels, round " & $round &
        ", scale " & $scale & ", lean " & $lean & ", " & $kinds & ", " & $ink

# See-through ink under clips at an angle: half of a full pixel lies just between two bytes,
# so what a boundary leaves behind by its rounding shows there.

const
  Cut = Box(x0: 15, y0: 20, x1: 85, y1: 75)
  AtAnAngle = [
    Turned.toPixels,
    [2.4, 1.8, 1.8, -2.4, -90, 150.3], # Turned and mirrored.
    [1.5, 0.4, 1.3, 1.1, -60.7, -20.2], # Slanted, the corners sharper on one side
    [-1.2, 0.9, 1.6, 0.5, 60.4, -40.9], # and on the other.
    [1.0, 0.2, 2.6, 1.0, -120.3, 0.6], # So far that they are 10 degrees.
  ]

proc somewhere(rng: var Rand): Point =
  ## Often on a coarse grid, so that sides line up and repeat.
  if rng.rand(3) == 0:
    at(rng.rand(0 .. 40).float64 * 4, rng.rand(0 .. 40).float64 * 4)
  else:
    at(rng.rand(-30.0 .. 180.0), rng.rand(-30.0 .. 180.0))

proc addPath(b: var DrawBuilder, rng: var Rand) =
  for _ in 0 .. rng.rand(2):
    b.moveTo(rng.somewhere)
    for _ in 0 .. rng.rand(5):
      if rng.rand(3) == 0:
        b.cubicTo(rng.somewhere, rng.somewhere, rng.somewhere)
      else:
        b.lineTo(rng.somewhere)
    if rng.rand(2) == 0:
      b.closePath()

proc addPen(b: var DrawBuilder, rng: var Rand, dashed: bool): int32 =
  var style = StrokeStyle(
    width: rng.sample([0'f32, 0.3, 1, 4, 8, 40]),
    cap: rng.rand(2).uint8,
    join: rng.rand(2).uint8,
    miterLimit: rng.sample([10'f32, 1, 1.5, 4]),
  )
  if rng.rand(3) == 0:
    style.pen = [
      rng.rand(0.2 .. 3.0).float32,
      rng.rand(-1.0 .. 1.0).float32,
      rng.rand(-1.0 .. 1.0).float32,
      rng.rand(0.2 .. 3.0).float32,
    ]
  var dashes: seq[float32] = @[]
  if dashed:
    dashes.add(rng.rand(0.5 .. 30.0).float32)
    for _ in 0 ..< rng.rand(3):
      dashes.add(rng.sample([0'f32, 1, 3, 4, 7, 20]))
    style.dashPhase = rng.sample([0'f32, 1, 2.5, -3])
  result = b.addStyle(style, dashes)

proc addSeeThrough(b: var DrawBuilder, rng: var Rand, kind: DrawKind, clip: ClipId) =
  let paint = b.addPaint(Paint(rgb: [rng.rand(255).byte, 0, 9]))
  var item = DrawItem(
    kind: kind, box: Page, paint: paint, clip: clip, alpha: rng.sample([0.5'f32, 0.25])
  )
  b.addPath(rng)
  case kind
  of dkStroke:
    item.style = b.addPen(rng, dashed = rng.rand(3) > 0)
    item.data = b.endPath().int32
  of dkGlyphs:
    # A letter as large as the path, its fill and its outline.
    let info = b.addGlyphInfo(GlyphInfo(outline: b.endPath().int32))
    var glyphs: seq[Glyph] = @[]
    for _ in 0 .. rng.rand(1):
      let pen = rng.somewhere
      glyphs.add(Glyph(x: pen.x - 60, y: pen.y - 60, info: info))
    let run = GlyphRun(
      font: b.addFont(DrawFont()),
      m: [1'f32, 0, 0, 1],
      mode: 2,
      stroke: paint,
      strokeAlpha: item.alpha,
    )
    item.style = b.addPen(rng, dashed = true)
    item.data = b.addGlyphRun(glyphs, run)
  else:
    item.data = b.endPath().int32
  b.addItem(item)

block dashBesideTile:
  # One pixel was 128 in a tile and 127 in the whole: the clip moves a dash that lies
  # beside the tile onto its side, and the tile had left it out.
  var b = initDrawBuilder(Page)
  let cut = b.addClip(WholePage, ckRect, Cut)
  b.add(@[@[at(140, 40), at(15, 65)]], close = false)
  b.addItem(
    DrawItem(
      kind: dkStroke,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [0'u8, 0, 0])),
      style: b.addStyle(StrokeStyle(width: 20, cap: 2), [4'f32, 12]),
      alpha: 0.5,
      clip: cut,
    )
  )
  discard draw(b.finish(), Turned)

block dashAfterAClip:
  # The rectangle of an item before has no say in which dashes show through a path.
  var pictures: array[2, seq[byte]]
  for i, before in [false, true]:
    var b = initDrawBuilder(Page)
    let
      cut = b.addClip(WholePage, ckRect, Cut)
      through = b.clip(@[Square])
      style = b.addStyle(StrokeStyle(width: 6), [9'f32, 4])
      paint = b.addPaint(Paint(rgb: [0'u8, 0, 0]))
    # The first stroke makes the mask, which the last one finds.
    for (alpha, clip) in [(1'f32, through), (0'f32, cut), (1'f32, through)]:
      if before or clip == through:
        b.add(@[@[at(110, 10), at(100, 140), at(30, 90)]], close = false)
        b.addItem(
          DrawItem(
            kind: dkStroke,
            data: b.endPath().int32,
            paint: paint,
            style: style,
            alpha: alpha,
            clip: clip,
          )
        )
    pictures[i] = draw(b.finish(), Turned)
  doAssert not pictures[0].isBlank and pictures[0] == pictures[1],
    "a dash shows whatever was drawn before it"

block seeThroughTiles:
  var rng = initRand(9)
  for round in 0 ..< 1000:
    var b = initDrawBuilder(Page)
    var clip = b.addClip(WholePage, ckRect, Cut)
    if round div 3 mod 4 == 0: # A mask, of the rectangle and a path inside it.
      clip = b.clip(@[Diamond], clip)
      if rng.rand(1) == 0:
        clip = b.addClip(clip, ckRect, Box(x0: 30, y0: 10, x1: 90, y1: 70))
    b.addSeeThrough(rng, [dkStroke, dkFill, dkGlyphs][round mod 3], clip)
    let
      (list, size) = (b.finish(), rng.sample([8, 16, 37, 64, 128, 256]))
      side = if size > 64: 300 else: Size
      view = PictureView(toPixels: rng.sample(AtAnAngle), width: side, height: side)
      whole = picture(list, list.shown([]), view, side * side)
    checkTiles(list, whole, view, size)

proc lay(list: DrawList, view: PictureView): tuple[c: Coverage, drawn: int] =
  ## The boundaries of the first item, a dashed stroke, and the count of its dashes.
  let item = list.items[0]
  var
    c = initCoverage(view.width, view.height, view.toPixels)
    s: Stroker
    points: seq[Vec] = @[]
  c.begin(c.pixels, list.clips[item.clip.int].box)
  s.stroke(
    c, list, item, view.toPixels, view.width, view.height, points, view.thinLines
  )
  result = (c, s.drawn)

proc sums(list: DrawList, view: PictureView): seq[int64] =
  ## The winding that a dashed stroke gives each pixel, before it is rounded to a byte.
  let c = list.lay(view).c
  result = newSeq[int64](view.width * view.height)
  for y in 0 ..< view.height:
    var winding = 0'i64
    for x in 0 ..< view.width:
      winding += c.cells[y * c.stride + x]
      result[y * view.width + x] = winding

block dashSums:
  # A byte tells a rounding in one of 700 strokes, the sums tell it in most of them.
  const
    Size = 120
    Tile = 40
  var rng = initRand(22)
  for round in 0 ..< 1000:
    var b = initDrawBuilder(Page)
    let clip = b.addClip(WholePage, ckRect, Cut)
    b.addPath(rng)
    let style = b.addPen(rng, dashed = true)
    b.addItem(
      DrawItem(
        kind: dkStroke,
        data: b.endPath().int32,
        paint: b.addPaint(Paint()),
        style: style,
        alpha: 1,
        clip: clip,
      )
    )
    let
      list = b.finish()
      view = PictureView(toPixels: rng.sample(AtAnAngle), width: Size, height: Size)
      whole = list.sums(view)
    for top in countup(0, Size - 1, Tile):
      for left in countup(0, Size - 1, Tile):
        var tile = PictureView(toPixels: view.toPixels, width: Tile, height: Tile)
        tile.toPixels[4] -= left.float64
        tile.toPixels[5] -= top.float64
        let part = list.sums(tile)
        for y in 0 ..< Tile:
          for x in 0 ..< Tile:
            doAssert part[y * Tile + x] == whole[(top + y) * Size + left + x],
              "a dash leaves the same in a tile as in the whole: round " & $round

block dashWork:
  # Dashes beyond a side of the clip: within a line, cut off by its end, around a corner.
  for points in [
    @[at(100, 30), at(100, 74)],
    @[at(100, 30), at(100, 36)],
    @[
      at(100, 30),
      at(104, 34),
      at(100, 38),
      at(104, 42),
      at(100, 46),
      at(104, 50),
      at(100, 54),
    ],
  ]:
    var b = initDrawBuilder(Page)
    let clip = b.addClip(WholePage, ckRect, Cut)
    b.add(@[points], close = false)
    b.addItem(
      DrawItem(
        kind: dkStroke,
        data: b.endPath().int32,
        paint: b.addPaint(Paint()),
        style: b.addStyle(StrokeStyle(width: 1, join: 1), [8'f32, 1]),
        alpha: 1,
        clip: clip,
      )
    )
    let drawn = b.finish().lay(Turned).drawn
    doAssert drawn == 0, "no dash beyond a clip at an angle is outlined: " & $drawn
