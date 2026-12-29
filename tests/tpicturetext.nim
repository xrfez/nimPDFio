## Text in a page picture, filled and outlined. Without letters.nim every run is counted as
## skipped and the first block fails.
## Each of these was then broken alone, and the block named here failed:
##
## contours: letters filled by the even-odd rule, or snapped to quarter pixels
## transforms: a flat run treated as any other
## opacity: a run filled as one item
## clips: the clip left out
## farZoom: a letter's box that is not grown for its rounding
## missing: the test for a letter without an outline, and the count of it
## modes: those that paint nothing, a pattern and a run that is not there, each treated as
##   filled text
## vertical: the origin of a vertical glyph left out
## reopened: a contour moved in place, so that the next one begins elsewhere
## work: a blank filled, letters beside the view or the clip filled, bounds not kept
## farCurves: every step of every curve of a letter worked out
## modes: a paint that the list lacks taken for one
##
## and of the outlines:
##
## modes: a mode that does not fill or does not stroke, the missing part not counted, a run
##   left out for the want of one of its two paints
## farZoom: the place of a letter left out of its contours, the box of a letter that a
##   hairline does not grow, not grown for its rounding
## outlines: a thin outline widened as `thinLines` says for a path, the box of a letter
##   not grown by the pen, nor the place where letters are looked for, the pen bent by the
##   matrix of the text, a letter outlined before it is filled, the colour of the fill taken
##   for the outline
## outlineOpacity: the opacity of the fill taken for the outline
## outlinesMissing: a pattern, a pen that the list lacks or an invalid pen not looked for,
##   the letters counted of a run that paints nothing
## outlineWork: letters outlined that the pen cannot bring into the tile
## embeddedPrograms: a Type 1 or bare CFF letter left without an outline, counted as
##   missing, or painted apart from MuPDF
## damagedProgram: a damaged program that does not take the stand-in
## compositePrograms: the letters of a CFF program in a Type 0 font left out, a CID taken for
##   the glyph number in a program by CID, a glyph map left out in an OpenType file
import std/[assertions, math, os, osproc, random, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
import nimPDFio/picture/[blending, clipmask, coverage, letters, picture]
import nimPDFio/text/standin
import
  ./fuzz/[
    fdocpages, fdrawpage, ffontcff, ffontcharstring, ffontcharstring1, ffontsfnt,
    ffonttype1,
  ]

const
  Size = 150
  Tile = 64
  Page = Box(x0: -1000, y0: -1000, x1: 1000, y1: 1000)
  View = PictureView(toPixels: IdentityMatrix, width: Size, height: Size)
  Turned =
    PictureView(toPixels: [0.8, 0.6, -0.6, 0.8, 47.3, -31.6], width: Size, height: Size)
  Ink = [255'u8, 100, 0]
  Halo = [0'u8, 60, 200]
  Upright = [32'f32, 0, 0, 32]

type
  Contour = seq[Point]
  Shape = seq[Contour] ## Closed contours in em. All numbers are multiples of 1/64.

  Letter = object
    shape: Shape
    x, y: float32

  Outline = object ## How the letters of a run are outlined, if they are.
    isSet: bool
    style: StrokeStyle
    dashes: seq[float32]
    alpha: float32 = 1
    kind: PaintKind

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
    outline = Outline(),
) =
  let
    font = b.addFont(DrawFont())
    run = b.addGlyphRun(
      glyphs,
      GlyphRun(
        font: font,
        m: m,
        right: right,
        mode: uint8(mode),
        stroke:
          if outline.isSet:
            b.addPaint(Paint(kind: outline.kind, rgb: Halo))
          else:
            -1,
        strokeAlpha: outline.alpha,
      ),
    )
    ink =
      if paint < 0:
        paint
      else:
        b.addPaint(Paint(rgb: Ink))
  b.addItem(
    DrawItem(
      kind: dkGlyphs,
      box: Page,
      data: run,
      paint: ink,
      clip: clip,
      alpha: alpha,
      style: b.addStyle(outline.style, outline.dashes),
    )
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

proc addStroke(b: var DrawBuilder, path: int32, outline: Outline, clip = WholePage) =
  b.addItem(
    DrawItem(
      kind: dkStroke,
      data: path,
      paint: b.addPaint(Paint(rgb: Halo)),
      style: b.addStyle(outline.style, outline.dashes),
      clip: clip,
      alpha: outline.alpha,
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

  # The hairline around it, which adds no room to that box.
  b = initDrawBuilder(Page)
  b.addText(
    [Glyph(x: 600, info: b.addShape(@[rect(0, -1, 0.5, 1)]))],
    m,
    mode = 1,
    outline = Outline(isSet: true),
  )
  let
    beside = PictureView(
      toPixels: [Zoom, 0, 0, Zoom, 4 - exact * Zoom, 4], width: 8, height: 8
    )
    hairline = b.finish().draw(beside)
  doAssert abs(hairline.ink - 8) < 0.1, "nor does its outline end before"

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
      doAssert (img.rgba.ink > 0) == (mode in [0, 2, 4, 6]), $mode
      doAssert img.skipped[dkGlyphs] == ord(mode in [1, 2, 5, 6]),
        "a run without a paint for its outline counts once: " & $mode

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

# Letters drawn as outlines. An outline is that of a path in the same place.

func pen(width: float32, dashes: seq[float32] = @[], alpha = 1'f32): Outline =
  Outline(isSet: true, style: StrokeStyle(width: width), dashes: dashes, alpha: alpha)

proc outlined(
    letters: openArray[Letter],
    asText: bool,
    mode: int,
    outline: Outline,
    m = Upright,
    alpha = 1'f32,
    clip: Contour = @[],
    page = Page,
): DrawList =
  ## Letters as one run of text, or each as a path that is filled, then stroked.
  var
    b = initDrawBuilder(page)
    glyphs: seq[Glyph] = @[]
  let cut =
    if clip.len > 0:
      b.pathClip(clip)
    else:
      WholePage
  for letter in letters:
    if asText:
      glyphs.add(Glyph(x: letter.x, y: letter.y, info: b.addShape(letter.shape)))
    else:
      let at = [m[0].float64, m[1], m[2], m[3], letter.x, letter.y]
      if mode in [2, 6]:
        b.add(letter.shape, at)
        b.addFill(cut, alpha)
      b.add(letter.shape, at)
      b.addStroke(b.endPath().int32, outline, cut)
  if asText:
    b.addText(glyphs, m, cut, alpha, mode, outline = outline)
  result = b.finish()

proc checkedOutline(
    letters: openArray[Letter],
    mode: int,
    outline: Outline,
    m = Upright,
    alpha = 1'f32,
    clip: Contour = @[],
): seq[byte] =
  ## The text in the upright view, found equal to its paths in both views. The paths are
  ## painted by `tlArea`: letters keep to it, whatever the view says. A line as long
  ## as its pen is wide can turn a corner in two ways, and rounding would choose for the
  ## path and the letter apart, so no pen here meets one.
  for view in [Turned, View]:
    result = letters.outlined(true, mode, outline, m, alpha, clip).draw(view)
    doAssert result.ink > 0, "some of it shows"
    var byArea = view
    byArea.thinLines = tlArea
    doAssert result ==
      letters.outlined(false, mode, outline, m, alpha, clip).draw(byArea),
      "a letter is outlined as a path is: " & $(mode, outline, m)

func rgb(rgba: openArray[byte], x, y: int): array[3, byte] =
  for i in 0 .. 2:
    result[i] = rgba[4 * (y * Size + x) + i]

const Pair = [
  # The pen of the second reaches into the next tile, its outline does not.
  Letter(shape: @[Outer, Inner.backwards], x: 18.5, y: 40.25),
  Letter(shape: Ell, x: 44, y: 52),
]

block outlines:
  var pens = @[
    pen(0), # A hairline.
    pen(0.25),
    pen(2),
    pen(40), # Wider than the letter.
    pen(2, @[3'f32, 1.3]),
    pen(0, @[3'f32, 1.3]),
  ]
  for (cap, join) in [(1'u8, 1'u8), (2'u8, 2'u8)]:
    pens.add(pen(5, @[4'f32, 7]))
    pens[^1].style.cap = cap
    pens[^1].style.join = join
  pens.add(pen(2))
  pens[^1].style.pen = [3'f32, 0, 1, 0.5] # The page's matrix bends the pen.
  for outline in pens:
    for mode in [1, 2, 5, 6]:
      discard Pair.checkedOutline(mode, outline)
    for m in [
      [27.7109375'f32, 16, -16, 27.7109375], # Turned,
      [32'f32, 0, 12, -32], # slanted and mirrored,
      [56'f32, 0, 0, 18], # and stretched.
    ]:
      discard Pair.checkedOutline(2, outline, m)

block penStaysWide:
  # The pen is as wide on the page whatever the size of the text.
  for size in [16'f32, 64]:
    let img =
      [Letter(shape: Box1, x: 40, y: 40)].checkedOutline(1, pen(4), [size, 0, 0, size])
    # Across the right side, the left one is a curve.
    for i in -4 .. 3:
      doAssert img.alpha(40 + size.int + i, 48) == (if i in -2 .. 1: 255 else: 0),
        $(size, i)

block letterByLetter:
  let img = [Letter(shape: Box1, x: 40, y: 40), Letter(shape: Box1, x: 56, y: 40)].checkedOutline(
    2, pen(4)
  )
  doAssert img.rgb(48, 40) == Halo and img.rgb(80, 40) == Halo
  doAssert img.rgb(72, 60) == Ink,
    "the fill of a letter covers the outline of the one before"

block outlineOpacity:
  let img = [Letter(shape: Box1, x: 40, y: 40)].checkedOutline(
    2, pen(8, alpha = 0.25), alpha = 0.5
  )
  doAssert img.alpha(56, 56) == 128, "the fill has its own opacity"
  doAssert img.alpha(56, 37) == 64, "and so has the outline"
  doAssert img.alpha(56, 41) == 160, "which lies on the fill"

block outlineClips:
  const
    Triangle = @[at(20.25, 15.25), at(110.75, 60), at(40.5, 98.75)]
    Strip = rect(30.5, 45.25, 61.5, 70.75)
  for clip in [Triangle, Strip]:
    for mode in [1, 2, 5, 6]:
      discard Pair.checkedOutline(mode, pen(3), clip = clip)

block tinyLetters:
  # A letter of 1/128 pixel leaves the shape of its pen.
  for join in 0'u8 .. 2'u8:
    var outline = pen(10)
    outline.style.join = join
    let img = [Letter(shape: @[rect(0, 0, 1, 1)], x: 40, y: 40)].checkedOutline(
      2, outline, [1 / 128'f32, 0, 0, 1 / 128'f32]
    )
    doAssert img.alpha(40, 40) == 255 and img.ink in 45.0 .. 110.0, $img.ink

block outlinesFlat:
  for mode in [1, 2, 5, 6]:
    for m in [[32'f32, 0, 0, 0], [16'f32, 32, 8, 16], [0'f32, 0, 0, 0]]:
      doAssert Pair.outlined(true, mode, pen(4), m).draw().ink == 0,
        "squeezed flat, a letter has no outline either"

block outlinesMissing:
  # What can be painted is, and the rest counts once for the run.
  let
    fillOnly = [Pair[0]].text()
    strokeOnly = [Pair[0]].outlined(true, 1, pen(3)).draw()
  proc shown(
      mode: int, outline: Outline, paint = 0'i32, style = 0'i32, unknown = 0
  ): Picture =
    var b = initDrawBuilder(Page)
    let
      info = b.addShape(Pair[0].shape)
      none = b.addGlyphInfo(GlyphInfo())
    var glyphs = @[Glyph(x: Pair[0].x, y: Pair[0].y, info: info)]
    for i in 0 ..< unknown:
      glyphs.add(Glyph(x: 40, y: 40, info: none))
    b.addText(glyphs, mode = mode, paint = paint, outline = outline)
    if style != 0:
      var item = b.finish().items[0]
      b = initDrawBuilder(Page)
      discard b.addShape(Pair[0].shape)
      b.addText(glyphs, mode = mode, paint = paint, outline = outline)
      item.style = style
      item.alpha = 0 # Only the missing pen of this second item is looked at.
      b.addItem(item)
    result = b.finish().paint()

  var
    pattern = pen(3)
    flatPen = pen(3)
  pattern.kind = pkTiling
  flatPen.style.pen = [1'f32, 0, 0, 0]
  for outline in [pattern, Outline(), flatPen, pen(3, @[-1'f32, 2])]:
    for unknown in 0 .. 2:
      let both = shown(2, outline, unknown = unknown)
      doAssert both.rgba == fillOnly, "the fill is painted without the outline"
      doAssert both.skipped[dkGlyphs] == 1 + unknown
      let alone = shown(1, outline, unknown = unknown)
      doAssert alone.rgba.ink == 0 and alone.skipped[dkGlyphs] == 1,
        "a run that cannot be painted counts once, whatever its letters"
  for unknown in 0 .. 2:
    let both = shown(2, pen(3), paint = -1, unknown = unknown)
    doAssert both.rgba == strokeOnly, "the outline is painted without the fill"
    doAssert both.skipped[dkGlyphs] == 1 + unknown
    let alone = shown(1, pen(3), paint = -1, unknown = unknown)
    doAssert alone.rgba == strokeOnly and alone.skipped[dkGlyphs] == unknown,
      "an outline does not ask for a paint to fill with"
  doAssert shown(2, pattern, paint = -1).skipped[dkGlyphs] == 1, "both count once"
  doAssert shown(2, pen(3), style = 99).skipped[dkGlyphs] == 1,
    "a pen that the list lacks"

block outlineTiles:
  # Random runs, each drawn whole and in tiles.
  const Small =
    PictureView(toPixels: IdentityMatrix, width: Tile + 32, height: Tile + 16)
  var r = initRand(20)
  for run in 0 ..< 500:
    var
      letters: seq[Letter] = @[]
      outline = pen(r.sample([0.0, 0.3, 1.0, 4.0, 15.0]).float32, alpha = 0.7)
      view = Small
    for i in 0 .. r.rand(3):
      letters.add(
        Letter(
          shape: r.sample([Box1, Ell, Slanted, @[Outer, Inner.backwards]]),
          x: r.rand(-10.0 .. 90.0).float32,
          y: r.rand(-10.0 .. 80.0).float32,
        )
      )
    outline.style.cap = r.rand(2).uint8
    outline.style.join = r.rand(2).uint8
    for term in outline.style.pen.mitems:
      term += r.rand(-0.4 .. 0.4).float32
    if r.rand(2) == 0:
      outline.dashes = @[r.rand(0.0 .. 9.0).float32, r.rand(1.0 .. 5.0).float32]
    let
      size = r.sample([0.01, 3.0, 20.0, 60.0])
      turn = r.rand(TAU)
      slant = r.rand(-0.5 .. 0.5)
      m = [
        float32(size * cos(turn)),
        float32(size * sin(turn)),
        float32(size * (slant * cos(turn) - sin(turn))),
        float32(size * (slant * sin(turn) + cos(turn))),
      ]
    if r.rand(1) == 0:
      let zoom = r.rand(0.5 .. 2.0)
      view.toPixels = [zoom * 0.8, zoom * 0.6, zoom * -0.6, zoom * 0.8, 20.7, -12.3]
    discard letters.outlined(true, r.sample([1, 2]), outline, m, 0.6).draw(view)

block outlineWork:
  # 100,000 letters 5 points apart, on a tile that shows about ten of them.
  const Side = 14
  var
    b = initDrawBuilder(Page)
    glyphs: seq[Glyph] = @[]
  let info = b.addShape(Box1)
  for i in 0 ..< 100_000:
    glyphs.add(
      Glyph(
        x: float32(i mod 400) * 5 - 1000, y: float32(i div 400) * 5 - 600, info: info
      )
    )
  b.addText(glyphs, [4'f32, 0, 0, 4], mode = 2, outline = pen(0.125))
  let list = b.finish()
  var
    c = initCoverage(Side, Side, IdentityMatrix)
    clips = initClips(c)
    mixer = Mixer()
    letters = initLetters(IdentityMatrix, Box(x1: Side, y1: Side))
    rgba = newSeq[byte](4 * Side * Side)
  doAssert clips.select(c, list, list.items[0].clip)
  doAssert letters.paint(c, clips, list, list.items[0], rgba, mixer) == 0
  doAssert letters.looked == 100_000 and letters.measured == 1
  doAssert letters.filled == 9 and letters.stroked in 9 .. 16,
    "only letters that the pen can bring into the tile are outlined"
  doAssert c.steps < 100 * letters.stroked, "an outline costs its own rows"

block farOutline:
  # A dashed letter a million times enlarged costs what its dashes and the tile do.
  const
    Zoom = float64(1 shl 20)
    Small = 16
    Shapes = [Letter(shape: @[rect(0, 0, 1, 1)], x: 40, y: 40)]
    Close = PictureView(
      toPixels: [Zoom, 0, 0, Zoom, 8 - Zoom * 41, 8 - Zoom * 40],
      width: Small,
      height: Small,
    )
  let
    outline = pen(1 / 262144, @[1'f32, 0.5])
      # Four pixels wide. The first dash ends in the view.
    list = Shapes.outlined(true, 1, outline)
    img = list.draw(Close)
  doAssert img.ink > 20 and img == Shapes.outlined(false, 1, outline).draw(Close)
  var
    c = initCoverage(Small, Small, Close.toPixels)
    clips = initClips(c)
    mixer = Mixer()
    letters = initLetters(Close.toPixels, Box(x0: 39, y0: 39, x1: 42, y1: 42))
    rgba = newSeq[byte](4 * Small * Small)
  doAssert clips.select(c, list, list.items[0].clip)
  doAssert letters.paint(c, clips, list, list.items[0], rgba, mixer) == 0
  doAssert c.steps < 500, "dashes beside the tile are not laid"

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

block outlinedInFile:
  # A square letter 0.75 em wide, as text and as a path, through all that a page can set.
  # It is that of a font in the file, and that of one that stands in for /S.
  let
    square =
      simpleGlyph(@[(0, 0, true), (750, 0, true), (750, 750, true), (0, 750, true)])
    program = fontFile(glyphFontTables([square]))
    font =
      "<</Subtype/Type0/BaseFont/One/Encoding/Identity-H/DescendantFonts[<<" &
      "/Subtype/CIDFontType2/DW 1000/FontDescriptor<</Flags 4/FontFile2 8 0 R>>>>]>>"
    lacking =
      "<</Subtype/TrueType/BaseFont/Arial/Encoding/WinAnsiEncoding/FirstChar 65" &
      "/Widths[600]/FontDescriptor<</Flags 32>>>>"
    fonts = standIns(
      initStandIn(
        fontFile(
          @[(tag: "cmap", bytes: charTable({0x41: 1}))] &
            glyphFontTables([square, square])
        )
      )
    )
  proc shown(content: string): Picture =
    const Resources = "<</Font<</W 9 0 R/S 10 0 R>>/ExtGState<</H<</ca .5/CA .25>>>>>>"
    var r = openPdf(
      pageFile([content], Resources, [stream(program), font, lacking]), PdfLimits()
    )
    let drawing = r.drawList(r.page(r.readPages, 0), fonts = fonts)
    doAssert drawing.list.fonts.len == ord("Tf" in content)
    drawing.list.paint()

  for (mode, operator) in [(0, "f"), (1, "s"), (2, "b"), (5, "s"), (6, "b")]:
    for (state, matrix) in [
      ("1 0 0 RG 3 w", "20 0 0 20 30 30"),
      ("/H gs 1 0 0 RG 0 0 1 rg 6 w 1 j", "20 0 0 20 30 30"),
      ("0 w", "16 12 -12 16 40 30"),
      ("2 0 0 1 0 0 cm 3 w [5 2] 1 d 2 J", "10 0 5 20 12 30"),
    ]:
      let
        setting = " 1 Tf " & $mode & " Tr " & matrix & " Tm "
        text = shown(state & " BT /W" & setting & "<0000> Tj ET")
        standIn = shown(state & " BT /S" & setting & "(A) Tj ET")
        # The pen lies in the page's space, so its path is written out in that.
        m = matrix.split(' ')
        (a, b, c, d) =
          (m[0].parseFloat, m[1].parseFloat, m[2].parseFloat, m[3].parseFloat)
        (e, f) = (m[4].parseFloat, m[5].parseFloat)
      proc corner(x, y: float64): string =
        $(a * x + c * y + e) & " " & $(b * x + d * y + f)

      # In an operator for both, the line of a path knocks out the area. That of text lies
      # over it.
      var content = state
      for part in (if operator == "b": @["f", "s"] else: @[operator]):
        content.add " " & corner(0, 0) & " m " & corner(0.75, 0) & " l " &
          corner(0.75, 0.75) & " l " & corner(0, 0.75) & " l " & part
      let path = shown(content)
      doAssert text.skipped[dkGlyphs] == 0 and text.rgba.ink > 20
      doAssert standIn == text, "a font that stands in is outlined as one of the file"
      for i in 0 ..< text.rgba.len:
        doAssert abs(text.rgba[i].int - path.rgba[i].int) <= 1,
          "text of a file is outlined as its path: " & $(mode, state)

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
    mixer = Mixer()
    letters = initLetters(IdentityMatrix, Box(x1: Tile, y1: Tile))
    rgba = newSeq[byte](4 * Tile * Tile)
    filled: seq[int] = @[]
  for i, item in list.items:
    let before = letters.filled
    doAssert clips.select(c, list, item.clip)
    doAssert letters.paint(c, clips, list, item, rgba, mixer) == 0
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
    mixer = Mixer()
    letters = initLetters(m, Box(x0: 49, y0: -1, x1: 51, y1: 1))
    rgba = newSeq[byte](4 * Small * Small)
  doAssert clips.select(c, list, list.items[0].clip)
  doAssert letters.paint(c, clips, list, list.items[0], rgba, mixer) == 0 and
    letters.filled == 1
  doAssert c.looks < 2 * Curves, "a curve of a letter beside the tile costs one look"
  doAssert rgba.ink > 0 and rgba[3] == 255 and rgba[^1] == 255,
    "the tile lies in the letter"

# Embedded Type 1 and bare CFF

const
  PageSide = 100
  LetterPath = "10 0 rmoveto 300 hlineto 500 vlineto -300 hlineto closepath"
  ShownAt = "BT /F 40 Tf 20 30 Td "

func programStream(data, entries: string): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func type1Program(): string =
  var parts = programFont(
    {
      ".notdef": charstring1("0 250 hsbw endchar"),
      "A": charstring1("0 600 hsbw " & LetterPath & " endchar"),
      "B": charstring1("0 600 hsbw 100 0 rmoveto 200 hlineto 400 vlineto endchar"),
    }
  )
  parts.encoding = "/Encoding StandardEncoding def\n"
  programStream(type1Font(parts), "")

const CffLetters = [
  "endchar", "10 0 rmoveto 300 0 rlineto 0 500 rlineto -300 0 rlineto endchar",
  "100 0 rmoveto 200 0 rlineto 0 400 rlineto endchar",
]

func namedCff(): CffParts =
  result = namedFont()
  result.top.add real("0.001") & number(0) & number(0) & real("0.001") & number(0) &
    number(0) & OpFontMatrix
  result.charstrings = @[]
  for letter in CffLetters:
    result.charstrings.add charstring(letter)
  result.charset = "\0" & ffontcff.be16(34, 35)
  result.encoding = "\0\2AB"

func cffProgram(): string =
  programStream(cffFont(namedCff()), "/Subtype/Type1C")

func cidProgram(): string =
  ## A program by CID whose glyphs 1 and 2 have the CIDs 700 and 65535.
  var cff = cidFont()
  cff.top = number(391) & number(392) & number(0) & OpRos
  cff.strings = @["Adobe", "Identity"]
  cff.charstrings = @[]
  for letter in CffLetters:
    cff.charstrings.add charstring(letter)
  cff.charset = "\0" & ffontcff.be16(700, 65535)
  cff.fontDictSelect = "\0\0\0\0"
  cff.fontDicts.setLen 1
  cffFont(cff)

const FontBody =
  "/BaseFont/My/Encoding/WinAnsiEncoding/FirstChar 65/LastChar 66/Widths[600 600]" &
  "/FontDescriptor<</Flags 32"

func fontDict(fileKey: string): string =
  "<</Subtype/Type1" & FontBody & fileKey & " 8 0 R>>>>"

func compositeDict(
    kind = "CIDFontType0", encoding = "Identity-H", more = "", descendant = ""
): string =
  "<</Type/Font/Subtype/Type0/BaseFont/My/Encoding/" & encoding & more &
    "/DescendantFonts[<</Type/Font/Subtype/" & kind &
    "/BaseFont/My/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>" &
    "/DW 600" & descendant & "/FontDescriptor<</Flags 4/FontFile3 8 0 R>>>>]>>"

proc openDrawing(
    program, font, content: string, fonts = StandIns(), map = ""
): PageDrawing =
  ## The font can name the program as 8 0 R and the stream `map` as 10 0 R.
  let objects = [program, font, programStream(map, "")]
  var r = openPdf(pageFile([content], "<</Font<</F 9 0 R>>>>", objects), PdfLimits())
  result = r.drawList(r.page(r.readPages, 0), fonts = fonts)

type InkBox = tuple[ink: float64, box: array[4, int]]

func covered(rgba: openArray[byte], width: int): InkBox =
  ## The ink and the box of pixels that are not white, in the picture's own order.
  var x0, y0 = high(int)
  var x1, y1 = -1
  for i in countup(3, rgba.high, 4):
    if rgba[i] > 0:
      let pixel = i div 4
      let x = pixel mod width
      let y = pixel div width
      result.ink += rgba[i].float64 / 255
      x0 = min(x0, x)
      y0 = min(y0, y)
      x1 = max(x1, x)
      y1 = max(y1, y)
  doAssert x1 >= 0, "no ink"
  result.box = [x0, y0, x1, y1]

proc findMutool(): string =
  ## Where MuPDF's mutool is, "" without it. Linux CI installs it, so there it must be found.
  result = findExe("mutool")
  if result.len == 0:
    when defined(linux):
      doAssert not existsEnv("CI"), "mutool is absent on Linux CI"
    echo "Skipping MuPDF's mutool (absent)"

proc mutoolInk(tool, pdf: string): InkBox =
  ## What MuPDF's mutool, the program at `tool`, paints of the page, at one pixel a point.
  let
    pdfPath = getTempDir() / "tpicturetext.pdf"
    ppmPath = getTempDir() / "tpicturetext.ppm"
  writeFile(pdfPath, pdf)
  let ran = execCmdEx(
    quoteShellCommand([tool, "draw", "-q", "-r", "72", "-o", ppmPath, pdfPath])
  )
  doAssert ran.exitCode == 0, ran.output
  let data = readFile(ppmPath)
  removeFile(pdfPath)
  removeFile(ppmPath)
  let mark = data.find("\n255\n")
  doAssert data.startsWith("P6\n") and mark > 0, "mutool wrote no picture"
  let size = data[3 ..< mark].splitWhitespace
  doAssert size[0] == $PageSide and size[1] == $PageSide, data[0 ..< mark]
  let raw = data[mark + 5 .. ^1]
  var x0, y0 = high(int)
  var x1, y1 = -1
  for pixel in 0 ..< PageSide * PageSide:
    let dark = 255 - raw[pixel * 3].int
    if dark > 0:
      let x = pixel mod PageSide
      let y = pixel div PageSide
      result.ink += dark.float64 / 255
      x0 = min(x0, x)
      y0 = min(y0, y)
      x1 = max(x1, x)
      y1 = max(y1, y)
  doAssert x1 >= 0, "mutool painted nothing"
  result.box = [x0, y0, x1, y1]

proc held(
    program, font, content: string,
    places: openArray[float32],
    mutool: string,
    line = 30'f32,
    map = "",
): InkBox {.discardable.} =
  ## The page's letters are in the list and in the picture, whose ink is returned, and where
  ## `mutool` names MuPDF's program, the picture has them where MuPDF paints them.
  let
    pdf = pageFile(
      [content], "<</Font<</F 9 0 R>>>>", [program, font, programStream(map, "")]
    )
    drawing = openDrawing(program, font, content, map = map)
  doAssert drawing.notes.len == 0, $drawing.notes
  doAssert drawing.list.items.len == 1 and drawing.list.items[0].kind == dkGlyphs
  let run = drawing.list.runs[drawing.list.items[0].data]
  doAssert run.count == places.len
  for i, x in places:
    let glyph = drawing.list.glyphs[run.first + i]
    doAssert glyph.x == x and glyph.y == line, $glyph.x & " " & $glyph.y
    let info = drawing.list.glyphInfo[glyph.info]
    doAssert info.outline >= 0 and not info.standIn
    doAssert drawing.list.points(PathId(info.outline)).len > 0
  let
    view = PictureView(
      toPixels: [1.0, 0, 0, -1.0, 0, PageSide.float], width: PageSide, height: PageSide
    )
    pic = picture(drawing.list, drawing.list.shown([]), view, PageSide * PageSide)
  doAssert pic.skipped[dkGlyphs] == 0
  let ours = covered(pic.rgba, PageSide)
  result = ours
  if mutool.len > 0:
    let theirs = mutoolInk(mutool, pdf)
    # Other pictures here allow a pixel of one, and ink within 1 of a path.
    doAssert abs(ours.ink - theirs.ink) < 1, $ours.ink & " " & $theirs.ink
    for i in 0 .. 3:
      doAssert abs(ours.box[i] - theirs.box[i]) <= 1, $ours.box & " " & $theirs.box

block embeddedPrograms:
  # A simple embedded Type 1 or CFF font is drawn, the latter in an OpenType file too. A code
  # without a shape would be counted in dfText and skipped[dkGlyphs], and the picture would
  # be blank.
  let
    type1 = type1Program()
    cff = cffProgram()
    mutool = findMutool()
    file = fontFile([(tag: "CFF ", bytes: cffFont(namedCff()))], "OTTO")
    openType = programStream(file, "/Subtype/OpenType")
  held(openType, fontDict("/FontFile3"), ShownAt & "(AB) Tj ET", [20'f32, 44], mutool)
  held(type1, fontDict("/FontFile"), ShownAt & "(AB) Tj ET", [20'f32, 44], mutool)
  held(type1, fontDict("/FontFile"), ShownAt & "1 Tr 2 w (A) Tj ET", [20'f32], mutool)
  held(cff, fontDict("/FontFile3"), ShownAt & "(AB) Tj ET", [20'f32, 44], mutool)
  held(cff, fontDict("/FontFile3"), ShownAt & "1 Tr 2 w (A) Tj ET", [20'f32], mutool)

block damagedProgram:
  # A program that cannot be read still takes the font handed over, for all its letters.
  let handy = initStandIn(
    fontFile(
      @[
        (tag: "name", bytes: nameTable([(3, 1, 0x409, 6, "\0H\0a\0n\0d\0y")])),
        (tag: "cmap", bytes: charTable({0x41: 1})),
      ] &
        glyphFontTables(
          [
            simpleGlyph(@[(0, 0, true), (100, 0, true), (0, 100, true)]),
            simpleGlyph(@[(0, 0, true), (400, 0, true), (0, 400, true)]),
          ]
        )
    )
  )
  let
    composite = compositeDict(more = "/ToUnicode 10 0 R")
    ofA =
      "begincmap 1 begincodespacerange <0000> <FFFF> endcodespacerange " &
      "1 beginbfchar <02BC> <0041> endbfchar endcmap"
    whole = cidProgram()
    cut = whole[0 ..< whole.find(charstring(CffLetters[2])) + 3]
  for (program, font, shown) in [
    ("not a font", fontDict("/FontFile"), "(A)"),
    ("not a font", composite, "<02BC>"),
    ("", composite, "<02BC>"),
    (cut, composite, "<02BC>"),
  ]:
    let drawing = openDrawing(
      programStream(program, ""), font, ShownAt & shown & " Tj ET", standIns(handy), ofA
    )
    doAssert drawing.notes.len == 1 and $drawing.notes[0].feature == "stand-in fonts"
    doAssert drawing.list.fonts[0].standIn == "Handy"
    doAssert drawing.list.glyphInfo[0].standIn and drawing.list.glyphInfo[0].outline >= 0
    let
      view = PictureView(
        toPixels: [1.0, 0, 0, -1.0, 0, PageSide.float],
        width: PageSide,
        height: PageSide,
      )
      pic = picture(drawing.list, drawing.list.shown([]), view, PageSide * PageSide)
    doAssert pic.skipped[dkGlyphs] == 0 and pic.rgba.ink > 0

block compositePrograms:
  # A CFF program in a Type 0 font: by CID or by name, bare or in an OpenType file.
  let
    mutool = findMutool()
    cid = cidProgram()
    named = cffFont(namedCff())
  for (file, codes) in {cid: "<02BCFFFF>", named: "<00010002>"}:
    for kind in ["CIDFontType0", "CIDFontType2"]:
      for (program, subtype) in {
        file: "CIDFontType0C",
        fontFile([(tag: "CFF ", bytes: file)], "OTTO"): "OpenType",
      }:
        let stream = programStream(program, "/Subtype/" & subtype)
        let shown = ShownAt & codes & " Tj ET"
        let ours = held(stream, compositeDict(kind), shown, [20'f32, 44], mutool)
        # A box of 12 by 20 and half of one of 8 by 16.
        doAssert abs(ours.ink - 304) < 1 and ours.box == [20, 50, 55, 69], $ours
  # A glyph map counts in an OpenType file: it gives the CIDs 5 and 6 the glyphs 1 and 2.
  let mapped = held(
    programStream(fontFile([(tag: "CFF ", bytes: named)], "OTTO"), "/Subtype/OpenType"),
    compositeDict(descendant = "/CIDToGIDMap 10 0 R"),
    ShownAt & "<00050006> Tj ET",
    [20'f32, 44],
    mutool,
    map = "\0\0\0\0\0\0\0\0\0\0\0\1\0\2",
  )
  doAssert abs(mapped.ink - 304) < 1 and mapped.box == [20, 50, 55, 69], $mapped
  # In a column the letter hangs 0.88 em below its place and half its width to the left.
  let column = compositeDict(encoding = "Identity-V")
  let ours = held(
    programStream(cid, "/Subtype/CIDFontType0C"),
    column,
    "BT /F 40 Tf 32 65.2 Td <02BC> Tj ET",
    [32'f32],
    mutool,
    65.2,
  )
  doAssert abs(ours.ink - 240) < 1 and ours.box == [20, 50, 32, 69], $ours

block cidOutsideTheProgram:
  # Nothing is painted for a CID that the program lacks, which is told.
  let program = programStream(cidProgram(), "/Subtype/CIDFontType0C")
  let drawing = openDrawing(program, compositeDict(), ShownAt & "<0001> Tj ET")
  doAssert drawing.list.glyphInfo[0].outline == -1
  doAssert $drawing.list.glyphInfo[0].facts.glyph.status == "gsNoGlyph"
  doAssert drawing.notes.len == 1 and $drawing.notes[0].feature == "text"
