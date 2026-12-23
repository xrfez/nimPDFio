## Reads what a page draws: runs the operators of its content and lists the lines and
## areas they paint.

import std/[hashes, math, options, tables]
import ../[filters, geometry, limits, objects, reader]
import ../doc/pages
import ./[build, list, resources, scan]

const
  Unset = -1'i32
  SolidLine = 0'i32 ## Index in `Interpreter.dashes` of the pattern without lengths.
  MaxEdge = 3.4e38 ## A page box may be larger than a float32 can say.

type
  DrawFeature* = enum
    ## What a page can hold that its drawing lacks. `$` gives the name.
    dfText = "text"
    dfImage = "images"
    dfForm = "forms"
    dfClip = "clips"
    dfShading = "shadings"
    dfPattern = "patterns"
    dfBlendMode = "blend modes"
    dfSoftMask = "soft masks"
    dfColourSpace = "colour spaces"
    dfLayer = "layers"
    dfDamage = "damaged operators"
    dfContent = "unreadable content streams"

  DrawNote* = object ## Something that is missing from a drawing.
    feature*: DrawFeature
    count*: int ## How many operators, or streams for `dfContent`, asked for it.

  PageDrawing* = object ## What `drawList` found on a page.
    list*: DrawList
    notes*: seq[DrawNote] ## Each feature at most once, in the order of `DrawFeature`.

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
    cap, join: uint8
    dash: int32 ## Index in `Interpreter.dashes`.

  GraphicsState = object
    matrix: Matrix = IdentityMatrix
    fill, stroke: Colour
    fillAlpha: float32 = 1
    strokeAlpha: float32 = 1
    line: LineStyle
    style: int32 = Unset ## Index of `line` in the list once something was stroked.

  Subpath = enum
    spNone ## No current point.
    spMoved ## A starting point that is not in the builder yet.
    spOpen
    spClosed ## The current point is the start of the subpath just closed.
    spRefused ## A point was refused, so the whole path is left out.

  Interpreter = object
    builder: DrawBuilder
    state: GraphicsState
    saved: seq[GraphicsState]
    subpath: Subpath
    start, current: Point
    hasSegments: bool ## The builder holds a part of the path.
    clips: bool ## `W` or `W*` asks to clip with the path once it is painted.
    inImage: bool ## `BI` came, and the data after `ID` is still to come.
    dashes: seq[seq[float32]]
    dashIds: Table[seq[float32], int32]
    styles: Table[LineStyle, int32]
    paints: Table[array[3, uint8], int32]
    counts: array[DrawFeature, int]
    compatible: int ## Open `BX` sections, in which unknown operators are allowed.
    name: string ## Used again for each name operand, as is `lengths` for each dash.
    lengths: seq[float32]

  Painting = object ## What a painting operator does with the path.
    close, fill, evenOdd, stroke: bool

proc tell(p: var Interpreter, feature: DrawFeature) {.inline.} =
  inc p.counts[feature]

# Path construction

proc startSegment(p: var Interpreter): bool =
  ## Makes the builder ready for a segment. False means there is no point to draw from.
  # A point no segment follows never gets here, so it cannot widen the path's bounds.
  if p.subpath in {spMoved, spClosed}:
    p.builder.moveTo(p.start)
    p.hasSegments = true
    p.subpath = spOpen
  result = p.subpath == spOpen

proc move(p: var Interpreter, to: Point) =
  ## Only notes the point. The builder checks it when a segment starts there.
  p.start = to
  p.current = to
  p.subpath = spMoved

proc line(p: var Interpreter, to: Point): bool =
  result = p.startSegment()
  if result:
    p.builder.lineTo(to)
    p.current = to

proc curve(p: var Interpreter, a, c, to: Point): bool =
  result = p.startSegment()
  if result:
    p.builder.cubicTo(a, c, to)
    p.current = to

proc close(p: var Interpreter): bool =
  ## Closing twice is common, as in `re h`, and changes nothing.
  result = p.subpath == spClosed or p.startSegment()
  if p.subpath == spOpen:
    p.builder.closePath()
    p.current = p.start
    p.subpath = spClosed

proc rectangle(p: var Interpreter, x, y, width, height: float64) =
  let m = p.state.matrix
  p.move(m.apply(x, y))
  discard p.line(m.apply(x + width, y))
  discard p.line(m.apply(x + width, y + height))
  discard p.line(m.apply(x, y + height))
  discard p.close()

proc dropPath(p: var Interpreter) =
  p.builder.dropPath()
  p.hasSegments = false
  p.subpath = spNone

proc extendPath(
    p: var Interpreter, s: ContentScanner, operator: OperatorCode, needed: int
): bool =
  ## Carries out one operator of path construction. False means it is left out.
  template n(i: int): float64 =
    s.number(needed - i)

  template at(i: int): Point =
    p.state.matrix.apply(n(i), n(i + 1))

  result = true
  if p.subpath != spRefused:
    try:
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
    except PdfValueError:
      p.dropPath()
      p.subpath = spRefused
      result = false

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

proc setDevice(colour: var Colour, space: ColourSpace, s: ContentScanner, count: int) =
  colour.space = space
  colour.setComponents(s, count)

proc setSpace(colour: var Colour, space: ColourSpace) =
  ## Every space starts black here, a pattern space without a pattern.
  colour = Colour(space: space, patterned: space == csPattern)

proc selectSpace(
    p: var Interpreter,
    r: var PdfReader,
    res: var Resources,
    s: ContentScanner,
    colour: var Colour,
): bool =
  result = s.readName(1, p.name)
  if result:
    let space = res.colourSpace(r, p.name)
    colour.setSpace(space)
    if space == csOther:
      p.tell(dfColourSpace)
    result = space != csUnknown

proc setColour(p: var Interpreter, s: ContentScanner, colour: var Colour): bool =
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

proc paintOf(p: var Interpreter, colour: var Colour): int32 =
  ## The index of a plain colour in the list, where equal ones are stored once.
  if colour.paint == Unset:
    colour.paint = p.paints.getOrDefault(colour.rgb, Unset)
    if colour.paint == Unset:
      colour.paint = p.builder.addPaint(Paint(kind: pkColour, rgb: colour.rgb))
      p.paints[colour.rgb] = colour.paint
  result = colour.paint

# Graphics state

proc save(p: var Interpreter, limits: PdfLimits) =
  if p.saved.len >= limits.maxStateDepth:
    raise limitError("maxStateDepth")
  p.saved.add p.state

proc restore(p: var Interpreter): bool =
  result = p.saved.len > 0
  if result:
    p.state = p.saved.pop()

proc transform(p: var Interpreter, m: Matrix) =
  p.state.matrix = p.state.matrix * m
  for i in 0 .. 3:
    p.state.line.pen[i] = float32(p.state.matrix[i])
  p.state.style = Unset

proc setWidth(p: var Interpreter, width: float64): bool =
  result = width >= 0
  if result:
    p.state.line.width = float32(width)
    p.state.style = Unset

proc setMiterLimit(p: var Interpreter, limit: float64): bool =
  result = limit > 0
  if result:
    p.state.line.miterLimit = float32(limit)
    p.state.style = Unset

proc setShape(p: var Interpreter, shape: var uint8, code: float64): bool =
  ## Sets a cap or a join, which are one of three codes.
  result = code in [0.0, 1.0, 2.0]
  if result:
    shape = uint8(code)
    p.state.style = Unset

proc dashIndex(p: var Interpreter, lengths: seq[float32], limits: PdfLimits): int32 =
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

proc useDash(p: var Interpreter, index: int32, phase: float64) =
  p.state.line.dash = index
  p.state.line.dashPhase =
    if index == SolidLine:
      0'f32
    else:
      float32(phase)
  p.state.style = Unset

proc setDash(p: var Interpreter, phase: float64, limits: PdfLimits): bool =
  ## Carries out `d` for `p.lengths`.
  let index = p.dashIndex(p.lengths, limits)
  if index != Unset:
    p.useDash(index, phase)
  result = index > SolidLine or p.lengths.len == 0

proc setDash(p: var Interpreter, change: var StateChange, limits: PdfLimits) =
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

proc apply(p: var Interpreter, change: var StateChange, limits: PdfLimits): bool =
  ## Sets what a dictionary of `/ExtGState` holds. False when a part of it is unusable.
  if change.dashes.isSome:
    p.setDash(change, limits)
  result = not change.faulty
  if change.blends:
    p.tell(dfBlendMode)
  if change.masks:
    p.tell(dfSoftMask)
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

func hash(line: LineStyle): Hash =
  var h: Hash = 0
  for field in line.fields:
    h = h !& hash(field)
  result = !$h

proc strokeStyle(p: var Interpreter): int32 =
  ## The index of the line style in the list, where equal ones are stored once.
  if p.state.style == Unset:
    let line = p.state.line
    p.state.style = p.styles.getOrDefault(line, Unset)
    if p.state.style == Unset:
      let style = StrokeStyle(
        width: line.width,
        pen: line.pen,
        miterLimit: line.miterLimit,
        cap: line.cap,
        join: line.join,
        dashPhase: line.dashPhase,
      )
      p.state.style = p.builder.addStyle(style, p.dashes[line.dash])
      p.styles[line] = p.state.style
  result = p.state.style

# Painting

func painting(operator: OperatorCode): Painting =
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

proc addItems(p: var Interpreter, how: Painting) =
  ## Puts an area and its outline into the list. They share the path.
  let
    fills = how.fill and not p.state.fill.patterned
    strokes = how.stroke and not p.state.stroke.patterned
  if fills != how.fill or strokes != how.stroke:
    p.tell(dfPattern)
  if not (fills or strokes):
    p.builder.dropPath()
  else:
    # The style comes first: when it is refused, the path is still pending.
    let style =
      if strokes:
        p.strokeStyle()
      else:
        0
    let path = p.builder.endPath().int32
    if fills:
      p.builder.addItem(
        DrawItem(
          kind: dkFill,
          evenOdd: how.evenOdd,
          alpha: p.state.fillAlpha,
          paint: p.paintOf(p.state.fill),
          data: path,
        )
      )
    if strokes:
      p.builder.addItem(
        DrawItem(
          kind: dkStroke,
          alpha: p.state.strokeAlpha,
          paint: p.paintOf(p.state.stroke),
          style: style,
          data: path,
        )
      )

proc paintPath(p: var Interpreter, how: Painting): bool =
  ## Ends the path. False when it is left out because the builder refused a number.
  result = true
  try:
    if how.close and p.subpath in {spMoved, spOpen}:
      discard p.close()
    if p.hasSegments:
      p.addItems(how)
    if p.clips:
      p.tell(dfClip) # The clip holds from here on, not for what the path painted.
  except PdfValueError:
    p.builder.dropPath()
    result = false
  p.hasSegments = false
  p.clips = false
  p.subpath = spNone

proc placeObject(p: var Interpreter, r: var PdfReader, res: var Resources): bool =
  ## Carries out `Do` for the name in `p.name`.
  let kind = res.objectKind(r, p.name)
  result = kind != xkUnknown
  case kind
  of xkImage:
    p.tell(dfImage)
  of xkForm:
    p.tell(dfForm) # Its content is one more `run`, with resources of its own.
  of xkUnknown:
    discard

proc skipImage(p: var Interpreter, s: var ContentScanner): bool =
  ## Carries out `ID`, which only has a meaning after `BI`.
  result = p.inImage
  if p.inImage:
    p.inImage = false
    p.tell(dfImage)
    result = s.skipImageData()

# The operators

func numbersNeeded(operator: OperatorCode): int =
  ## How many numbers an operator takes, or -1 for one that looks at its operands itself.
  case operator
  of op"q",
      op"Q",
      op"h",
      op"W",
      op"W*",
      op"n",
      op"S",
      op"s",
      op"f",
      op"F",
      op"f*",
      op"B",
      op"B*",
      op"b",
      op"b*":
    0
  of op"w", op"J", op"j", op"M", op"g", op"G":
    1
  of op"m", op"l":
    2
  of op"rg", op"RG":
    3
  of op"re", op"v", op"y", op"k", op"K":
    4
  of op"c", op"cm":
    6
  else:
    -1

proc perform(
    p: var Interpreter,
    r: var PdfReader,
    res: var Resources,
    s: var ContentScanner,
    operator: OperatorCode,
    needed: int,
): bool =
  ## Carries out an operator that has the numbers it needs. The groups are those of the
  ## standard's list. False means that it was left out, or a part of it.
  template n(i: int): float64 =
    s.number(needed - i)

  result = true
  case operator
  # Graphics state
  of op"q":
    p.save(r.limits)
  of op"Q":
    result = p.restore()
  of op"cm":
    p.transform([n(0), n(1), n(2), n(3), n(4), n(5)])
  of op"w":
    result = p.setWidth(n(0))
  of op"J":
    result = p.setShape(p.state.line.cap, n(0))
  of op"j":
    result = p.setShape(p.state.line.join, n(0))
  of op"M":
    result = p.setMiterLimit(n(0))
  of op"d":
    result =
      s.numbers >= 1 and s.readNumbers(2, p.lengths) and p.setDash(
        s.number(1), r.limits
      )
  of op"gs":
    result = s.readName(1, p.name) and p.apply(res.stateChange(r, p.name), r.limits)
  of op"ri", op"i":
    discard # Hints for the device.
  # Paths
  of op"m", op"l", op"c", op"v", op"y", op"h", op"re":
    result = p.extendPath(s, operator, needed)
  of op"S", op"s", op"f", op"F", op"f*", op"B", op"B*", op"b", op"b*", op"n":
    result = p.paintPath(painting(operator))
  of op"W", op"W*":
    p.clips = true
  # Colours
  of op"g":
    p.state.fill.setDevice(csGrey, s, needed)
  of op"G":
    p.state.stroke.setDevice(csGrey, s, needed)
  of op"rg":
    p.state.fill.setDevice(csRgb, s, needed)
  of op"RG":
    p.state.stroke.setDevice(csRgb, s, needed)
  of op"k":
    p.state.fill.setDevice(csCmyk, s, needed)
  of op"K":
    p.state.stroke.setDevice(csCmyk, s, needed)
  of op"cs":
    result = p.selectSpace(r, res, s, p.state.fill)
  of op"CS":
    result = p.selectSpace(r, res, s, p.state.stroke)
  of op"sc", op"scn":
    result = p.setColour(s, p.state.fill)
  of op"SC", op"SCN":
    result = p.setColour(s, p.state.stroke)
  # Shadings, images and forms
  of op"sh":
    result = s.readName(1, p.name)
    if result:
      p.tell(dfShading)
  of op"Do":
    result = s.readName(1, p.name) and p.placeObject(r, res)
  of op"BI":
    p.inImage = true
  of op"ID":
    result = p.skipImage(s)
  # Text
  of op"Tj", op"TJ", op"'", op("\""):
    p.tell(dfText)
  of op"BT",
      op"ET",
      op"Tc",
      op"Tw",
      op"Tz",
      op"TL",
      op"Tf",
      op"Tr",
      op"Ts",
      op"Td",
      op"TD",
      op"Tm",
      op"T*",
      op"d0",
      op"d1":
    discard
  # Marked content and compatibility
  of op"BDC":
    if s.readName(2, p.name) and p.name == "OC":
      p.tell(dfLayer) # What follows up to `EMC` is drawn as if its layer were on.
  of op"MP", op"DP", op"BMC", op"EMC":
    discard
  of op"BX":
    inc p.compatible
  of op"EX":
    p.compatible = max(0, p.compatible - 1)
  else:
    result = p.compatible > 0

proc run(
    p: var Interpreter,
    r: var PdfReader,
    res: var Resources,
    content: sink ContentScanner,
) =
  ## Carries out the operators of `content`, whose names are those of `res`.
  var s = content
  var operator = s.nextOperator()
  while operator != NoOperator:
    let needed = numbersNeeded(operator)
    # Of too many operands the last count, as in common viewers.
    var sound = not s.damaged and (needed < 0 or s.count == needed)
    if s.numbers < needed or not p.perform(r, res, s, operator, needed):
      sound = false
    if not sound:
      p.tell(dfDamage)
    operator = s.nextOperator()
  if s.count > 0 or s.damaged:
    p.tell(dfDamage) # The content ends before the operator.

# The page

proc readContent(
    p: var Interpreter, r: var PdfReader, streams: openArray[PdfRef]
): ContentScanner =
  ## Unpacks and joins the streams of a page. One that cannot be read is left out, unless
  ## there is no other.
  result = ContentScanner()
  var
    places: Table[PdfRef, Slice[int]] ## A page can name a stream more than once.
    failure: ref PdfError = nil
    unreadable = 0
  for at in streams:
    let first = result.len
    if at in places:
      let place = places.getOrDefault(at)
      if place.len > r.limits.maxContentBytes - result.len:
        raise limitError("maxContentBytes")
      result.repeatStream(place)
    else:
      try:
        var part = r.decoded(at)
        if part.len > r.limits.maxContentBytes - result.len:
          raise limitError("maxContentBytes")
        result.addStream(move(part))
      except PdfLimitError:
        raise
      except PdfError as error:
        failure = error
        inc unreadable
        p.tell(dfContent)
      places[at] = first ..< result.len
  if unreadable > 0 and unreadable == places.len:
    raise failure

func pageBox(box: PdfBox): Box =
  func edge(at: float64): float32 =
    float32(clamp(at, -MaxEdge, MaxEdge))

  Box(x0: edge(box.left), y0: edge(box.bottom), x1: edge(box.right), y1: edge(box.top))

proc drawList*(r: var PdfReader, page: PdfPage): PageDrawing =
  ## Lists the lines and areas of a page in the order they are painted. `page` must come
  ## from the same reader.
  let poolLen = clamp(r.limits.maxPoolLen, 1, int32.high.int)
  var p = Interpreter(
    builder: initDrawBuilder(pageBox(page.cropBox), maxPoolLen = poolLen),
    dashes: @[newSeq[float32]()],
  )
  let content = p.readContent(r, page.contents)
  var res = initResources(page.resources)
  p.run(r, res, content)
  if p.hasSegments:
    p.tell(dfDamage) # A path that is never painted.
  result = PageDrawing(list: p.builder.finish())
  for feature, count in p.counts:
    if count > 0:
      result.notes.add DrawNote(feature: feature, count: count)
