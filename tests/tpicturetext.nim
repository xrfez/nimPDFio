## Filled text in a page picture. Without letters.nim every run is counted as skipped and
## the first block fails.
## Each of these was then broken alone, and the block named here failed:
##
## contours: letters filled by the even-odd rule, or snapped to quarter pixels
## transforms: a flat run treated as any other
## opacity: a run filled as one item
## clips: the clip left out
## farZoom: a letter's box that is not grown for its rounding
## missing: the test for a letter without an outline, and the count of it
## modes: the modes that stroke, those that paint nothing, a pattern and a run that is not
##   there, each treated as filled text
## vertical: the origin of a vertical glyph left out
## reopened: a contour moved in place, so that the next one begins elsewhere
## work: a blank filled, letters beside the view or the clip filled, bounds not kept
## farCurves: every step of every curve of a letter worked out
## modes: a paint that the list lacks taken for one
import std/[assertions, math]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
import nimPDFio/picture/[clipmask, coverage, letters, picture]
import ./fuzz/[fdocpages, fdrawpage, ffontsfnt]

const
  Size = 150
  Tile = 64
  Page = Box(x0: -1000, y0: -1000, x1: 1000, y1: 1000)
  View = PictureView(toPixels: IdentityMatrix, width: Size, height: Size)
  Turned =
    PictureView(toPixels: [0.8, 0.6, -0.6, 0.8, 47.3, -31.6], width: Size, height: Size)
  Ink = [255'u8, 100, 0]
  Upright = [32'f32, 0, 0, 32]

type
  Contour = seq[Point]
  Shape = seq[Contour] ## Closed contours in em. All numbers are multiples of 1/64.

  Letter = object
    shape: Shape
    x, y: float32

func at(x, y: float64): Point =
  Point(x: x.float32, y: y.float32)

func rect(x0, y0, x1, y1: float64): Contour =
  @[at(x0, y0), at(x1, y0), at(x1, y1), at(x0, y1)]

func backwards(c: Contour): Contour =
  for i in countdown(c.high, 0):
    result.add(c[i])

const
  Outer = rect(0, 0, 1, 1)
  Inner = rect(0.25, 0.25, 0.75, 0.75)
  Box1 = @[Outer]
  Ell =
    @[@[at(0, 0), at(0.5, 0), at(0.5, 0.125), at(0.125, 0.125), at(0.125, 1), at(0, 1)]]
  Slanted = @[@[at(0.125, 0), at(0.875, 0.25), at(0.5, 0.75)]]

# Building the same drawing as text and as paths

proc add(b: var DrawBuilder, shape: Shape, m = IdentityMatrix) =
  ## Each contour with a curve for its last side.
  for points in shape:
    b.moveTo(m.apply(points[0].x, points[0].y))
    for i in 1 ..< points.len:
      b.lineTo(m.apply(points[i].x, points[i].y))
    let (last, first) = (points[^1], points[0])
    b.cubicTo(
      m.apply(last.x + 0.125, last.y),
      m.apply(first.x + 0.125, first.y + 0.0625),
      m.apply(first.x, first.y),
    )
    b.closePath()

proc addShape(b: var DrawBuilder, shape: Shape): int32 =
  b.add(shape)
  b.addGlyphInfo(GlyphInfo(outline: b.endPath().int32))

proc addText(
    b: var DrawBuilder,
    glyphs: openArray[Glyph],
    m = Upright,
    clip = WholePage,
    alpha = 1'f32,
    mode = 0,
    paint = 0'i32,
    right = Point(x: 32),
) =
  let
    font = b.addFont(DrawFont())
    run =
      b.addGlyphRun(glyphs, GlyphRun(font: font, m: m, right: right, mode: uint8(mode)))
    ink =
      if paint < 0:
        paint
      else:
        b.addPaint(Paint(rgb: Ink))
  b.addItem(
    DrawItem(kind: dkGlyphs, box: Page, data: run, paint: ink, clip: clip, alpha: alpha)
  )

proc addFill(b: var DrawBuilder, clip = WholePage, alpha = 1'f32) =
  b.addItem(
    DrawItem(
      kind: dkFill,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: Ink)),
      clip: clip,
      alpha: alpha,
    )
  )

proc pathClip(b: var DrawBuilder, points: Contour): ClipId =
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.closePath()
  b.addPathClip(WholePage, b.endPath())

# Drawing

proc paint(list: DrawList, view = View): Picture =
  ## The picture, which also has to come out the same in tiles.
  result = picture(list, list.shown([]), view, view.width * view.height)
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
          result.rgba.toOpenArray(first, first + 4 * tile.width - 1),
          "a tile is its part of the whole"

proc draw(list: DrawList, view = View): seq[byte] =
  let img = list.paint(view)
  doAssert img.skipped == default(typeof(img.skipped)), "filled text is painted"
  result = img.rgba

func alpha(rgba: openArray[byte], x, y: int, width = Size): int =
  rgba[4 * (y * width + x) + 3].int

func ink(rgba: openArray[byte]): float64 =
  ## The sum of the coverage, in pixels.
  for i in countup(3, rgba.high, 4):
    result += rgba[i].float64 / 255

proc text(
    letters: openArray[Letter], m = Upright, view = View, alpha = 1'f32
): seq[byte] =
  var
    b = initDrawBuilder(Page)
    glyphs: seq[Glyph] = @[]
  for letter in letters:
    glyphs.add(Glyph(x: letter.x, y: letter.y, info: b.addShape(letter.shape)))
  b.addText(glyphs, m, alpha = alpha)
  result = b.finish().draw(view)

proc paths(
    letters: openArray[Letter], m = Upright, view = View, alpha = 1'f32
): seq[byte] =
  ## The outlines of the same letters as fills of their own.
  var b = initDrawBuilder(Page)
  for letter in letters:
    b.add(letter.shape, [m[0].float64, m[1], m[2], m[3], letter.x, letter.y])
    b.addFill(alpha = alpha)
  result = b.finish().draw(view)

proc checked(letters: openArray[Letter], m = Upright, alpha = 1'f32): seq[byte] =
  ## The text in the upright view, found equal to its paths in both views.
  for view in [Turned, View]:
    result = letters.text(m, view, alpha)
    doAssert result.ink > 0, "some of it shows"
    doAssert result == letters.paths(m, view, alpha),
      "a letter is the fill of its outline"

proc checked(shape: Shape, m = Upright): seq[byte] =
  [Letter(shape: shape, x: 60.3125, y: 58.71875)].checked(m)

block contours:
  const Overlapping = @[rect(0, 0, 0.75, 0.75), rect(0.25, 0.25, 1, 1)]
  doAssert Overlapping.checked().alpha(76, 74) == 255, "one direction: filled"
  doAssert @[Overlapping[0], Overlapping[1].backwards].checked().alpha(76, 74) == 0,
    "opposite directions: a hole"
  doAssert @[Outer, Inner].checked().alpha(76, 74) == 255, "nested: filled"
  doAssert @[Outer, Inner.backwards].checked().alpha(76, 74) == 0
  doAssert @[Outer.backwards].checked().alpha(76, 74) == 255

block transforms:
  # The turn by 30 degrees is rounded, so that the points of the path are exact.
  let upright = Ell.checked().ink
  for m in [
    [-32'f32, 0, 0, 32],
    [32'f32, 0, 0, -32],
    [0'f32, 32, -32, 0],
    [27.7109375'f32, 16, -16, 27.7109375],
    [32'f32, 0, 12, 32],
  ]:
    doAssert abs(Ell.checked(m).ink - upright) < 0.5, "as much ink as upright"
  for m in [[32'f32, 0, 0, 0], [0'f32, 0, 0, 32], [16'f32, 32, 8, 16], [0'f32, 0, 0, 0]]:
    var b = initDrawBuilder(Page)
    let known = b.addShape(Ell)
    # A letter that nobody could draw either way is not missed.
    let unknown = b.addGlyphInfo(GlyphInfo())
    b.addText([Glyph(x: 60, y: 60, info: known), Glyph(x: 60, y: 60, info: unknown)], m)
    doAssert b.finish().draw().ink == 0, "squeezed flat, a letter paints nothing"

block places:
  # Letters do not snap: each step moves the ink.
  var last: seq[byte] = @[]
  for i in 0 ..< 16:
    let img = [Letter(shape: Slanted, x: 40 + i.float32 / 16, y: 50)].checked()
    doAssert img != last, "a letter stands at its exact place"
    last = img

block opacity:
  let
    letters = [Letter(shape: Box1, x: 40, y: 40), Letter(shape: Box1, x: 56, y: 40)]
    img = letters.checked(alpha = 0.5)
  doAssert img.alpha(48, 50) == 128 and img.alpha(80, 50) == 128
  doAssert img.alpha(64, 50) == 192, "letters that overlap are darker there"

# Clips

block clips:
  const
    Triangle = @[at(20.25, 15.25), at(130.75, 60), at(40.5, 128.75)]
    Strip = Box(x0: 50.5, y0: 40.25, x1: 71.5, y1: 60.75)
  for view in [View, Turned]:
    for upright in [false, true]:
      var pictures: array[2, seq[byte]]
      for asText in [false, true]:
        var b = initDrawBuilder(Page)
        let clip =
          if upright:
            b.addClip(WholePage, ckRect, Strip)
          else:
            b.pathClip(Triangle)
        if asText:
          let info = b.addShape(Box1)
          b.addText(
            [Glyph(x: 40, y: 40, info: info), Glyph(x: 64, y: 32, info: info)],
            clip = clip,
          )
        else:
          for (x, y) in [(40.0, 40.0), (64.0, 32.0)]:
            b.add(Box1, [32.0, 0, 0, 32, x, y])
            b.addFill(clip)
        pictures[asText.ord] = b.finish().draw(view)
      doAssert pictures[0].ink > 0 and pictures[0] == pictures[1],
        "a clip cuts a letter as it cuts a path"
      if upright and view == View:
        doAssert pictures[1].alpha(50, 50) == 255 and pictures[1].alpha(49, 50) == 0,
          "a rectangle shows whole pixels"

# Sizes

block sizes:
  let small = [0.1'f32, 0, 0, 0.1]
  var
    b = initDrawBuilder(Page)
    info = b.addShape(Box1)
  b.addText([Glyph(x: 10.25, y: 10.25, info: info)], [0.5'f32, 0, 0, 0.5])
  # The curve of the last side takes a little from the square.
  doAssert abs(b.finish().draw().ink - 0.23) < 0.01, "half a pixel wide"
  var tiny: seq[Letter] = @[]
  for i in 0 ..< 100:
    tiny.add(Letter(shape: Box1, x: 40.2, y: 40.2))
  let dark = tiny.text(small)
  doAssert dark.alpha(40, 40) > 100, "a letter of a tenth of a pixel leaves its ink"

  # 100,000 pixels wide, of which the picture shows a part of the right side.
  let
    large = [100_000'f32, 0, 0, 100_000]
    wide = Box(x0: -2e5, y0: -2e5, x1: 2e5, y1: 2e5)
  b = initDrawBuilder(wide)
  info = b.addShape(Box1)
  b.addText([Glyph(x: 50.5 - 100_000, y: -40_000, info: info)], large)
  let side = b.finish().draw()
  doAssert side.alpha(49, 70) == 255 and side.alpha(51, 70) == 0
  doAssert side.alpha(50, 70) in 127 .. 128

block farZoom:
  # A box rounded to float32 ends pixels before the letter does.
  const Zoom = float64(1 shl 20)
  var b = initDrawBuilder(Page)
  let
    m = [8.000056'f32, 0, 0, 8]
    info = b.addShape(@[rect(0, -1, 0.5, 1)])
    exact = 600 + m[0].float64 * 0.5
    rounded = float32(exact).float64
  doAssert exact > rounded and (exact - rounded) * Zoom > 20
  b.addText([Glyph(x: 600, info: info)], m)
  let
    middle = (exact + rounded) / 2
    view =
      PictureView(toPixels: [Zoom, 0, 0, Zoom, -middle * Zoom, 4], width: 8, height: 8)
    img = b.finish().draw(view)
  doAssert img.alpha(0, 4, 8) == 255, "a letter reaches as far as its outline"

# What paints nothing, and what is missing

block blanks:
  var b = initDrawBuilder(Page)
  let
    blank = b.addGlyphInfo(GlyphInfo(outline: b.endPath().int32))
    list = block:
      b.addText([Glyph(x: 40, y: 40, info: blank)])
      b.finish()
  doAssert list.draw().ink == 0, "a blank is neither painted nor counted"

block missing:
  var b = initDrawBuilder(Page)
  let
    shape = b.addShape(Box1)
    none = b.addGlyphInfo(GlyphInfo())
  b.addText(
    [
      Glyph(x: 40, y: 40, info: none),
      Glyph(x: 60, y: 40, info: shape),
      Glyph(x: -500, y: 40, info: none),
    ]
  )
  let img = b.finish().paint()
  doAssert img.skipped[dkGlyphs] == 2, "each letter without an outline counts"
  doAssert img.rgba == [Letter(shape: Box1, x: 60, y: 40)].text(), "the others show"

block modes:
  for mode in 0 .. 7:
    for grouped in [false, true]:
      var b = initDrawBuilder(Page)
      let info = b.addShape(Box1)
      if grouped:
        discard b.beginGroup(isolated = true)
      b.addText(
        [Glyph(x: 40, y: 40, info: info), Glyph(x: 80, y: 40, info: info)], mode = mode
      )
      if grouped:
        b.endGroup()
      let img = b.finish().paint()
      doAssert (img.rgba.ink > 0) == (mode in [0, 4] and not grouped), $mode
      doAssert img.skipped[dkGlyphs] ==
        ord(mode in [1, 2, 5, 6] or (grouped and mode notin [3, 7])),
        "a run counts once, unless it paints nothing: " & $mode

  var b = initDrawBuilder(Page)
  let info = b.addShape(Box1)
  b.addText([Glyph(x: 40, y: 40, info: info)], paint = -1)
  b.addText(
    [Glyph(x: 40, y: 40, info: info)], clip = b.addClip(WholePage, ckText, Page)
  )
  b.addItem(DrawItem(kind: dkGlyphs, box: Page, data: 7))
  b.addItem(DrawItem(kind: dkGlyphs, box: Page, data: 0, paint: 99, alpha: 1))
  let img = b.finish().paint()
  doAssert img.skipped[dkGlyphs] == 4 and img.rgba.ink == 0,
    "a pattern, a clip of text, a run that is not there and a paint that is not there"

block vertical:
  var b = initDrawBuilder(Page)
  b.add(Ell)
  let info = b.addGlyphInfo(
    GlyphInfo(
      outline: b.endPath().int32,
      vertical: VerticalMetrics(advance: -1, originX: 0.25, originY: 0.75),
    )
  )
  # Squeezed to half its width, so that `right` and the first column differ.
  let m = [16'f32, 0, 8, 32]
  b.addText([Glyph(x: 60, y: 60, info: info)], m, right = Point(x: 32, y: 4))
  doAssert b.finish().draw() ==
    [Letter(shape: Ell, x: 60 - 8 - 6, y: 60 - 1 - 24)].paths(m),
    "the origin of a vertical glyph lies at the pen"

block reopened:
  # A line after a close begins at the first point of the contour before.
  var pictures: array[2, seq[byte]]
  for asText in [false, true]:
    var b = initDrawBuilder(Page)
    let m =
      if asText:
        IdentityMatrix
      else:
        [32.0, 0, 0, 32, 60, 60]
    b.moveTo(m.apply(0.5, 0.5))
    for i, (x, y) in [(1.0, 0.5), (1.0, 1.0), (0.0, 0.5), (0.0, 0.0)]:
      b.lineTo(m.apply(x, y))
      if i mod 2 == 1:
        b.closePath()
    if asText:
      let info = b.addGlyphInfo(GlyphInfo(outline: b.endPath().int32))
      b.addText([Glyph(x: 60, y: 60, info: info)])
    else:
      b.addFill()
    pictures[asText.ord] = b.finish().draw()
  doAssert pictures[0].ink > 200 and pictures[0] == pictures[1]

# From a file

func stream(data: string): string =
  "<</Length " & $data.len & ">>stream\n" & data & "\nendstream"

block signs:
  # Glyph 0 is a box, glyph 1 a triangle, and the font has no glyph 9.
  let
    program = fontFile(
      glyphFontTables(
        [
          simpleGlyph(@[(0, 0, true), (400, 0, true), (400, 700, true), (0, 700, true)]),
          simpleGlyph(@[(0, 0, true), (500, 0, true), (0, 500, true)]),
        ]
      )
    )
    font =
      "<</Subtype/Type0/BaseFont/Two/Encoding/Identity-H/DescendantFonts[<<" &
      "/Subtype/CIDFontType2/DW 1000/FontDescriptor<</Flags 4/FontFile2 8 0 R>>>>]>>"
  proc shown(codes: string): Picture =
    var r = openPdf(
      pageFile(
        ["BT /W 40 Tf 10 30 Td <" & codes & "> Tj ET"],
        "<</Font<</W 9 0 R>>>>",
        [stream(program), font],
      ),
      PdfLimits(),
    )
    var page = r.page(r.readPages, 0)
    page.cropBox = PdfBox(right: 500, top: 500)
    r.drawList(page).list.paint()

  let
    sign = shown("0000")
    letter = shown("0001")
  doAssert sign.skipped[dkGlyphs] == 0 and abs(sign.rgba.ink - 16 * 28) < 8,
    "the font's sign for a missing letter is drawn"
  doAssert letter.skipped[dkGlyphs] == 0 and abs(letter.rgba.ink - 200) < 5
  let past = shown("0009")
  doAssert past.rgba.ink == 0 and past.skipped[dkGlyphs] == 1,
    "a glyph past the end leaves nothing, and is told"
  doAssert shown("00090001").rgba.ink == letter.rgba.ink, "the letters after it stand"

# Work, counted and not timed

block work:
  const
    Columns = 400
    Rows = 425
    Corner = Box(x0: 8, y0: 8, x1: 16, y1: 16)
  var b = initDrawBuilder(Page)
  let
    shapes = [b.addShape(Box1), b.addShape(Ell), b.addShape(Slanted)]
    blank = b.addGlyphInfo(GlyphInfo(outline: b.endPath().int32))
  proc addPage(infos: openArray[int32], m = [4'f32, 0, 0, 4], clip = WholePage) =
    var glyphs: seq[Glyph] = @[]
    for i in 0 ..< Columns * Rows:
      glyphs.add(
        Glyph(
          x: float32(i mod Columns) * 5 - 1000,
          y: float32(i div Columns) * 4.5 - 950,
          info: infos[i mod infos.len],
        )
      )
    b.addText(glyphs, m, clip)

  addPage(shapes)
  addPage([blank], [4'f32, 1, 1, 4]) # Skewed, the empty box of a blank would be endless.
  addPage(shapes, clip = b.addClip(WholePage, ckRect, Corner))
  let list = b.finish()
  var
    c = initCoverage(Tile, Tile, IdentityMatrix)
    clips = initClips(c)
    letters = initLetters(IdentityMatrix, Box(x1: Tile, y1: Tile))
    rgba = newSeq[byte](4 * Tile * Tile)
    filled: seq[int] = @[]
  for i, item in list.items:
    let before = letters.filled
    doAssert clips.select(c, list, item.clip)
    doAssert letters.fill(c, clips, list, item, rgba) == 0
    doAssert letters.looked == (i + 1) * 170_000
    filled.add(letters.filled - before)
  doAssert filled[0] in 160 .. 14 * 16, "only the letters of the tile are filled"
  doAssert filled[1] == 0, "a blank is not filled"
  doAssert filled[2] in 4 .. 12, "only the letters that the clip can show are filled"
  doAssert letters.measured == 4, "each outline is bounded once"
  doAssert c.steps < 40 * letters.filled, "a letter costs its own rows"

block farCurves:
  # A letter of 4,096 curves that take 8,192 steps each at this scale, on a tile of
  # 8 x 8 pixels at its edge: it costs a look a curve and keeps nothing.
  const
    Curves = 4096
    Scale = 1e8
    Small = 8
  var b = initDrawBuilder(Page)
  b.moveTo(at(0.5, 0))
  for i in 0 ..< Curves:
    let
      a = 2 * PI * i.float64 / Curves
      step = 2 * PI / Curves
    b.cubicTo(
      at(0.55 * cos(a + step / 3), 0.55 * sin(a + step / 3)),
      at(0.55 * cos(a + 2 * step / 3), 0.55 * sin(a + 2 * step / 3)),
      if i == Curves - 1:
        at(0.5, 0)
      else:
        at(0.5 * cos(a + step), 0.5 * sin(a + step)),
    )
  b.closePath()
  let ring = b.addGlyphInfo(GlyphInfo(outline: b.endPath().int32))
  b.addText([Glyph(info: ring)], [100'f32, 0, 0, 100], right = Point(x: 100))
  let
    list = b.finish()
    m = [Scale, 0, 0, Scale, 4 - Scale * 50, 4]
  var
    c = initCoverage(Small, Small, m)
    clips = initClips(c)
    letters = initLetters(m, Box(x0: 49, y0: -1, x1: 51, y1: 1))
    rgba = newSeq[byte](4 * Small * Small)
  doAssert clips.select(c, list, list.items[0].clip)
  doAssert letters.fill(c, clips, list, list.items[0], rgba) == 0 and letters.filled == 1
  doAssert c.looks < 2 * Curves, "a curve of a letter beside the tile costs one look"
  doAssert rgba.ink > 0 and rgba[3] == 255 and rgba[^1] == 255,
    "the tile lies in the letter"
