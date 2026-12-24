## Reads the shapes of TrueType glyphs from the tables loca and glyf.
##
## A composite glyph is made of other glyphs, moved and transformed. The finished outline
## stands with its metrics glyph's left edge at the left side bearing. A damaged glyph never
## raises: its good contours and parts are kept and `GlyphOutline.incomplete` is set. Hinting
## instructions are skipped.

import std/math
import ../[geometry, limits]
import ./[outline, sfnt, sfntcmap]

export GlyphOutline

const
  # What one outline may hold. They bound the time and memory that a font can ask for.
  MaxPoints = 65536 ## As many as one simple glyph can number.
  MaxParts = 1024 ## Far more than a letter with its marks has.
  MaxDepth = 16
    ## Composite glyphs inside one another. Real fonts need a few, so this leaves room.
  # The flags of a point of a simple glyph.
  OnCurve = 0x01
  XShort* = 0x02 ## x takes one byte, and `XSame` is its sign.
  YShort* = 0x04 ## y takes one byte, and `YSame` is its sign.
  Repeat* = 0x08 ## The next byte says how many more points have these flags.
  XSame* = 0x10 ## Without `XShort`: x is the one before, and takes no byte.
  YSame* = 0x20 ## Without `YShort`: y is the one before, and takes no byte.
  HeaderSize* = 10 ## The contour count and the glyph's box.
  # The flags of a part of a composite glyph.
  ArgsAreWords = 0x0001
  ArgsAreOffsets* = 0x0002 ## Else they are points to lay on one another.
  HaveScale = 0x0008
  MoreParts* = 0x0020 ## Another part follows this one.
  HaveXyScale = 0x0040
  HaveMatrix = 0x0080
  HaveInstructions* = 0x0100 ## The glyph has instructions after its last part.
  UseMyMetrics = 0x0200
  ScaledOffset = 0x0800
  UnscaledOffset = 0x1000

type
  ShapePoint = object
    x, y: float64 ## In font units.
    onCurve: bool

  Shape = object ## The contours read so far.
    points: seq[ShapePoint]
    ends: seq[int] ## For each contour, the index after its last point.
    incomplete: bool
    chain: seq[int] ## The glyphs being read, each a part of the one before.
    pointsLeft: int = MaxPoints
      ## Points that may still be read, also counting those of parts that were dropped.
    partsLeft: int = MaxParts

  GlyphTables* = object ## Where a font has its outlines.
    loca, glyf: Slice[int]
    longOffsets: bool

  Part* = object ## One glyph inside a composite glyph.
    flags*: int ## Which fields follow and how the part is placed, as the font has them.
    glyph*: int ## The number of the glyph that is the part.
    arg1*, arg2*: int
      ## An offset, or a point of the glyph so far and the point of this part to lay on it.
    xx, xy, yx, yy: float64 ## x becomes xx x + xy y, y becomes yx x + yy y.

  Metrics = object ## The glyph that gives another its width and its place.
    glyph: int ## -1 when a part gives none.
    xMin: int ## The left edge of that glyph's box, 0 for a glyph without a shape.

func u8At*(data: string, table: Slice[int], pos: int): int =
  ## Reads the byte at `pos` bytes into the table.
  requireBytes(table, pos, 1)
  result = ord(data[table.a + pos])

func glyphTables*(f: SfntFont): GlyphTables =
  ## Finds loca and glyf. A table that the end of the file cuts off counts as far as it goes,
  ## a missing one as empty.
  ##
  ## Raises `PdfSyntaxError` when head does not say how loca holds its numbers.
  let format = i16At(f.data, f.tableRange("head"), 50)
  if format notin 0 .. 1:
    raise syntaxError(0, "font with an unknown loca format")
  result = GlyphTables(
    loca: f.presentPart("loca").table,
    glyf: f.presentPart("glyf").table,
    longOffsets: format == 1,
  )

func glyphBytes*(
    data: string, tables: GlyphTables, glyph: int, incomplete: var bool
): Slice[int] =
  ## Returns where the glyph's description lies in `data`. It is empty for a glyph without a
  ## shape. Sets `incomplete` when loca runs backward here or leads past the end of glyf.
  ##
  ## Raises `PdfSyntaxError` when loca ends before the glyph's entries.
  var start, stop: int64
  if tables.longOffsets:
    start = u32At(data, tables.loca, 4 * glyph)
    stop = u32At(data, tables.loca, 4 * glyph + 4)
  else:
    start = 2 * u16At(data, tables.loca, 2 * glyph)
    stop = 2 * u16At(data, tables.loca, 2 * glyph + 2)
  result = 0 .. -1
  if stop < start:
    incomplete = true
  else:
    if stop > tables.glyf.len:
      incomplete = true
      stop = tables.glyf.len
    result = tables.glyf.a + int(min(start, stop)) ..< tables.glyf.a + int(stop)

func contourEnds*(
    data: string, glyph: Slice[int], contours: int
): tuple[ends: seq[int], points: int, sound: bool] =
  ## Reads how many points there are up to the end of each contour. Only the contours before
  ## the first that does not follow the one before it are returned. `points` is what the last
  ## entry says, and places the coordinates: none are returned when another entry passes it.
  result.sound = true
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
  if count > shape.pointsLeft:
    shape.incomplete = true
  else:
    shape.pointsLeft -= count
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

func readScale(data: string, glyph: Slice[int], pos: var int): float64 =
  ## Reads a number with 14 bits after the point.
  result = float64(i16At(data, glyph, pos)) / 16384
  pos += 2

func readArg(data: string, glyph: Slice[int], pos: var int, flags: int): int =
  ## Reads an offset, which has a sign, or a point number, which has none.
  let signed = (flags and ArgsAreOffsets) != 0
  if (flags and ArgsAreWords) != 0:
    result =
      if signed:
        i16At(data, glyph, pos)
      else:
        u16At(data, glyph, pos)
    pos += 2
  else:
    result = u8At(data, glyph, pos)
    if signed and result >= 0x80:
      result -= 0x100
    inc pos

func readPart*(data: string, glyph: Slice[int], pos: var int): Part =
  ## Reads the part that stands `pos` bytes into the composite glyph, and moves `pos` past it.
  result = Part(
    flags: u16At(data, glyph, pos), glyph: u16At(data, glyph, pos + 2), xx: 1, yy: 1
  )
  pos += 4
  result.arg1 = readArg(data, glyph, pos, result.flags)
  result.arg2 = readArg(data, glyph, pos, result.flags)
  if (result.flags and HaveScale) != 0:
    result.xx = readScale(data, glyph, pos)
    result.yy = result.xx
  elif (result.flags and HaveXyScale) != 0:
    result.xx = readScale(data, glyph, pos)
    result.yy = readScale(data, glyph, pos)
  elif (result.flags and HaveMatrix) != 0:
    result.xx = readScale(data, glyph, pos)
    result.yx = readScale(data, glyph, pos)
    result.xy = readScale(data, glyph, pos)
    result.yy = readScale(data, glyph, pos)

func transformed(part: Part, x, y: float64): tuple[x, y: float64] =
  (part.xx * x + part.xy * y, part.yx * x + part.yy * y)

func wholeUnits(x: float64): float64 =
  ## Rounds to a whole font unit, half away from zero.
  if x >= 0:
    floor(x + 0.5)
  else:
    ceil(x - 0.5)

func scaledOffset(part: Part): tuple[x, y: float64] =
  ## Scales an offset by the lengths of the matrix rows, then rounds.
  (
    wholeUnits(float64(part.arg1) * hypot(part.xx, part.xy)),
    wholeUnits(float64(part.arg2) * hypot(part.yx, part.yy)),
  )

func place(shape: var Shape, part: Part, first, mark: int): bool =
  ## Transforms the points from `mark` on, those of `part`, and moves them to their place in
  ## the glyph whose points start at `first`. Returns false when the place is unknown.
  for p in shape.points.toOpenArray(mark, shape.points.high).mitems:
    (p.x, p.y) = part.transformed(p.x, p.y)
  result = true
  var dx, dy = 0.0
  if (part.flags and ArgsAreOffsets) != 0:
    (dx, dy) = (float64(part.arg1), float64(part.arg2))
    if (part.flags and (ScaledOffset or UnscaledOffset)) == ScaledOffset:
      (dx, dy) = part.scaledOffset()
  # Point numbers mean nothing once a point before them may be missing.
  elif not shape.incomplete and part.arg1 < mark - first and
      part.arg2 < shape.points.len - mark:
    let
      onto = shape.points[first + part.arg1]
      laid = shape.points[mark + part.arg2]
    (dx, dy) = (onto.x - laid.x, onto.y - laid.y)
  else:
    result = false
  for i in mark ..< shape.points.len:
    shape.points[i].x += dx
    shape.points[i].y += dy

func readGlyph(
  shape: var Shape, f: SfntFont, tables: GlyphTables, glyph: int
): Metrics {.raises: [].}

func addPart(
    shape: var Shape, f: SfntFont, tables: GlyphTables, part: Part, first: int
): Metrics =
  ## Appends one part of the composite glyph whose points start at `first`. Returns the
  ## metrics that the part gives to the whole, or glyph -1.
  result = Metrics(glyph: -1)
  if part.glyph >= f.glyphCount or part.glyph in shape.chain or
      shape.chain.len > MaxDepth:
    shape.incomplete = true
  else:
    let
      mark = shape.points.len
      contours = shape.ends.len
      metrics = shape.readGlyph(f, tables, part.glyph)
    if not shape.place(part, first, mark):
      shape.points.setLen(mark)
      shape.ends.setLen(contours)
      shape.incomplete = true
    elif (part.flags and UseMyMetrics) != 0:
      result = metrics

func readComposite(
    shape: var Shape, f: SfntFont, tables: GlyphTables, glyph: Slice[int]
): Metrics =
  ## Appends the parts of a composite glyph. Returns the metrics of the last part that gives
  ## its own, or glyph -1.
  result = Metrics(glyph: -1)
  # Until the end, `incomplete` speaks of this glyph's parts alone.
  let before = shape.incomplete
  shape.incomplete = false
  try:
    let first = shape.points.len
    var pos = HeaderSize
    var more = true
    while more:
      let part = readPart(f.data, glyph, pos)
      if shape.partsLeft == 0:
        shape.incomplete = true
        break
      dec shape.partsLeft
      let metrics = shape.addPart(f, tables, part, first)
      if metrics.glyph >= 0:
        result = metrics
      more = (part.flags and MoreParts) != 0
  except PdfSyntaxError:
    shape.incomplete = true
  shape.incomplete = shape.incomplete or before

func readGlyph(
    shape: var Shape, f: SfntFont, tables: GlyphTables, glyph: int
): Metrics =
  ## Appends the glyph's contours. Returns the metrics it is drawn with: its own, or those of
  ## the part of a composite glyph that gives them.
  result = Metrics(glyph: glyph)
  shape.chain.add glyph
  try:
    let bytes = glyphBytes(f.data, tables, glyph, shape.incomplete)
    if bytes.len > 0:
      requireBytes(bytes, 0, HeaderSize)
      let contours = i16At(f.data, bytes, 0)
      # Without contours there is no shape, and FreeType takes no notice of the box.
      if contours != 0:
        result.xMin = i16At(f.data, bytes, 2)
      if contours > 0:
        shape.readSimple(f.data, bytes, contours)
      elif contours < 0:
        let metrics = shape.readComposite(f, tables, bytes)
        if metrics.glyph >= 0:
          result = metrics
  except PdfSyntaxError:
    shape.incomplete = true
  discard shape.chain.pop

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
  ## A composite glyph takes the width and the left side bearing of a part that asks for
  ## them. After every part is placed, the glyph moves so that the left edge of the box of
  ## the glyph that gives the bearing stands at the bearing. The offset of a part is scaled by
  ## the lengths of its matrix rows only when the font says so, and that scale does not rotate
  ## the offset.
  ##
  ## A damaged glyph keeps the contours and parts that could be read and is marked
  ## `incomplete`. So does a glyph that holds itself, without that part, and one that passes
  ## a limit: 65536 points, 1024 parts, or parts nested 16 deep. A part that is placed by
  ## matching points is left out when an earlier part of its glyph is not whole. A missing
  ## left side bearing moves nothing, and a glyph that has points is then incomplete. A
  ## glyph without a shape that gives the bearing has its left edge at 0.
  let scale = 1.0 / float64(f.unitsPerEm)
  if glyph < f.glyphCount:
    var
      shape = Shape()
      metrics = Metrics(glyph: int(glyph))
    try:
      metrics = shape.readGlyph(f, f.glyphTables, glyph)
    except PdfSyntaxError:
      shape.incomplete = true
    try:
      result.advance = float32(float64(f.advanceWidth(metrics.glyph)) * scale)
    except PdfSyntaxError:
      shape.incomplete = true
    if shape.points.len > 0:
      # The left edge of the metrics glyph's box stands at its bearing, as in FreeType.
      try:
        let move = float64(f.leftSideBearing(metrics.glyph) - metrics.xMin)
        for p in shape.points.mitems:
          p.x += move
      except PdfSyntaxError:
        shape.incomplete = true
    result.path = shape.toPath(scale)
    result.incomplete = shape.incomplete
