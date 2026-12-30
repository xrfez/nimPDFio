## Builds a page's drawing operators in call order. Coordinates are in points
## from the lower left of the page, with y increasing upwards. Numbers are
## finite, at most 1e12 in magnitude and rounded to six decimal places, except
## for the scale and turn numbers of `transform` and `rotate`, which keep every digit.
## Invalid operands or drawing order raise `PdfValueError` without changing
## the path or content. The message names the number that was refused, and counts
## dashes and polyline points from 1. Use `saved` around changes to the graphics state,
## and `layer` around what a viewer can show and hide.

import std/[math, parseutils, strutils, tables]
import ./[limits, objects, stdfonts]
import ./write/[fontface, image, layer, links]

type
  Opacity* = object ## Fill and stroke alpha values from transparent (0) to opaque (1).
    fill*, stroke*: float64

  ScopeId = ref object
    # Tells apart blocks that two Contents opened at the same offset.
    # Copies of a Content share it.

  Mark = object # What a Content held at some moment, to go back to.
    length, stateCount, imageCount, layerCount, faceCount, glyphCount, linkCount: int
    fonts: set[StandardFont]
    isMoved: bool

  ScopeKind = enum # The template that opened a block.
    skSaved = "saved"
    skLayer = "layer"

  Scope = object # An open block and what to restore if discarded.
    id: ScopeId
    kind: ScopeKind
    inSaved: bool # Whether it is a `saved` block or stands in one.
    before: Mark

  Numbered[T] = object
    # The distinct resources of one kind, numbered from 1 in order of first use.
    items: seq[T]
    numbers: Table[T, int]

  FaceGlyph* = object ## A glyph that a page shows of one of its font files.
    face*: int ## The place of the font in `faces`.
    glyph*: uint16
    rank*: int32
      ## The place of the character among those that the font draws with this glyph.

  Content* = object
    ## A page's uncompressed operators and the fonts, opacity pairs, pictures and
    ## layers they use, with the page's links.
    ## Assignment copies the drawing and any open blocks, but no font file.
    stream: string
    fonts: set[StandardFont]
    faces: Numbered[FontFace]
    glyphs: Numbered[FaceGlyph]
    states: Numbered[Opacity]
    images: Numbered[ImageHandle]
    layers: Numbered[LayerHandle]
    links: seq[Link]
    isMoved: bool # Whether a `transform` is in force.
    open: seq[Scope] # The blocks not yet left, innermost last.

  PdfPath* = object
    ## Reusable geometry. Start with `moveTo` or `rect` before drawing a segment.
    data: string

  FillRule* = enum
    ## Count signed crossings or alternate inside and outside at each crossing.
    frNonZero
    frEvenOdd

  LineCap* = enum
    ## Shape of the ends of open strokes and dashes.
    capButt
    capRound
    capSquare

  LineJoin* = enum
    ## Shape at the meeting of two segments.
    joinMitre
    joinRound
    joinBevel

  ColorSpace = enum
    csGrey
    csRgb
    csCmyk

  PdfColor* = object
    ## Device colour with components from 0 to 1 inclusive. The default is black.
    space: ColorSpace
    channels: array[4, float64]

const
  FillOperators: array[ColorSpace, string] = ["g", "rg", "k"]
  StrokeOperators: array[ColorSpace, string] = ["G", "RG", "K"]
  ChannelNames: array[ColorSpace, array[4, string]] = [
    ["grey", "", "", ""],
    ["red", "green", "blue", ""],
    ["cyan", "magenta", "yellow", "black"],
  ]

func `==`*(a, b: Content): bool =
  ## Compares operators, resources, links and open scopes independently of cache layout.
  a.stream == b.stream and a.open.len == b.open.len and a.fonts == b.fonts and
    a.faces.items == b.faces.items and a.glyphs.items == b.glyphs.items and
    a.states.items == b.states.items and a.images.items == b.images.items and
    a.layers.items == b.layers.items and a.links == b.links

func requireFinished(c: Content) =
  if c.open.len != 0:
    raise newException(
      PdfValueError,
      "unfinished PDF graphics state: a " & $c.open[^1].kind & " block is still open",
    )

func bytes*(c: Content): lent string {.inline.} =
  ## Borrows the uncompressed PDF content stream. Raises `PdfValueError`
  ## inside a `saved` or `layer` block, where the stream is incomplete.
  c.requireFinished()
  result = c.stream

proc takeBytes*(c: var Content): string =
  ## Moves the uncompressed PDF content stream out of `c` without a copy.
  ## The resources it uses stay listed. Raises `PdfValueError` inside a `saved` or
  ## `layer` block.
  c.requireFinished()
  result = move(c.stream)

func fonts*(c: Content): set[StandardFont] {.inline.} =
  ## Returns the standard fonts selected by the stream's text operators.
  c.fonts

func faces*(c: Content): lent seq[FontFace] {.inline.} =
  ## Borrows the distinct font files in order of first use, starting with F1.
  result = c.faces.items

func faceGlyphs*(c: Content): lent seq[FaceGlyph] {.inline.} =
  ## Borrows the distinct glyphs shown of the fonts in `faces`, in order of first use. A
  ## glyph shown for two characters is there for each.
  result = c.glyphs.items

func addFaceName*(dst: var string, shown: FaceGlyph) =
  ## Appends the name by which a page selects the font for a glyph: F1 for the first of
  ## `faces`, and F1T1, F1T2 for the further characters that share a glyph in it.
  dst.add 'F'
  dst.addInt shown.face + 1
  if shown.rank > 0:
    dst.add 'T'
    dst.addInt shown.rank

func opacities*(c: Content): lent seq[Opacity] {.inline.} =
  ## Borrows the distinct opacity pairs in stream order, starting with GS1.
  result = c.states.items

func images*(c: Content): lent seq[ImageHandle] {.inline.} =
  ## Borrows the distinct pictures in order of first use, starting with Im1.
  result = c.images.items

func layers*(c: Content): lent seq[LayerHandle] {.inline.} =
  ## Borrows the distinct layers in order of first use, starting with L1.
  result = c.layers.items

func links*(c: Content): lent seq[Link] {.inline.} =
  ## Borrows the links in the order of the calls.
  result = c.links

proc numberOf[T](resources: var Numbered[T], item: T): int =
  result = resources.numbers.mgetOrPut(item, resources.items.len + 1)
  if result > resources.items.len:
    resources.items.add item

proc shrink[T](resources: var Numbered[T], count: int) =
  for i in countdown(resources.items.high, count):
    resources.numbers.del(resources.items[i])
  resources.items.setLen(count)

template appendTo(dst: var string, body: untyped) =
  let start = dst.len
  try:
    body
  except PdfValueError:
    dst.setLen(start)
    raise

proc requireSaved(c: Content) =
  if c.open.len == 0 or not c.open[^1].inSaved:
    raise newException(PdfValueError, "change PDF graphics state inside saved")

func mark(c: Content): Mark =
  Mark(
    length: c.stream.len,
    stateCount: c.states.items.len,
    imageCount: c.images.items.len,
    layerCount: c.layers.items.len,
    faceCount: c.faces.items.len,
    glyphCount: c.glyphs.items.len,
    linkCount: c.links.len,
    fonts: c.fonts,
    isMoved: c.isMoved,
  )

proc rewind(c: var Content, before: Mark) =
  # Takes back what was drawn since, with the resources that nothing before it used.
  c.stream.setLen(before.length)
  c.fonts = before.fonts
  c.states.shrink(before.stateCount)
  c.images.shrink(before.imageCount)
  c.layers.shrink(before.layerCount)
  c.faces.shrink(before.faceCount)
  c.glyphs.shrink(before.glyphCount)
  c.links.setLen(before.linkCount)
  c.isMoved = before.isMoved

proc enter(c: var Content, kind: ScopeKind): ScopeId =
  result = ScopeId()
  let inSaved = kind == skSaved or (c.open.len > 0 and c.open[^1].inSaved)
  c.open.add Scope(id: result, kind: kind, inSaved: inSaved, before: c.mark)

proc enterSaved(c: var Content): ScopeId =
  result = c.enter(skSaved)
  c.stream.add "q\n"

proc enterLayer(c: var Content, handle: LayerHandle): ScopeId =
  result = c.enter(skLayer)
  c.stream.add "/OC /L"
  c.stream.addInt(c.layers.numberOf(handle))
  c.stream.add " BDC\n"

proc leave(c: var Content, id: ScopeId, kind: ScopeKind, keep: bool) =
  if c.open.len == 0 or c.open[^1].id != id:
    raise newException(
      PdfValueError,
      "the target of " & $kind &
        " changed inside the block: it ended on another Content than it began on",
    )
  let scope = c.open.pop()
  if not keep:
    c.rewind(scope.before)
  elif kind == skSaved:
    c.stream.add "Q\n"
    c.isMoved = scope.before.isMoved
  else:
    c.stream.add "EMC\n" # A layer saves no state, so a transform in it stays in force.

template leaving(c: var Content, entered: ScopeId, kind: ScopeKind, body: untyped) =
  # Runs the body of a block just entered, and leaves the block however that ends.
  let id = entered
  var keep = true
  try:
    body
  except PdfValueError:
    keep = false
    raise
  finally:
    leave(c, id, kind, keep)

template saved*(c: var Content, body: untyped) =
  ## Saves the current graphics state and restores it on leaving the block,
  ## however it is left. A `PdfValueError` leaving it discards the whole block.
  ## After `return`, `break` or any other exception, what was drawn stays.
  ## `c` is worked out on entering and on leaving, as in every call inside the
  ## block. Keep that expression on the same `Content` throughout. A
  ## target missing the matching open block raises `PdfValueError` and leaves
  ## the original unfinished. A copy made inside the block has the same block
  ## open, so ending on the copy succeeds and leaves the original unfinished.
  ## The exit error takes precedence over an exception from the body.
  leaving(c, enterSaved(c), skSaved, body)

template layer*(c: var Content, handle: LayerHandle, body: untyped) =
  ## Puts what the block draws on a layer of the document, from `addLayer`. In a block
  ## within another it shows only while both layers do, whichever is the parent in the
  ## list. The same layer may be used again, on any page and inside itself.
  ##
  ## The block only marks what is drawn and saves no graphics state. A colour, clip or
  ## transform set in it stays in force behind it, up to the end of the `saved` block
  ## around both, and takes effect while the layer is hidden too. Those calls need a
  ## `saved` block here as elsewhere.
  ##
  ## The block is left, or discarded with all it drew, as `saved` is, and `c` is worked
  ## out as there. The handle is checked by `addPage`, which knows the document.
  ## A variable called `layer` hides this template: Nim then says that the block has no
  ## type.
  leaving(c, enterLayer(c, handle), skLayer, body)

proc refuse(name: string, n, low, high: float64) {.noinline, noreturn.} =
  raise newException(
    PdfValueError, "PDF " & name & " outside " & $low & ".." & $high & ": " & $n
  )

template checkNumber(n: float64, name: string, low, high: float64) =
  # A template, so that `name` is put together only for an error.
  if not (n >= low and n <= high):
    refuse(name, n, low, high)

proc addDecimal(dst: var string, n: float64) =
  # `n` has passed `checkNumber`.
  # Split before scaling to retain low digits even near the coordinate limit.
  let whole = int64(abs(n))
  let fraction = int((abs(n) - float64(whole)) * 1_000_000 + 0.5)
  if n < 0 and (whole != 0 or fraction != 0):
    dst.add '-'
  dst.addInt(whole + fraction div 1_000_000)
  var remaining = fraction mod 1_000_000
  if remaining != 0:
    dst.add '.'
    var place = 100_000
    while remaining != 0:
      dst.add char(ord('0') + remaining div place)
      remaining = remaining mod place
      place = place div 10

template addNumber(
    dst: var string, n: float64, name: string, low = -1e12, high = 1e12
) =
  let value = n
  checkNumber(value, name, low, high)
  dst.addDecimal(value)
  dst.add ' '

proc addExact(dst: var string, n: float64, name: string) =
  # Writes the shortest decimal that reads back as `n`. PDF numbers have no
  # exponent, so the zeros it stands for are spelled out.
  checkNumber(n, name, -1e12, 1e12)
  let magnitude = abs(n)
  if magnitude != 0 and magnitude < 1e-38:
    raise newException(PdfValueError, "PDF " & name & " magnitude below 1e-38: " & $n)
  var digits = ""
  digits.addFloat(magnitude)
  digits.removeSuffix(".0")
  if n < 0:
    dst.add '-'
  let mark = digits.find('e')
  if mark < 0:
    dst.add digits
  else:
    # Within the limit only small numbers get an exponent, as in 1.5e-9.
    var exponent = 0
    discard digits.parseSaturatedNatural(exponent, mark + "e-".len)
    dst.add "0."
    for _ in 1 ..< exponent:
      dst.add '0'
    for i in 0 ..< mark:
      if digits[i] != '.':
        dst.add digits[i]

template checkPoint(x, y: float64, name: string) =
  checkNumber(x, "x of " & name, -1e12, 1e12)
  checkNumber(y, "y of " & name, -1e12, 1e12)

template addPoint(dst: var string, x, y: float64, name: string) =
  dst.addNumber(x, "x of " & name)
  dst.addNumber(y, "y of " & name)

proc addRect(dst: var string, x, y, w, h: float64) =
  dst.addPoint(x, y, "the rectangle's corner")
  dst.addNumber(w, "rectangle width", 1e-6)
  dst.addNumber(h, "rectangle height", 1e-6)
  dst.add "re "

proc addColor(dst: var string, color: PdfColor, operators: array[ColorSpace, string]) =
  for i in 0 ..< [1, 3, 4][color.space.ord]:
    dst.addNumber(color.channels[i], ChannelNames[color.space][i] & " component", 0, 1)
  dst.add operators[color.space]

proc text*(
    c: var Content, x, y: float64, font: StandardFont, size: float64, s: string
) =
  ## Draws one line of UTF-8 text in the fill colour with baseline at (x, y).
  ## Raises `PdfEncodingError` for an unsupported character and `PdfValueError`
  ## for malformed UTF-8, a size outside 0.000001 to 1e12 points or a non-finite
  ## coordinate or magnitude above 1e12. On failure `c` stays unchanged.
  checkSize(size)
  appendTo c.stream:
    c.stream.add "BT /"
    c.stream.add $font
    c.stream.add ' '
    c.stream.addNumber(size, "font size")
    c.stream.add "Tf "
    c.stream.addPoint(x, y, "the text")
    c.stream.add "Td ("
    for b in font.encodedBytes(s):
      if b in {'(', ')', '\\'}:
        c.stream.add '\\'
      c.stream.add b
    c.stream.add ") Tj ET\n"
  c.fonts.incl font

proc addHexCode(dst: var string, glyph: int) =
  # Hexadecimal, since any byte can be in a code and a literal string escapes some.
  const Digits = "0123456789ABCDEF"
  let start = dst.len
  dst.setLen(start + 4)
  for i in 0 .. 3:
    dst[start + i] = Digits[glyph shr (12 - 4 * i) and 0xF]

proc text*(c: var Content, x, y: float64, font: FontFace, size: float64, s: string) =
  ## Draws one line of UTF-8 text in the fill colour with baseline at (x, y), in the letters
  ## of a font file. `addPage` takes the font along, and `finish` writes it into the file
  ## once, with only the letters used, so that every viewer shows them and the text can be
  ## searched and copied. Characters that the font draws with one glyph, such as the space
  ## and U+00A0, are each copied as themselves. An empty text draws nothing.
  ##
  ## Each letter stands for itself, from left to right, as `textWidth` measures it. Whether
  ## the font may be put into documents is not judged: see `embedding`.
  ##
  ## Raises `PdfEncodingError` for a character that the font lacks, `PdfUnsupportedError`
  ## for one of a script that runs from right to left or whose letters join or change
  ## places, and `PdfValueError` for malformed UTF-8, a `FontFace` without a font, a size
  ## outside 0.000001 to 1e12 points or a non-finite coordinate or magnitude above 1e12. On
  ## failure `c` stays unchanged. A `saved` block that a `PdfUnsupportedError` leaves keeps
  ## what it drew before.
  checkSize(size)
  let before = c.mark
  try:
    # An empty text writes no numbers, but bad ones are refused for it too.
    checkPoint(x, y, "the text")
    let face = c.faces.numberOf(font) - 1
    var rank = -1'i32
    for (glyph, itsRank) in font.rankedGlyphs(s):
      let shown = FaceGlyph(face: face, glyph: uint16(glyph), rank: itsRank)
      if itsRank != rank:
        c.stream.add(if rank < 0: "BT /" else: "> Tj /")
        c.stream.addFaceName(shown)
        c.stream.add ' '
        c.stream.addNumber(size, "font size")
        c.stream.add "Tf "
        if rank < 0:
          c.stream.addPoint(x, y, "the text")
          c.stream.add "Td "
        c.stream.add '<'
        rank = itsRank
      c.stream.addHexCode(glyph)
      discard c.glyphs.numberOf(shown)
    c.stream.add "> Tj ET\n"
    if s.len == 0:
      c.rewind(before)
  except PdfError:
    c.rewind(before)
    raise

proc line*(c: var Content, x0, y0, x1, y1, width: float64) =
  ## Strokes a line of the given width between two points in the current stroke
  ## colour, which is black until `setStroke`. The dashes, line caps, stroke
  ## opacity, clip and transform in force apply too. The width set by `setLine`
  ## does not, and stays as it was.
  ## Raises `PdfValueError` without changing `c` for non-finite operands,
  ## magnitudes above 1e12 or a width below 0.000001 points.
  appendTo c.stream:
    c.stream.add "q "
    c.stream.addNumber(width, "line width", 1e-6)
    c.stream.add "w "
    c.stream.addPoint(x0, y0, "the line's start")
    c.stream.add "m "
    c.stream.addPoint(x1, y1, "the line's end")
    c.stream.add "l S Q\n"

proc fillRect*(c: var Content, x, y, w, h: float64, color: PdfColor) =
  ## Fills a rectangle from its lower left corner in `color` and leaves the
  ## current fill colour as it was. Components of `color` must be between 0 and 1
  ## inclusive, and each dimension at least 0.000001 points. All numbers must be
  ## finite with magnitude at most 1e12. Invalid input raises `PdfValueError`
  ## without changing `c`.
  appendTo c.stream:
    c.stream.add "q "
    c.stream.addColor(color, FillOperators)
    c.stream.add ' '
    c.stream.addRect(x, y, w, h)
    c.stream.add "f Q\n"

proc image*(c: var Content, handle: ImageHandle, x, y, w, h: float64) =
  ## Draws a picture of the document, stretched to `w` by `h` points, with its lower
  ## left corner at (x, y). The fill opacity, clip and transform in force apply.
  ## Each dimension must be at least 0.000001 points. Invalid numbers raise
  ## `PdfValueError` without changing `c`. The handle is checked by `addPage`,
  ## which knows the document.
  appendTo c.stream:
    c.stream.add "q "
    c.stream.addNumber(w, "image width", 1e-6)
    c.stream.add "0 0 "
    c.stream.addNumber(h, "image height", 1e-6)
    c.stream.addPoint(x, y, "the image's corner")
    c.stream.add "cm /Im"
    c.stream.addInt(c.images.numberOf(handle))
    c.stream.add " Do Q\n"

proc link*(
    c: var Content, x, y, width, height: float64, target: LinkTarget, text = ""
) =
  ## Lets a click in a rectangle, given by its lower left corner, lead to `target`: a web
  ## address (`toWeb`) or a page of the document (`toPage`). `text` tells what the link is
  ## to those who cannot see it.
  ##
  ## Nothing is drawn, and no viewer is asked to show a box. A clip and a `layer` block do
  ## not bear on a link: it works also while the layer is hidden. `addPage` refuses one that
  ## lies wholly outside the page, and `finish` one to a page that never came.
  ##
  ## Raises `PdfUnsupportedError` while a `transform` or `rotate` is in force, and
  ## `PdfValueError` for a coordinate that is not finite or beyond 1e12, a side below
  ## 0.000001 points or lost beside such a corner, a target that is none, and a text that
  ## is malformed UTF-8 or holds U+001B. On failure `c` stays unchanged.
  if c.isMoved:
    const Feature = "a link inside transform or rotate"
    raise (ref PdfUnsupportedError)(
      msg: "unsupported PDF feature: " & Feature, feature: Feature
    )
  checkPoint(x, y, "the link's corner")
  checkNumber(width, "link width", 1e-6, 1e12)
  checkNumber(height, "link height", 1e-6, 1e12)
  c.links.add initLink(x, y, width, height, target, text)

proc requirePath(p: PdfPath) =
  if p.data.len == 0:
    raise newException(PdfValueError, "start a PDF path with moveTo or rect")

proc moveTo*(p: var PdfPath, x, y: float64) =
  ## Starts a new subpath at (x, y).
  appendTo p.data:
    p.data.addPoint(x, y, "moveTo")
    p.data.add "m "

proc lineTo*(p: var PdfPath, x, y: float64) =
  ## Adds a straight segment from the current point to (x, y).
  p.requirePath()
  appendTo p.data:
    p.data.addPoint(x, y, "lineTo")
    p.data.add "l "

proc curveTo*(p: var PdfPath, x1, y1, x2, y2, x, y: float64) =
  ## Adds a cubic Bézier to (x, y) with two control points in traversal order.
  p.requirePath()
  appendTo p.data:
    p.data.addPoint(x1, y1, "curveTo's first control point")
    p.data.addPoint(x2, y2, "curveTo's second control point")
    p.data.addPoint(x, y, "curveTo's end")
    p.data.add "c "

proc close*(p: var PdfPath) =
  ## Joins the current point to the start of its subpath.
  p.requirePath()
  p.data.add "h "

proc rect*(p: var PdfPath, x, y, w, h: float64) =
  ## Adds a closed rectangle. Both dimensions must be at least 0.000001 points.
  appendTo p.data:
    p.data.addRect(x, y, w, h)

proc draw(c: var Content, p: PdfPath, op: string) =
  # A painting operator without a path before it is invalid.
  if p.data.len > 0:
    c.stream.add p.data
    c.stream.add op

proc stroke*(c: var Content, p: PdfPath) {.inline.} =
  ## Outlines the path using the current line style and stroke colour.
  ## An empty path draws nothing.
  c.draw(p, "S\n")

proc fill*(c: var Content, p: PdfPath, rule = frNonZero) {.inline.} =
  ## Fills the path, implicitly closing open subpaths. An empty path draws nothing.
  c.draw(p, ["f\n", "f*\n"][rule.ord])

proc fillStroke*(c: var Content, p: PdfPath, rule = frNonZero) {.inline.} =
  ## Fills and outlines the path in one drawing operation. An empty path draws
  ## nothing.
  c.draw(p, ["B\n", "B*\n"][rule.ord])

proc polyline*(c: var Content, points: openArray[tuple[x, y: float64]]) =
  ## Strokes at least two points, writing directly into the stream in one pass.
  if points.len < 2:
    raise newException(PdfValueError, "PDF polyline needs at least two points")
  appendTo c.stream:
    c.stream.addPoint(points[0].x, points[0].y, "polyline point 1")
    c.stream.add "m "
    for i in 1 ..< points.len:
      c.stream.addPoint(points[i].x, points[i].y, "polyline point " & $(i + 1))
      c.stream.add "l "
    c.stream.add "S\n"

proc clip*(c: var Content, p: PdfPath, rule = frNonZero) =
  ## Intersects the clip with the path for the rest of the current `saved` block.
  ## Raises `PdfValueError` for an empty path.
  c.requireSaved()
  p.requirePath()
  c.draw(p, ["W n\n", "W* n\n"][rule.ord])

proc transform*(c: var Content, a, b, u, v, tx, ty: float64) =
  ## Maps (x, y) to (a*x + u*y + tx, b*x + v*y + ty) in the current
  ## coordinate system for the rest of the `saved` block. The scale and turn
  ## numbers a, b, u and v are written without rounding, so that a map far from
  ## its origin stays in place and a tiny scale stays above zero. Nonzero
  ## magnitudes below 1e-38 among those four numbers raise `PdfValueError`.
  c.requireSaved()
  appendTo c.stream:
    for (n, name) in [
      (a, "transform a"), (b, "transform b"), (u, "transform u"), (v, "transform v")
    ]:
      c.stream.addExact(n, name)
      c.stream.add ' '
    c.stream.addNumber(tx, "transform tx")
    c.stream.addNumber(ty, "transform ty")
    c.stream.add "cm\n"
  c.isMoved = true

func direction(degrees: float64): tuple[cosine, sine: float64] =
  # Quarter turns come from a table, since the cosine of pi / 2 is not zero in floating point.
  const Quarters = [(1.0, 0.0), (0.0, 1.0), (-1.0, 0.0), (0.0, -1.0)]
  let turn = degrees mod 360.0 # Exact, and between -360 and 360.
  if turn mod 90.0 == 0:
    result = Quarters[floorMod(int(turn / 90), 4)]
  elif abs(turn) < 1e-30:
    result = Quarters[0] # A sine this small is below what `transform` writes.
  else:
    result = (cos(degToRad(turn)), sin(degToRad(turn)))

proc rotate*(c: var Content, degrees: float64, x = 0.0, y = 0.0) =
  ## Turns what follows in the `saved` block counterclockwise by `degrees` around
  ## the point (x, y) of the current coordinate system, so on top of the transforms
  ## before it, as `transform` does. A negative angle turns clockwise. Multiples
  ## of 90 degrees are written exactly. A non-finite angle, a non-finite point, or
  ## a point or a resulting shift with a magnitude above 1e12 raises `PdfValueError`.
  const Finite = 1.7976931348623157e308 # The largest float64; `float64.high` is Inf.
  checkNumber(degrees, "turn angle", -Finite, Finite)
  checkNumber(x, "turn x", -1e12, 1e12)
  checkNumber(y, "turn y", -1e12, 1e12)
  let (cosine, sine) = direction(degrees)
  let
    shiftX = x - (cosine * x - sine * y)
    shiftY = y - (sine * x + cosine * y)
  # Checked here so that the message names the turn, not the matrix it becomes.
  checkNumber(shiftX, "turn shift x", -1e12, 1e12)
  checkNumber(shiftY, "turn shift y", -1e12, 1e12)
  c.transform(cosine, sine, -sine, cosine, shiftX, shiftY)

proc setLine*(
    c: var Content, width = 1.0, cap = capButt, join = joinMitre, mitreLimit = 10.0
) =
  ## Sets stroke geometry inside `saved`. Zero width is a device hairline.
  ## The mitre limit is a ratio of at least one.
  c.requireSaved()
  appendTo c.stream:
    c.stream.addNumber(width, "line width", 0)
    c.stream.add "w "
    c.stream.addInt(cap.ord)
    c.stream.add " J "
    c.stream.addInt(join.ord)
    c.stream.add " j "
    c.stream.addNumber(mitreLimit, "mitre limit", 1)
    c.stream.add "M\n"

proc setDash*(c: var Content, lengths: openArray[float64], phase = 0.0) =
  ## Sets alternating dash and gap lengths inside `saved`. An empty array
  ## restores solid lines. Lengths and phase must be non-negative and a
  ## non-empty array must have a positive length after rounding.
  c.requireSaved()
  appendTo c.stream:
    c.stream.add '['
    var longest = 0.0
    for i, length in lengths:
      if i != 0:
        c.stream.add ' '
      checkNumber(length, "dash length " & $(i + 1), 0, 1e12)
      c.stream.addDecimal(length)
      longest = max(longest, length)
    if lengths.len > 0 and longest < 0.5e-6:
      raise newException(PdfValueError, "PDF dash lengths all round to zero")
    c.stream.add "] "
    c.stream.addNumber(phase, "dash phase", 0)
    c.stream.add "d\n"

func grey*(value: float64): PdfColor {.inline.} =
  ## Makes a grey from black (0) to white (1). Checked when selected.
  PdfColor(channels: [value, 0, 0, 0])

func rgb*(r, g, b: float64): PdfColor {.inline.} =
  ## Makes a red, green, blue colour. Components are checked when selected.
  PdfColor(space: csRgb, channels: [r, g, b, 0])

func cmyk*(cyan, magenta, yellow, black: float64): PdfColor {.inline.} =
  ## Makes a process colour. Components are checked when selected.
  PdfColor(space: csCmyk, channels: [cyan, magenta, yellow, black])

proc select(c: var Content, color: PdfColor, operators: array[ColorSpace, string]) =
  c.requireSaved()
  appendTo c.stream:
    c.stream.addColor(color, operators)
    c.stream.add '\n'

proc setFill*(c: var Content, color: PdfColor) {.inline.} =
  ## Sets the fill and text colour inside `saved`. Components must be from 0 to 1 inclusive.
  c.select(color, FillOperators)

proc setStroke*(c: var Content, color: PdfColor) {.inline.} =
  ## Sets the stroke colour inside `saved`. Components must be from 0 to 1 inclusive.
  c.select(color, StrokeOperators)

proc alpha(n: float64, name: string): float64 =
  # Intern the value that will appear in the file, including rounded endpoints.
  checkNumber(n, name, 0, 1)
  result = float64(int(n * 1_000_000 + 0.5)) / 1_000_000

proc setOpacity*(c: var Content, fill = 1.0, stroke = 1.0) =
  ## Sets both opacities inside `saved`. Values outside the range from 0 to 1 inclusive raise
  ## `PdfValueError`. Each omitted value defaults to fully opaque.
  c.requireSaved()
  let state =
    Opacity(fill: alpha(fill, "fill opacity"), stroke: alpha(stroke, "stroke opacity"))
  c.stream.add "/GS"
  c.stream.addInt(c.states.numberOf(state))
  c.stream.add " gs\n"
