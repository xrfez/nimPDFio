## Reads the shapes of TrueType glyphs from the tables loca and glyf.
##
## A damaged glyph never raises: its good contours are kept and `GlyphOutline.incomplete` is
## set. Hinting instructions are skipped.

import ../[geometry, limits]
import ./[outline, sfnt, sfntcmap]

export GlyphOutline

const
  MaxPoints = 65536
    ## Points in one outline. It is as many as one simple glyph can number.
  # The flags of a point of a simple glyph.
  OnCurve = 0x01
  XShort = 0x02 ## x takes one byte, and `XSame` is its sign.
  YShort = 0x04
  Repeat = 0x08 ## The next byte says how many more points have these flags.
  XSame = 0x10 ## Without `XShort`: x is the one before, and takes no byte.
  YSame = 0x20
  HeaderSize = 10 ## The contour count and the glyph's box.

type
  ShapePoint = object
    x, y: float64 ## In font units.
    onCurve: bool

  Shape = object ## The contours read so far.
    points: seq[ShapePoint]
    ends: seq[int] ## For each contour, the index after its last point.
    incomplete: bool

  GlyphTables = object
    loca, glyf: Slice[int]
    longOffsets: bool

func u8At(data: string, table: Slice[int], pos: int): int =
  requireBytes(table, pos, 1)
  result = ord(data[table.a + pos])

func glyphTables(f: SfntFont): GlyphTables =
  ## Finds loca and glyf. A table that the end of the file cuts off counts as far as it goes,
  ## a missing one as empty.
  let format = i16At(f.data, f.tableRange("head"), 50)
  if format notin 0 .. 1:
    raise syntaxError(0, "font with an unknown loca format")
  result = GlyphTables(
    loca: f.presentPart("loca").table,
    glyf: f.presentPart("glyf").table,
    longOffsets: format == 1,
  )

func glyphBytes(
    data: string, tables: GlyphTables, glyph: int, incomplete: var bool
): Slice[int] =
  ## Returns where the glyph's description lies in `data`. It is empty for a glyph without a
  ## shape.
  var start, stop: int64
  if tables.longOffsets:
    start = u32At(data, tables.loca, 4 * glyph)
    stop = u32At(data, tables.loca, 4 * glyph + 4)
  else:
    start = 2 * u16At(data, tables.loca, 2 * glyph)
    stop = 2 * u16At(data, tables.loca, 2 * glyph + 2)
  result = 0 .. -1
  if stop < start or start > tables.glyf.len:
    incomplete = true
  else:
    if stop > tables.glyf.len:
      incomplete = true
      stop = tables.glyf.len
    result = tables.glyf.a + int(start) ..< tables.glyf.a + int(stop)

func contourEnds(
    data: string, glyph: Slice[int], contours: int
): tuple[ends: seq[int], points: int, sound: bool] =
  ## Reads how many points there are up to the end of each contour. Only the contours before
  ## the first that does not follow the one before it are returned. `points` is what the last
  ## entry says, and places the coordinates: none are returned when another entry passes it.
  result.sound = true
  if contours > 0:
    result.points = u16At(data, glyph, HeaderSize + 2 * (contours - 1)) + 1
  var last = 0
  for i in 0 ..< contours:
    let past = u16At(data, glyph, HeaderSize + 2 * i) + 1
    if past > result.points:
      return (@[], 0, false)
    if past <= last:
      result.sound = false
    elif result.sound:
      result.ends.add past
      last = past

func readFlags(
    data: string, glyph: Slice[int], pos: var int, count: int, incomplete: var bool
): seq[int] =
  result = newSeqOfCap[int](count)
  while result.len < count:
    let flag = u8At(data, glyph, pos)
    inc pos
    var times = 1
    if (flag and Repeat) != 0:
      times += u8At(data, glyph, pos)
      inc pos
    if times > count - result.len:
      incomplete = true
      times = count - result.len
    for _ in 1 .. times:
      result.add flag

func readDelta(
    data: string, glyph: Slice[int], pos: var int, flag, short, same: int
): int =
  ## Reads how far one coordinate of a point is from that of the point before.
  if (flag and short) != 0:
    result = u8At(data, glyph, pos)
    if (flag and same) == 0:
      result = -result
    inc pos
  elif (flag and same) == 0:
    result = i16At(data, glyph, pos)
    pos += 2

func readPoints(
    shape: var Shape, data: string, glyph: Slice[int], pos: var int, flags: seq[int]
) =
  ## Appends the points. All x stand before all y, so a point is added once its y is read.
  var xs = newSeq[int](flags.len)
  var x, y = 0
  for i, flag in flags:
    x += readDelta(data, glyph, pos, flag, XShort, XSame)
    xs[i] = x
  for i, flag in flags:
    y += readDelta(data, glyph, pos, flag, YShort, YSame)
    shape.points.add ShapePoint(
      x: float64(xs[i]), y: float64(y), onCurve: (flag and OnCurve) != 0
    )

func readSimple(shape: var Shape, data: string, glyph: Slice[int], contours: int) =
  ## Appends the contours of a simple glyph, as many as are whole.
  let (ends, count, sound) = contourEnds(data, glyph, contours)
  if not sound:
    shape.incomplete = true
  if count > MaxPoints - shape.points.len:
    shape.incomplete = true
  else:
    let first = shape.points.len
    try:
      var pos = HeaderSize + 2 * contours
      pos += 2 + u16At(data, glyph, pos) # The instructions.
      let flags = readFlags(data, glyph, pos, count, shape.incomplete)
      shape.readPoints(data, glyph, pos, flags)
    except PdfSyntaxError:
      shape.incomplete = true
    var kept = first
    for past in ends:
      if first + past <= shape.points.len:
        kept = first + past
        shape.ends.add kept
    shape.points.setLen(kept)

func readGlyph(shape: var Shape, data: string, tables: GlyphTables, glyph: int) =
  try:
    let bytes = glyphBytes(data, tables, glyph, shape.incomplete)
    if bytes.len > 0:
      requireBytes(bytes, 0, HeaderSize)
      let contours = i16At(data, bytes, 0)
      if contours >= 0:
        shape.readSimple(data, bytes, contours)
      else:
        shape.incomplete = true
  except PdfSyntaxError:
    shape.incomplete = true

func midpoint(a, b: ShapePoint): ShapePoint =
  ShapePoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, onCurve: true)

func toward(a, b: ShapePoint): ShapePoint =
  ## Two thirds of the way from `a` to `b`: where a cubic's handle stands for the quadratic
  ## curve from `a` with the control point `b`.
  ShapePoint(x: a.x + (b.x - a.x) * 2 / 3, y: a.y + (b.y - a.y) * 2 / 3)

func addSegment(
    path: var Path, scale: float64, verb: PathVerb, points: varargs[ShapePoint]
) =
  path.verbs.add verb
  for p in points:
    path.points.add Point(x: float32(p.x * scale), y: float32(p.y * scale))

func addContour(path: var Path, points: openArray[ShapePoint], scale: float64) =
  ## Draws one closed contour. Between two points off the curve lies one on it that the font
  ## does not store, so a contour can start off the curve or have no stored point on it.
  var
    first = 0
    past = points.len
    start: ShapePoint
  if points[0].onCurve:
    start = points[0]
    first = 1
  elif points[^1].onCurve:
    start = points[^1]
    dec past
  else:
    start = midpoint(points[0], points[^1])
  path.addSegment(scale, pvMove, start)
  var
    current = start
    control: ShapePoint
    curved = false

  template curveTo(target: ShapePoint) =
    let to = target
    path.addSegment(scale, pvCubic, toward(current, control), toward(to, control), to)
    current = to

  for i in first ..< past:
    let p = points[i]
    if p.onCurve:
      if curved:
        curveTo(p)
      else:
        path.addSegment(scale, pvLine, p)
        current = p
      curved = false
    else:
      if curved:
        curveTo(midpoint(control, p))
      control = p
      curved = true
  if curved:
    curveTo(start)
  path.addSegment(scale, pvClose)

func toPath(shape: Shape, scale: float64): Path =
  var first = 0
  for past in shape.ends:
    # A single point draws nothing. Fonts have them to place other parts by.
    if past - first > 1:
      result.addContour(shape.points.toOpenArray(first, past - 1), scale)
    first = past

func outline*(f: SfntFont, glyph: Natural): GlyphOutline {.raises: [].} =
  ## Returns the shape and width of a glyph of a TrueType font. A glyph without a shape, and
  ## one the font does not have, give an empty path. A font without the tables loca and glyf
  ## gives empty, incomplete outlines.
  ##
  ## A damaged glyph keeps the contours that could be read and is marked `incomplete`. One
  ## outline holds at most 65536 points.
  let scale = 1.0 / float64(f.unitsPerEm)
  if glyph < f.glyphCount:
    var shape = Shape()
    try:
      result.advance = float32(float64(f.advanceWidth(glyph)) * scale)
      shape.readGlyph(f.data, f.glyphTables, glyph)
    except PdfSyntaxError:
      shape.incomplete = true
    result.path = shape.toPath(scale)
    result.incomplete = shape.incomplete
