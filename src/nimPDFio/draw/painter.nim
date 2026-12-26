## Keeps the state that the operators of a page's content set, and puts what they paint
## into the page's list.

import std/[fenv, hashes, math, options, tables]
import ../[geometry, limits, objects, reader]
import ./[build, list, resources, scan, textstate, visibility]
from ../doc/pages import PdfBox

const
  Unset = -1'i32
  MaxCoordinate = maximumPositiveValue(float32)
  SolidLine = 0'i32 ## Index in `Painter.dashes` of the pattern without lengths.

type
  DrawFeature* = enum
    ## What a page can hold that its drawing lacks or shows otherwise. `$` gives the name.
    dfText = "text"
    dfStandIn = "stand-in fonts"
    dfImage = "images"
    dfForm = "forms"
    dfShading = "shadings"
    dfPattern = "patterns"
    dfBlendMode = "blend modes"
    dfGroup = "transparency groups"
    dfSoftMask = "soft masks"
    dfColourSpace = "colour spaces"
    dfLayer = "layers"
    dfDamage = "damaged operators"
    dfContent = "unreadable content streams"

  Colour = object
    space: ColourSpace
    patterned: bool ## Painted with a pattern, so `rgb` does not count.
    rgb: array[3, uint8]
    paint: int32 = Unset ## Index in the list once something was painted with it.

  LineStyle = object ## The entries of the graphics state that shape a stroke.
    width: float32 = 1
    miterLimit: float32 = 10
    dashPhase: float32
    pen: array[4, float32] = [1'f32, 0, 0, 1]
    cap*, join*: uint8
    dash: int32 ## Index in `Painter.dashes`.

  GraphicsState = object
    matrix*: Matrix = IdentityMatrix
    clip, masked: ClipId
    mask: int32 = Unset
    maskBounds: Box
    fill*, stroke*: Colour
    blend: BlendMode
    fillAlpha: float32 = 1
    strokeAlpha: float32 = 1
    alphaIsShape: bool ## `/AIS`.
    line*: LineStyle
    style: int32 = Unset ## Index of `line` in the list once something was stroked.
    text*: TextParams
    font*: int32 = NoFont ## Index in the fonts of the page.

  Subpath = enum
    spNone ## No current point.
    spMoved ## A starting point that is not in the path yet.
    spOpen
    spClosed ## The current point is the start of the subpath just closed.

  MaskPath* = object ## The path suspended while the content of a mask runs.
    subpath: Subpath
    start, current: UserPoint
    verbs: seq[PathVerb]
    points: seq[UserPoint]
    rule: ClipRule

  UserPoint = tuple[x, y: float64]
    ## A point as the content wrote it. The matrix has not placed it on the page yet.

  ClipRule* = enum
    ## How the path under construction clips what follows it.
    crNone ## Not at all.
    crNonZero
    crEvenOdd

  Painter* = object ## The list being made. Construct with `initPainter`.
    builder*: DrawBuilder
    marks*: Visibility ## Says when what is painted shows.
    state*: GraphicsState
    saved: seq[GraphicsState]
    floor: int ## How many of `saved` belong to content around the one that is running.
    subpath: Subpath
    start, current: UserPoint
    verbs: seq[PathVerb] ## Of the open path. It goes to the builder when it ends.
    points: seq[UserPoint] ## Of the open path. Both are emptied and used again.
    maxPoints: int ## How many `points` may hold.
    clipRule*: ClipRule ## Set by `W` and `W*`, carried out once the path is painted.
    dashes: seq[seq[float32]]
    dashIds: Table[seq[float32], int32]
    styles: Table[LineStyle, int32]
    paints: Table[array[3, uint8], int32]
    counts*: array[DrawFeature, int] ## How often each was told.
    name: string ## Used again for each name operand, as is `lengths` for each dash.
    lengths*: seq[float32]

  Painting* = object ## What a painting operator does with the path.
    close, fill, evenOdd, stroke: bool

func initPainter*(page: Box, marks: sink Visibility, limits: PdfLimits): Painter =
  ## Starts the list of a page.
  let poolLen = clamp(limits.maxPoolLen, 1, int32.high.int)
  Painter(
    builder: initDrawBuilder(page, maxPoolLen = poolLen),
    marks: marks,
    maxPoints: poolLen,
    dashes: @[newSeq[float32]()],
  )

proc tell*(p: var Painter, feature: DrawFeature) {.inline.} =
  ## Counts something that the list lacks.
  inc p.counts[feature]

# Path construction

proc addPoint(p: var Painter, point: UserPoint) {.inline.} =
  # The builder counts the points only once the path ends, which it may never do.
  if p.points.len >= p.maxPoints:
    raise limitError("maxPoolLen")
  p.points.add point

proc startSegment(p: var Painter): bool =
  ## Makes the path ready for a segment. False means there is no point to draw from.
  # A point no segment follows never gets here, so it cannot widen the path's bounds.
  if p.subpath in {spMoved, spClosed}:
    p.verbs.add pvMove
    p.addPoint(p.start)
    p.subpath = spOpen
  result = p.subpath == spOpen

proc move(p: var Painter, to: UserPoint) =
  ## Only notes the point. It joins the path when a segment starts there.
  p.start = to
  p.current = to
  p.subpath = spMoved

proc line(p: var Painter, to: UserPoint): bool =
  result = p.startSegment()
  if result:
    p.verbs.add pvLine
    p.addPoint(to)
    p.current = to

proc curve(p: var Painter, a, c, to: UserPoint): bool =
  result = p.startSegment()
  if result:
    p.verbs.add pvCubic
    p.addPoint(a)
    p.addPoint(c)
    p.addPoint(to)
    p.current = to

proc close(p: var Painter): bool =
  ## Closing twice is common, as in `re h`, and changes nothing.
  result = p.subpath == spClosed or p.startSegment()
  if p.subpath == spOpen:
    p.verbs.add pvClose
    p.current = p.start
    p.subpath = spClosed

proc rectangle(p: var Painter, x, y, width, height: float64) =
  p.move((x, y))
  discard p.line((x + width, y))
  discard p.line((x + width, y + height))
  discard p.line((x, y + height))
  discard p.close()

proc clearPath(p: var Painter) =
  ## Leaves no path open. The room it took serves the next one.
  p.verbs.setLen(0)
  p.points.setLen(0)
  p.subpath = spNone

proc placePath(p: var Painter) =
  ## Hands the open path to the builder, with each point where the matrix now in force
  ## puts it. PdfValueError when that is too far away for the list.
  let m = p.state.matrix
  var first = 0 # Of the points that belong to the verb.
  template placed(i: int): Point =
    m.apply(p.points[first + i].x, p.points[first + i].y)

  for verb in p.verbs:
    case verb
    of pvMove:
      p.builder.moveTo(placed(0))
      first += 1
    of pvLine:
      p.builder.lineTo(placed(0))
      first += 1
    of pvCubic:
      p.builder.cubicTo(placed(0), placed(1), placed(2))
      first += 3
    of pvClose:
      p.builder.closePath()

proc extendPath*(
    p: var Painter, s: ContentScanner, operator: OperatorCode, needed: int
): bool =
  ## Carries out one operator of path construction. False means it is left out.
  template n(i: int): float64 =
    s.number(needed - i)

  template at(i: int): UserPoint =
    (n(i), n(i + 1))

  result = true
  case operator
  of op"m":
    p.move(at(0))
  of op"l":
    result = p.line(at(0))
  of op"c":
    result = p.curve(at(0), at(2), at(4))
  of op"v":
    result = p.curve(p.current, at(0), at(2))
  of op"y":
    result = p.curve(at(0), at(2), at(2))
  of op"re":
    p.rectangle(n(0), n(1), n(2), n(3))
  else:
    result = p.close()

# Colours

func toByte(component: float64): uint8 =
  uint8(round(clamp(component, 0.0, 1.0) * 255))

func rgbOf(space: ColourSpace, c: openArray[float64]): array[3, uint8] =
  ## The colour with the components `c`, which is black when no device space has as many.
  result = [0'u8, 0, 0]
  let device =
    if space == csOther or space == csUnknown:
      case c.len
      of 1: csGrey
      of 3: csRgb
      of 4: csCmyk
      else: csOther
    else:
      space
  case device
  of csGrey:
    result = [c[0].toByte, c[0].toByte, c[0].toByte]
  of csRgb:
    result = [c[0].toByte, c[1].toByte, c[2].toByte]
  of csCmyk:
    for i in 0 .. 2:
      result[i] = toByte(1 - min(1.0, clamp(c[i], 0.0, 1.0) + clamp(c[3], 0.0, 1.0)))
  else:
    discard

proc setComponents(colour: var Colour, s: ContentScanner, count: int) =
  ## Takes the last `count` numbers as a colour in the space that is in force.
  var components: array[4, float64]
  let used = min(count, components.len)
  for i in 0 ..< used:
    components[i] = s.number(count - i)
  let rgb =
    if count > components.len:
      [0'u8, 0, 0]
    else:
      rgbOf(colour.space, components.toOpenArray(0, used - 1))
  colour.patterned = false
  if rgb != colour.rgb:
    colour.rgb = rgb
    colour.paint = Unset

proc setDevice*(colour: var Colour, space: ColourSpace, s: ContentScanner, count: int) =
  ## Sets a device space and the last `count` numbers as a colour in it.
  colour.space = space
  colour.setComponents(s, count)

proc setSpace(colour: var Colour, space: ColourSpace) =
  ## Every space starts black here, a pattern space without a pattern.
  colour = Colour(space: space, patterned: space == csPattern)

proc selectSpace*(
    p: var Painter,
    r: var PdfReader,
    res: var Resources,
    s: ContentScanner,
    colour: var Colour,
): bool =
  ## Carries out `cs` and `CS`. False when the name leads to no colour space.
  result = s.readName(1, p.name)
  if result:
    let space = res.colourSpace(r, p.name)
    colour.setSpace(space)
    if space == csOther:
      p.tell(dfColourSpace)
    result = space != csUnknown

proc setColour*(p: var Painter, s: ContentScanner, colour: var Colour): bool =
  ## Carries out `sc` and `scn`, whose operands depend on the colour space.
  result = true
  if s.readName(1, p.name):
    colour.patterned = true
  else:
    let needed =
      case colour.space
      of csGrey:
        1
      of csRgb:
        3
      of csCmyk:
        4
      else:
        max(1, s.numbers)
    result = colour.space != csPattern and s.numbers >= needed
    if result:
      colour.setComponents(s, min(needed, 64))
      # A pattern name and its tint are the operands, not a surplus.
      if s.count != needed:
        result = false

proc paintOf(p: var Painter, colour: var Colour): int32 =
  ## The index of a plain colour in the list, where equal ones are stored once.
  if colour.paint == Unset:
    colour.paint = p.paints.getOrDefault(colour.rgb, Unset)
    if colour.paint == Unset:
      colour.paint = p.builder.addPaint(Paint(kind: pkColour, rgb: colour.rgb))
      p.paints[colour.rgb] = colour.paint
  result = colour.paint

# Graphics state

proc save*(p: var Painter, limits: PdfLimits) =
  ## Carries out `q`.
  if p.saved.len >= limits.maxStateDepth:
    raise limitError("maxStateDepth")
  p.saved.add p.state

proc restore*(p: var Painter): bool =
  ## Carries out `Q`. False without a `q` in the same content.
  result = p.saved.len > p.floor
  if result:
    p.state = p.saved.pop()

proc transform*(p: var Painter, m: Matrix) =
  ## Carries out `cm`.
  p.state.matrix = p.state.matrix * m
  for i in 0 .. 3:
    p.state.line.pen[i] = float32(p.state.matrix[i])
  p.state.style = Unset

proc setWidth*(p: var Painter, width: float64): bool =
  ## Carries out `w`. False for a negative width.
  result = width >= 0
  if result:
    p.state.line.width = float32(width)
    p.state.style = Unset

proc setMiterLimit*(p: var Painter, limit: float64): bool =
  ## Carries out `M`. False for a limit that is not positive.
  result = limit > 0
  if result:
    p.state.line.miterLimit = float32(limit)
    p.state.style = Unset

proc setShape*(p: var Painter, shape: var uint8, code: float64): bool =
  ## Sets a cap or a join, which are one of three codes.
  result = code in [0.0, 1.0, 2.0]
  if result:
    shape = uint8(code)
    p.state.style = Unset

proc dashIndex(p: var Painter, lengths: seq[float32], limits: PdfLimits): int32 =
  ## Where `lengths` are kept, with equal ones kept once. `Unset` for a negative length.
  ## Lengths that are all zero would never advance, so they give the solid line.
  var total = 0'f32
  for length in lengths:
    if not (length >= 0):
      return Unset
    total += length
  result = SolidLine
  if total > 0:
    result = p.dashIds.getOrDefault(lengths, Unset)
    if result == Unset:
      if p.dashes.len >= limits.maxPoolLen:
        raise limitError("maxPoolLen")
      result = int32(p.dashes.len)
      p.dashes.add lengths
      p.dashIds[lengths] = result

proc useDash(p: var Painter, index: int32, phase: float64) =
  p.state.line.dash = index
  p.state.line.dashPhase =
    if index == SolidLine:
      0'f32
    else:
      float32(phase)
  p.state.style = Unset

proc setDash*(p: var Painter, phase: float64, limits: PdfLimits): bool =
  ## Carries out `d` for `p.lengths`.
  let index = p.dashIndex(p.lengths, limits)
  if index != Unset:
    p.useDash(index, phase)
  result = index > SolidLine or p.lengths.len == 0

proc setDash*(p: var Painter, change: var StateChange, limits: PdfLimits) =
  ## Looks at the lengths only the first time, however often `gs` names the dictionary.
  if change.dashIndex == Unset:
    change.dashIndex = p.dashIndex(change.dashes.get, limits)
    if change.dashIndex <= SolidLine and change.dashes.get.len > 0:
      change.faulty = true
    if change.dashIndex == Unset:
      change.dashes = none(seq[float32])
  if change.dashes.isSome:
    p.useDash(change.dashIndex, change.dashPhase.get)

proc setAlpha(alpha: var float32, value: float64) =
  alpha = float32(clamp(value, 0.0, 1.0))

proc apply*(p: var Painter, change: var StateChange, limits: PdfLimits): bool =
  ## Sets what a dictionary of `/ExtGState` holds. False when a part of it is unusable.
  if change.dashes.isSome:
    p.setDash(change, limits)
  result = not change.faulty
  if change.blend.isSome:
    p.state.blend = change.blend.get
  if change.oddBlend:
    p.tell(dfBlendMode)
  if change.width.isSome:
    result = p.setWidth(change.width.get) and result
  if change.cap.isSome:
    result = p.setShape(p.state.line.cap, change.cap.get) and result
  if change.join.isSome:
    result = p.setShape(p.state.line.join, change.join.get) and result
  if change.miterLimit.isSome:
    result = p.setMiterLimit(change.miterLimit.get) and result
  if change.fillAlpha.isSome:
    p.state.fillAlpha.setAlpha(change.fillAlpha.get)
  if change.strokeAlpha.isSome:
    p.state.strokeAlpha.setAlpha(change.strokeAlpha.get)
  if change.alphaIsShape.isSome:
    p.state.alphaIsShape = change.alphaIsShape.get

func hash(line: LineStyle): Hash =
  var h: Hash = 0
  for field in line.fields:
    h = h !& hash(field)
  result = !$h

func toStyle(line: LineStyle): StrokeStyle =
  StrokeStyle(
    width: line.width,
    pen: line.pen,
    miterLimit: line.miterLimit,
    cap: line.cap,
    join: line.join,
    dashPhase: line.dashPhase,
  )

proc strokeStyle(p: var Painter): int32 =
  ## The index of the line style in the list, where equal ones are stored once.
  if p.state.style == Unset:
    let line = p.state.line
    p.state.style = p.styles.getOrDefault(line, Unset)
    if p.state.style == Unset:
      p.state.style = p.builder.addStyle(line.toStyle, p.dashes[line.dash])
      p.styles[line] = p.state.style
  result = p.state.style

# Painting

func painting*(operator: OperatorCode): Painting =
  ## What an operator that ends a path does with it.
  case operator
  of op"S":
    Painting(stroke: true)
  of op"s":
    Painting(close: true, stroke: true)
  of op"f", op"F":
    Painting(fill: true)
  of op"f*":
    Painting(fill: true, evenOdd: true)
  of op"B":
    Painting(fill: true, stroke: true)
  of op"B*":
    Painting(fill: true, evenOdd: true, stroke: true)
  of op"b":
    Painting(close: true, fill: true, stroke: true)
  of op"b*":
    Painting(close: true, fill: true, evenOdd: true, stroke: true)
  else:
    Painting() # `n` only ends the path.

proc withoutPatterns(p: var Painter, how: Painting): Painting =
  ## Leaves out the parts that a pattern paints, and tells of it.
  result = how
  result.fill = how.fill and not p.state.fill.patterned
  result.stroke = how.stroke and not p.state.stroke.patterned
  if result != how:
    p.tell(dfPattern)

func hasMask*(p: Painter): bool =
  ## Whether a soft mask is in force.
  p.state.mask != Unset

proc setMask*(p: var Painter, mask: int32, bounds = EmptyBox) =
  ## Set the mask separately from the clip. Make their link only when it is used.
  if p.state.mask != mask:
    p.state.mask = mask
    p.state.maskBounds = bounds
    p.state.masked = WholePage

proc setClip(p: var Painter, clip: ClipId) {.inline.} =
  p.state.clip = clip
  p.state.masked = WholePage

proc itemClip(p: var Painter): ClipId {.inline.} =
  result = p.state.clip
  if p.hasMask():
    if p.state.masked == WholePage:
      let bounds =
        if p.builder.inKnockout: p.builder.pageBounds else: p.state.maskBounds
      p.state.masked = p.builder.addClip(result, ckMask, bounds, p.state.mask)
    result = p.state.masked

proc addItems(p: var Painter, how: Painting, path, style: int32) =
  if how.fill:
    p.builder.addItem(
      DrawItem(
        kind: dkFill,
        blend: p.state.blend,
        alphaIsShape: p.state.alphaIsShape,
        evenOdd: how.evenOdd,
        alpha: p.state.fillAlpha,
        vis: p.marks.current,
        clip: p.itemClip(),
        paint: p.paintOf(p.state.fill),
        data: path,
      )
    )
  if how.stroke:
    p.builder.addItem(
      DrawItem(
        kind: dkStroke,
        blend: p.state.blend,
        alphaIsShape: p.state.alphaIsShape,
        alpha: p.state.strokeAlpha,
        vis: p.marks.current,
        clip: p.itemClip(),
        paint: p.paintOf(p.state.stroke),
        style: style,
        data: path,
      )
    )

proc areOneThing(p: Painter, parts: Painting): bool =
  ## Whether an area and its outline have to be a group, in which the line replaces the area
  ## under it. Where both are opaque and in the normal mode, it covers that anyway.
  parts.fill and parts.stroke and (
    p.state.fillAlpha < 1 or p.state.strokeAlpha < 1 or p.state.blend != bmNormal or
    p.hasMask()
  )

proc addParts(p: var Painter, how: Painting, path, style: int32) =
  ## Puts what one operator paints into the list.
  if p.areOneThing(how):
    # Each part has its own clip and opacity, and the group none.
    let masked = p.state.masked
    p.state.masked = WholePage
    discard p.builder.beginGroup(vis = p.marks.current, knockout = true)
    p.addItems(how, path, style)
    p.builder.endGroup()
    p.state.masked = masked
  else:
    p.addItems(how, path, style)

proc clipToBox(p: var Painter, box: Box) =
  ## Cuts what follows to a rectangle on the page. One without area hides all of it.
  # An empty rectangle has to hide even a hairline on its edge.
  let area = if box.x0 < box.x1 and box.y0 < box.y1: box else: EmptyBox
  p.setClip(p.builder.addClip(p.state.clip, ckRect, area))

proc usePath(p: var Painter, how: Painting) =
  ## Paints the path, then clips with it. The list keeps it once for both, or not at all
  ## when neither needs it.
  var parts = p.withoutPatterns(how)
  if parts.fill and p.state.strokeAlpha == 0:
    # As viewers have it: the line does not even take away the area under it.
    parts.stroke = false
  let
    clips = p.clipRule != crNone
    rect =
      if clips:
        p.builder.pendingRect
      else:
        none(Box)
    clipsWithPath = clips and rect.isNone
  if parts.fill or parts.stroke or clipsWithPath:
    # The style comes first: when it is refused, the path is still pending.
    let
      style =
        if parts.stroke:
          p.strokeStyle()
        else:
          0
      path = p.builder.endPath()
    p.addParts(parts, path.int32, style)
    if clipsWithPath:
      p.setClip(
        p.builder.addPathClip(p.state.clip, path, evenOdd = p.clipRule == crEvenOdd)
      )
  else:
    p.builder.dropPath()
  if rect.isSome:
    p.clipToBox(rect.get)

proc clipWithoutSegments(p: var Painter): bool =
  ## Clips with a path that draws nothing. False when there is not even a point.
  result = p.subpath != spNone
  if p.subpath == spMoved:
    p.clipToBox(box([p.state.matrix.apply(p.start.x, p.start.y)]))

proc paintPath*(p: var Painter, how: Painting): bool =
  ## Ends the path. A clip it sets holds from here on, not for what the path paints.
  ## False when the path is left out because the builder refused a number, or when there
  ## is none to clip with.
  result = true
  try:
    if how.close and p.subpath in {spMoved, spOpen}:
      discard p.close()
    if p.verbs.len > 0:
      p.placePath()
      p.usePath(how)
    elif p.clipRule != crNone:
      result = p.clipWithoutSegments()
  except PdfValueError:
    p.builder.dropPath()
    result = false
  p.clearPath()
  p.clipRule = crNone

proc leavePath(p: var Painter) =
  ## Leaves out a path that is never painted, and the clip it was to set.
  if p.verbs.len > 0 or p.clipRule != crNone:
    p.tell(dfDamage)
  p.clearPath()
  p.clipRule = crNone

# Text

proc addText*(
    p: var Painter, glyphs: openArray[Glyph], run: sink GlyphRun, outlines: Box
): bool =
  ## Puts the glyphs of one operator into the list with the colours in force. `outlines` is
  ## the box of their shapes. The item stays also when nothing of it is painted, so that
  ## its text can be found. False when it lacks its stroke because the builder refused it.
  const Reach =
    Box(x0: -MaxCoordinate, y0: -MaxCoordinate, x1: MaxCoordinate, y1: MaxCoordinate)
  let
    asked =
      Painting(fill: run.mode in {0'u8, 2, 4, 6}, stroke: run.mode in {1'u8, 2, 5, 6})
    parts = p.withoutPatterns(asked)
  var
    style = 0'i32
    bounds = if asked.fill or asked.stroke: outlines else: EmptyBox
  result = true
  if parts.stroke:
    try:
      style = p.strokeStyle()
      run.stroke = p.paintOf(p.state.stroke)
      run.strokeAlpha = p.state.strokeAlpha
      bounds = bounds.grown(strokeOutset(p.state.line.toStyle)).intersection(Reach)
    except PdfValueError:
      result = false
  p.builder.addItem(
    DrawItem(
      kind: dkGlyphs,
      blend: p.state.blend,
      alphaIsShape: p.state.alphaIsShape,
      box: bounds,
      alpha: p.state.fillAlpha,
      vis: p.marks.current,
      clip: p.itemClip(),
      paint:
        if p.state.fill.patterned:
          Unset
        else:
          p.paintOf(p.state.fill),
      style: style,
      data: p.builder.addGlyphRun(glyphs, run),
    )
  )

func imageBounds(m: Matrix): Box =
  ## Bound the transformed unit square in the range of the list's page coordinates.
  func edge(x: float64): float32 =
    float32(clamp(x, -MaxCoordinate.float64, MaxCoordinate.float64))

  Box(
    x0: edge(m[4] + min(0.0, m[0]) + min(0.0, m[2])),
    y0: edge(m[5] + min(0.0, m[1]) + min(0.0, m[3])),
    x1: edge(m[4] + max(0.0, m[0]) + max(0.0, m[2])),
    y1: edge(m[5] + max(0.0, m[1]) + max(0.0, m[3])),
  )

proc addImage*(p: var Painter, image: DrawImage, ownMask = false) =
  ## Place an image in the current state. Its own mask, when present, replaces that state's mask.
  let m = p.state.matrix
  let source = p.builder.addSource(image)
  p.builder.addItem(
    DrawItem(
      kind: dkImage,
      blend: p.state.blend,
      alphaIsShape: p.state.alphaIsShape,
      box: m.imageBounds,
      alpha: p.state.fillAlpha,
      vis: p.marks.current,
      clip: (if ownMask: p.state.clip else: p.itemClip()),
      paint:
        if image.isStencil and not p.state.fill.patterned:
          p.paintOf(p.state.fill)
        else:
          Unset,
      data: p.builder.addImage(ImagePlace(image: source, m: m)),
    )
  )

proc clipTo*(p: var Painter, box: PdfBox) =
  ## Clips with a rectangle in the units in force, however it lies on the page. No path
  ## may be under construction. One with a corner too far away is left out and told.
  p.clipRule = crNonZero
  p.rectangle(box.left, box.bottom, box.right - box.left, box.top - box.bottom)
  if not p.paintPath(Painting()):
    p.tell(dfDamage)

proc suspendPath*(p: var Painter): MaskPath =
  ## Suspend an unfinished page path across the execution of a mask.
  result = MaskPath(
    subpath: p.subpath,
    start: p.start,
    current: p.current,
    verbs: move(p.verbs),
    points: move(p.points),
    rule: p.clipRule,
  )
  p.subpath = spNone
  p.clipRule = crNone

proc resumePath*(p: var Painter, path: sink MaskPath) =
  ## Restore the path suspended before the mask.
  p.subpath = path.subpath
  p.start = path.start
  p.current = path.current
  p.verbs = path.verbs
  p.points = path.points
  p.clipRule = path.rule

proc freshState*(p: var Painter) =
  ## Begin the contents of a mask with only the caller's transform.
  p.state = GraphicsState(matrix: p.state.matrix)

proc beginForm*(p: var Painter, limits: PdfLimits): int =
  ## Saves the state, which no `Q` of the form restores. `endForm` takes the result.
  ## A path must be painted before a form is drawn, so one that is not is left out.
  p.leavePath()
  p.save(limits)
  result = p.floor
  p.floor = p.saved.len

proc endForm*(p: var Painter, floor: int) =
  ## Goes back to the state before `beginForm`, however many `q` the form left open.
  p.leavePath()
  p.saved.setLen(p.floor)
  p.floor = floor
  discard p.restore()

proc beginGroup*(p: var Painter, isolated, knockout: bool) =
  ## Starts a transparency group with the opacity, blend mode, clip and visibility in force.
  ## The state has to be saved before. Its content starts opaque and in the normal mode, as
  ## these count for the finished group.
  let clip = p.itemClip()
  p.setClip(
    p.builder.beginGroup(
      clip, p.marks.current, p.state.fillAlpha, p.state.blend, isolated, knockout,
      p.state.alphaIsShape,
    )
  )
  p.setMask(Unset)
  p.state.blend = bmNormal
  p.state.alphaIsShape = false
  p.state.fillAlpha = 1
  p.state.strokeAlpha = 1

proc endGroup*(p: var Painter) =
  ## Ends the group begun last. The state is no concern of it.
  p.builder.endGroup()

proc finish*(p: var Painter): DrawList =
  ## Takes the finished list. The painter cannot be used afterwards.
  p.leavePath()
  result = move(p.builder).finish()
