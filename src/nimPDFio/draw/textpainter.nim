## Carries out the text operators of a page: finds what the font says about each shown
## code, places it, and puts one run of glyphs for each operator into the list.

import std/[fenv, math, options, tables]
import ../[geometry, limits, reader]
from ../objects import PdfError
import ../text/[font, fontwish, standin]
import ./[build, list, painter, resources, scan, textstate]

const
  MaxAskDepth = 8
  Unset = -1'i32
  NoFace = -2'i32 ## Nothing stands in for the font, as was found out.
  LowestCell = -0.25'f32
    ## A code without a shape takes the room from here to the top of the em.

type
  KnownCode = object ## What it takes to place a code of a font.
    info: int32 = Unset ## Index in the list, `Unset` when its width is no number.
    advance: float64 ## Along the line, in em.
    originX, originY: float64 ## In em, the point that comes to lie at the pen.
    box: Box ## Of the outline, or of the cell, in em. Empty for a blank.
    isShaped: bool ## The list has its outline.
    isStandIn: bool ## That outline is not the file's.

  UsedFont = object
    index: int32 = Unset ## In the list, once something was shown.
    codes: Table[uint64, int32] ## The codes shown so far. Each is an index in `known`.
    face: int32 = Unset ## Its stand-in as `chooseFace` says, once a code needed one.
    standIn: string ## The name of that font, once it gave a shape.
    unshaped: int ## How many of its codes in the list have no outline.

  Extent = object ## A box in numbers that do not overflow.
    x0, y0: float64 = Inf
    x1, y1: float64 = -Inf

  Showing = object ## What one operator shows.
    font: PdfFont
    shape: Option[TextShape]
    extent: Extent
    isWhole: bool = true ## Every code has its place and its outline.
    isPlaced: bool = true ## Every code has its place.
    hasStandIn: bool ## A code has the outline of a stand-in font.

  TextPainter* = object
    ## The fonts and codes of a page. Construct with `initTextPainter`.
    fonts: PageFonts
    used: seq[UsedFont] ## One for each of `fonts`.
    given: seq[StandIn] ## What `ask` gave for them, equal ones once.
    known: seq[KnownCode]
    glyphs: seq[Glyph] ## Of the operator that is running. Used again, as are the others.
    bytes: seq[byte]
    name: string
    maxGlyphs: int ## How many `glyphs` may hold.

func initTextPainter*(limits: PdfLimits): TextPainter =
  ## Starts without any font.
  TextPainter(fonts: initPageFonts(limits), maxGlyphs: limits.maxPoolLen)

# The operators that only set something

proc setText*(
    p: var Painter,
    place: var TextPlace,
    s: ContentScanner,
    operator: OperatorCode,
    needed: int,
): bool =
  ## Carries out an operator that sets a parameter of the text or where it stands. False
  ## when it is left out, or stands where it should not.
  template n(i: int): float64 =
    s.number(needed - i)

  result = true
  case operator
  of op"BT":
    result = not place.isOpen
    place.begin()
  of op"ET":
    result = place.isOpen
    place.finish()
  of op"Tc":
    p.state.text.charSpacing = n(0)
  of op"Tw":
    p.state.text.wordSpacing = n(0)
  of op"Tz":
    p.state.text.scale = n(0) / 100
  of op"TL":
    p.state.text.leading = n(0)
  of op"Ts":
    p.state.text.rise = n(0)
  of op"Tr":
    result = n(0) in 0.0 .. 7.0 and n(0) == trunc(n(0))
    if result:
      p.state.text.mode = int(n(0))
  of op"Td":
    place.moveLine(n(0), n(1))
  of op"TD":
    p.state.text.leading = -n(1)
    place.moveLine(n(0), n(1))
  of op"Tm":
    place.setMatrix([n(0), n(1), n(2), n(3), n(4), n(5)])
  else:
    place.nextLine(p.state.text)

proc selectFont*(
    t: var TextPainter,
    p: var Painter,
    r: var PdfReader,
    res: var Resources,
    s: ContentScanner,
): bool =
  ## Carries out `Tf`. False when an operand is of another kind, which changes nothing. A
  ## name that leads to no font leaves none, and each operator that then shows text tells.
  result = s.numbers >= 1 and s.readName(2, t.name)
  if result:
    p.state.font = res.font(r, t.fonts, t.name)
    p.state.text.size = s.number(1)

# What the font says about a code

proc addOutline(b: var DrawBuilder, path: Path): int32 =
  var first = 0 # Of the points that belong to the verb.
  for verb in path.verbs:
    case verb
    of pvMove:
      b.moveTo(path.points[first])
      first += 1
    of pvLine:
      b.lineTo(path.points[first])
      first += 1
    of pvCubic:
      b.cubicTo(path.points[first], path.points[first + 1], path.points[first + 2])
      first += 3
    of pvClose:
      b.closePath()
  result = b.endPath().int32

func toCoordinate(value: float64): float32 =
  const Largest = maximumPositiveValue(float32).float64
  float32(clamp(value, -Largest, Largest))

func lacksShape(font: PdfFont, status: GlyphStatus, shape: Option[GlyphOutline]): bool =
  ## Whether the file should show a letter for a code and has none that can be read. That
  ## is not so when its program just has no glyph for the code, nor for a Type 3 font, whose
  ## letters are drawings.
  if shape.isSome:
    # Nothing is left of a glyph that lies past the end of a cut program.
    result =
      status == gsFound and shape.get.incomplete and shape.get.path.verbs.len == 0
  else:
    result =
      font.kind != ftType3 and status in {gsNotEmbedded, gsUnsupported, gsDamaged}

var askDepth {.threadvar.}: int

proc chooseFace(given: var seq[StandIn], standIns: StandIns, font: PdfFont): int32 =
  ## Asks for a stand-in, else takes the nearest of the set. The index counts those of the
  ## set first and goes on in `given`. `NoFace` when there is none.
  var answer = none(StandIn)
  if standIns.ask != nil:
    if askDepth >= MaxAskDepth:
      raise newException(PdfError, "Stand-in font ask nesting exceeds " & $MaxAskDepth)
    inc askDepth
    defer:
      dec askDepth
    answer = standIns.ask(font.wish)
  if answer.isSome:
    # A file can lack a thousand fonts, and a program may have the same answer for each.
    var at = given.find(answer.get)
    if at < 0:
      at = given.len
      given.add move(answer.get)
    result = int32(standIns.len + at)
  elif standIns.len > 0:
    result = int32(standIns.faceFor(font))
  else:
    result = NoFace

func letter(
    standIns: StandIns,
    given: seq[StandIn],
    index: int32,
    info: GlyphInfo,
    vertical: bool,
): Option[GlyphOutline] =
  ## The shape for a code from the font that `chooseFace` meant.
  let width = info.facts.width * 1000
  if index < standIns.len:
    standIns[index].outline(info.facts.text.text, width, vertical)
  else:
    given[index - standIns.len].outline(info.facts.text.text, width, vertical)

func faceName(standIns: StandIns, given: seq[StandIn], index: int32): string =
  if index < standIns.len:
    standIns[index].name
  else:
    given[index - standIns.len].name

proc findShape(
    font: PdfFont,
    standIns: StandIns,
    given: var seq[StandIn],
    index: var int32,
    info: var GlyphInfo,
): Option[GlyphOutline] =
  ## The shape for the code of `info`: the font's own, else that of a stand-in font. Marks
  ## in `info` which it is. `index` is the stand-in of this font, `Unset` until it is chosen.
  result = font.outline(info.code)
  if font.lacksShape(info.facts.glyph.status, result):
    if index == Unset:
      index = given.chooseFace(standIns, font)
    if index != NoFace:
      let shape = standIns.letter(given, index, info, font.vertical)
      if shape.isSome:
        result = shape
        info.standIn = true
  if result.isSome:
    info.incomplete = result.get.incomplete
    info.substituted = info.facts.glyph.status != gsFound and not info.standIn

proc learn(
    b: var DrawBuilder,
    font: PdfFont,
    standIns: StandIns,
    given: var seq[StandIn],
    index: var int32,
    code: CmapCode,
): KnownCode =
  ## Asks the font about a code and puts the answers and the outline into the list.
  let width = font.width(code)
  result = KnownCode(advance: width)
  if abs(width) < Inf:
    var info = GlyphInfo(
      code: code,
      facts: SimpleCode(text: font.text(code), glyph: font.glyph(code), width: width),
    )
    if font.vertical:
      info.vertical = font.verticalMetrics(code)
      result.advance = info.vertical.advance
      result.originX = info.vertical.originX.toCoordinate
      result.originY = info.vertical.originY.toCoordinate
    let shape = font.findShape(standIns, given, index, info)
    result.isShaped = shape.isSome
    result.isStandIn = info.standIn
    if shape.isSome:
      info.outline = b.addOutline(shape.get.path)
      result.box = box(shape.get.path.points)
    else:
      let right = width.toCoordinate
      result.box =
        Box(x0: min(0'f32, right), y0: LowestCell, x1: max(0'f32, right), y1: 1)
    result.info = b.addGlyphInfo(info)

proc knownCode(
    t: var TextPainter,
    b: var DrawBuilder,
    font: int32,
    standIns: StandIns,
    code: CmapCode,
): int32 =
  ## The index in `known` of a code, which the font is asked about once.
  let key = uint64(code.value) or uint64(code.size) shl 32 or uint64(code.valid) shl 40
  result = t.used[font].codes.getOrDefault(key, Unset)
  if result == Unset:
    # The list holds as many infos, and its limit is that of this index.
    let known = b.learn(t.fonts[font], standIns, t.given, t.used[font].face, code)
    if known.isStandIn and t.used[font].standIn.len == 0:
      t.used[font].standIn = standIns.faceName(t.given, t.used[font].face)
    if known.info != Unset and not known.isShaped:
      inc t.used[font].unshaped
    t.known.add known
    result = int32(t.known.high)
    t.used[font].codes[key] = result

# Showing text

func extend(extent: var Extent, pen: TextPoint, code: KnownCode, shape: TextShape) =
  ## Makes room for the box of a code whose origin comes to lie at the pen.
  if not code.box.isEmpty:
    let
      m = shape.linear
      x = pen.x - code.originX * shape.right.x - code.originY * m[2]
      y = pen.y - code.originX * shape.right.y - code.originY * m[3]
      b = code.box
    extent.x0 =
      min(extent.x0, x + min(m[0] * b.x0, m[0] * b.x1) + min(m[2] * b.y0, m[2] * b.y1))
    extent.x1 =
      max(extent.x1, x + max(m[0] * b.x0, m[0] * b.x1) + max(m[2] * b.y0, m[2] * b.y1))
    extent.y0 =
      min(extent.y0, y + min(m[1] * b.x0, m[1] * b.x1) + min(m[3] * b.y0, m[3] * b.y1))
    extent.y1 =
      max(extent.y1, y + max(m[1] * b.x0, m[1] * b.x1) + max(m[3] * b.y0, m[3] * b.y1))

func toBox(extent: Extent): Box =
  if extent.x0 > extent.x1:
    EmptyBox
  else:
    Box(
      x0: extent.x0.toCoordinate,
      y0: extent.y0.toCoordinate,
      x1: extent.x1.toCoordinate,
      y1: extent.y1.toCoordinate,
    )

proc placeString(
    t: var TextPainter,
    p: var Painter,
    place: var TextPlace,
    standIns: StandIns,
    showing: var Showing,
    stop: PdfStop,
    work: var int,
): bool =
  ## Places the codes of `t.bytes`. False when some bytes are no code of the font, such as
  ## half a code at the end. Asks `stop` every 256 codes, counted on `work`, which a `TJ`
  ## shares.
  let vertical = showing.font.vertical
  var at = 0
  result = true
  while at < t.bytes.len:
    stop.checkStop(work)
    inc work
    let
      code = showing.font.nextCode(t.bytes, at)
      known = t.known[t.knownCode(p.builder, p.state.font, standIns, code)]
      pen = place.place(p.state.text, p.state.matrix)
    if pen.isSome and known.info != Unset and showing.shape.isSome:
      # The builder counts the glyphs only once the operator ends, which can hold millions.
      if t.glyphs.len >= t.maxGlyphs:
        raise limitError("maxPoolLen")
      let point = pen.get
      t.glyphs.add Glyph(x: float32(point.x), y: float32(point.y), info: known.info)
      showing.extent.extend(point, known, showing.shape.get)
      showing.isWhole = showing.isWhole and known.isShaped
      showing.hasStandIn = showing.hasStandIn or known.isStandIn
    else:
      showing.isPlaced = false
    let isWordSpace = code.size == 1 and code.value == 32
    place.advance(p.state.text, known.advance, isWordSpace, vertical)
    result = result and code.valid
    at += code.size

proc placeMembers(
    t: var TextPainter,
    p: var Painter,
    place: var TextPlace,
    standIns: StandIns,
    s: ContentScanner,
    limits: PdfLimits,
    showing: var Showing,
    stop: PdfStop,
    work: var int,
): bool =
  ## Places the strings of the array before `TJ`, and moves by its numbers. False when it
  ## has something else, which is passed over alone. Asks `stop` every 256 codes and
  ## members, both counted on `work` across the whole array: numbers and empty strings
  ## show no code.
  var walk = ArrayWalk()
  result = s.readArray(1, walk)
  var kind = s.nextMember(walk, t.bytes, limits)
  while kind != mkEnd:
    stop.checkStop(work)
    inc work
    case kind
    of mkString:
      result = t.placeString(p, place, standIns, showing, stop, work) and result
    of mkNumber:
      place.adjust(p.state.text, walk.number, showing.font.vertical)
    else:
      result = false
    kind = s.nextMember(walk, t.bytes, limits)

proc fontInList(t: var TextPainter, b: var DrawBuilder, font: int32): int32 =
  if t.used[font].index == Unset:
    let used = t.fonts[font]
    t.used[font].index = b.addFont(
      if used.isNil:
        DrawFont(name: t.fonts.refusedName(font), missing: {fpEncoding})
      else:
        DrawFont(
          name: used.name,
          kind: used.kind,
          missing: used.missing,
          embedded: used.embedded,
          vertical: used.vertical,
        )
    )
  result = t.used[font].index

proc addRun(t: var TextPainter, p: var Painter, showing: Showing): bool =
  ## Puts what was placed into the list and tells what is missing from it. False when its
  ## stroke was refused.
  let mode = p.state.text.mode
  result = true
  if t.glyphs.len > 0:
    let shape = showing.shape.get
    var run = GlyphRun(
      font: t.fontInList(p.builder, p.state.font),
      right: Point(x: float32(shape.right.x), y: float32(shape.right.y)),
      mode: uint8(mode),
    )
    for i, term in shape.linear:
      run.m[i] = float32(term)
    result = p.addText(t.glyphs, run, showing.extent.toBox)
  let
    paints = mode notin {3, 7}
    clips = mode >= 4 and t.glyphs.len > 0
  if not showing.isPlaced or clips or (paints and not showing.isWhole):
    p.tell(dfText)
  if paints and showing.hasStandIn:
    p.tell(dfStandIn)
  t.glyphs.setLen(0)

proc readShown(
    t: var TextPainter,
    p: var Painter,
    place: var TextPlace,
    s: ContentScanner,
    operator: OperatorCode,
    limits: PdfLimits,
): bool =
  ## Reads the operand to show, and does what `'` and `"` do before they show it. False
  ## when an operand is of another kind, which changes nothing.
  if operator == op"TJ":
    var walk = ArrayWalk()
    result = s.readArray(1, walk)
  else:
    result = s.readString(1, t.bytes, limits)
    if result and operator == op("\""):
      var wordSpacing, charSpacing = 0.0
      result = s.readNumber(3, wordSpacing) and s.readNumber(2, charSpacing)
      if result:
        p.state.text.wordSpacing = wordSpacing
        p.state.text.charSpacing = charSpacing
    if result and operator != op"Tj":
      place.nextLine(p.state.text)

proc showText*(
    t: var TextPainter,
    p: var Painter,
    place: var TextPlace,
    standIns: StandIns,
    s: ContentScanner,
    operator: OperatorCode,
    limits: PdfLimits,
    stop: PdfStop = nil,
): bool =
  ## Carries out `Tj`, `TJ`, `'` and `"`. Without a font nothing is shown, which is told.
  ## A font that is refused is named in the list all the same when there is a stand-in.
  ## False when the operator is left out, stands outside `BT` and `ET`, or when a part of
  ## what it shows is unusable. `stop` is asked every 256 codes of one string, or codes and
  ## members of one array.
  result = t.readShown(p, place, s, operator, limits)
  if result:
    let font = p.state.font
    if t.used.len <= font:
      t.used.setLen(font + 1)
    if font == NoFont:
      p.tell(dfText)
    elif t.fonts[font].isNil:
      if standIns.len > 0 or standIns.ask != nil:
        discard t.fontInList(p.builder, font)
      p.tell(dfText)
    else:
      var
        showing =
          Showing(font: t.fonts[font], shape: place.shape(p.state.text, p.state.matrix))
        work = 0
      result =
        if operator == op"TJ":
          t.placeMembers(p, place, standIns, s, limits, showing, stop, work)
        else:
          t.placeString(p, place, standIns, showing, stop, work)
      result = t.addRun(p, showing) and place.isOpen and result

proc finish*(t: TextPainter, p: var Painter) =
  ## Says of each font in the list where its shapes come from, once all text is shown.
  for used in t.used:
    if used.index != Unset:
      p.builder.setStandIn(used.index, used.standIn, used.unshaped)
