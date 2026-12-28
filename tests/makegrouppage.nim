## Pages of areas, lines, texts, images and transparency groups, for the tests of their
## picture. A page is given as a tree of parts, becomes a file, and is read and painted.
import std/[assertions, importutils, math, random, strformat, strutils]
import nimPDFio/reader
from nimPDFio/geometry import isEmpty
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/picture/layers
import nimPDFio/picture/picture {.all.}
import ./fuzz/[fdrawpage, ffontsfnt]

privateAccess(Canvas)

const
  Size* = 40 ## Pixels on each side of a picture.
  Upright* = PictureView(toPixels: [0.4, 0, 0, -0.4, 0, 40], width: Size, height: Size)
  Turned* =
    PictureView(toPixels: [0.55, 0.45, 0.45, -0.55, -30, 22], width: Size, height: Size)
    ## It shows no edge of the page.
  NoLimit* = int.high
  Fixed = 10 ## Objects before those of the forms.

type
  PagePart* = object
    clip*: string ## Operators that clip it.
    alpha*: int ## In tenths.
    line*: int
      ## That of a line painted with an area, in tenths. The same one when below 0.
    blend*: BlendMode
    mask*: seq[PagePart] ## The contents of a soft mask set for this part.
    maskLuminosity*: bool ## Read its luminance instead of alpha.
    isShape*: bool ## With `/AIS`: its opacity counts in what it knocks out.
    case isForm*: bool
    of true:
      group*: string ## The `/Group` entry.
      parts*: seq[PagePart]
    of false:
      ops*: string
      ink*, lineInk*: array[3, float64] ## Of an area or a text, and of a line.
      isPath*: bool ## What it covers does not depend on its opacity.

  Source* = object ## A file's page.
    reader*: PdfReader
    list*: DrawList
    notes*: int ## How often something was told, a group unless `open` was given states.

  Sums* = seq[array[4, float64]] ## Premultiplied pixels, whole at 1.

const
  Plain* = "/Group<</S/Transparency>>"
  Isolated* = "/Group<</S/Transparency/I true>>"
  Knockout* = "/Group<</S/Transparency/K true>>"
  IsolatedKnockout* = "/Group<</S/Transparency/I true/K true>>"

func item*(
    ops: string,
    ink = [0.0, 0, 0],
    alpha = 10,
    clip = "",
    isPath = true,
    blend = bmNormal,
    line = -1,
    isShape = false,
): PagePart =
  PagePart(
    isForm: false,
    ops: ops,
    ink: ink,
    lineInk: ink,
    alpha: alpha,
    clip: clip,
    isPath: isPath,
    blend: blend,
    line: line,
    isShape: isShape,
  )

func both*(
    path: string,
    ink, lineInk: array[3, float64],
    alpha = 10,
    clip = "",
    blend = bmNormal,
    line = -1,
    isShape = false,
): PagePart =
  ## An area and its outline, painted by one operator.
  result = item(path & " B", ink, alpha, clip, true, blend, line, isShape)
  result.lineInk = lineInk

func group*(
    parts: openArray[PagePart],
    alpha = 10,
    clip = "",
    entry = Plain,
    blend = bmNormal,
    isShape = false,
): PagePart =
  PagePart(
    isForm: true,
    group: entry,
    parts: @parts,
    alpha: alpha,
    clip: clip,
    blend: blend,
    line: -1,
    isShape: isShape,
  )

func isGroup*(part: PagePart): bool =
  part.isForm and part.group in [Plain, Isolated, Knockout, IsolatedKnockout]

func isIsolated(part: PagePart): bool =
  part.group in [Isolated, IsolatedKnockout]

func knocksOut(part: PagePart): bool =
  part.group in [Knockout, IsolatedKnockout]

func isBoth(part: PagePart): bool =
  ## Whether it paints an area and its outline.
  not part.isForm and part.ops.endsWith("B")

func lineOpacity(part: PagePart): int =
  if part.line < 0: part.alpha else: part.line

func stream*(entries, data: string): string =
  &"<<{entries}/Length {data.len}>>stream\n{data}\nendstream"

let Program = fontFile(
  @[(tag: "cmap", bytes: charTable({0x41: 1, 0x42: 2}))] &
    glyphFontTables(
      [
        simpleGlyph(@[(0, 0, true), (400, 0, true), (0, 700, true)]),
        simpleGlyph(@[(0, 0, true), (900, 0, true), (0, 500, true)]),
        simpleGlyph(@[(-90, -50, true), (250, 0, true), (0, 250, false)]),
      ]
    )
)

let Dots = block:
  ## 128 x 128 pixels of 2 bits, about a quarter of them 1, the one that a key hides.
  var
    r = initRand(3)
    bytes = newString(128 * 128 div 4)
  for each in bytes.mitems:
    each = char(r.rand(255))
  bytes

func content(part: PagePart, forms: var seq[string], masks: var string): string =
  ## Operators that draw a part, whose forms are numbered from `forms.len` on.
  var start = &"q {part.clip} /A{part.alpha} gs "
  if part.blend != bmNormal:
    start.add &"/{part.blend} gs "
  if part.line >= 0:
    start.add &"/L{part.line} gs "
  if part.isShape:
    start.add "/Shape gs "
  if part.mask.len > 0:
    var marks = ""
    for mark in part.mask:
      marks.add mark.content(forms, masks)
    forms.add stream(
      "/Subtype/Form/BBox[0 0 100 100]/Group<</S/Transparency/CS/DeviceRGB>>", marks
    )
    let mode = if part.maskLuminosity: "Luminosity" else: "Alpha"
    masks.add &"/M{forms.high}<</SMask<</S/{mode}/G {FirstMore + Fixed + forms.high} 0 R>>>>"
    start.add &"/M{forms.high} gs "
  if part.isForm:
    var inner = ""
    for child in part.parts:
      inner.add child.content(forms, masks)
    forms.add stream("/Subtype/Form/BBox[-9 -9 109 109]" & part.group, inner)
    result = &"{start}/F{forms.high} Do Q\n"
  else:
    let
      (r, g, b) = (part.ink[0], part.ink[1], part.ink[2])
      (r2, g2, b2) = (part.lineInk[0], part.lineInk[1], part.lineInk[2])
    result =
      &"{start}{r:.3f} {g:.3f} {b:.3f} rg {r2:.3f} {g2:.3f} {b2:.3f} RG {part.ops} Q\n"

proc open*(parts: openArray[PagePart], states = "", pageGroup = ""): Source =
  ## Reads a page of these parts. `states` are more entries of its `/ExtGState`, and
  ## `pageGroup` one of the page itself.
  const
    Rgb = "/BitsPerComponent 8/ColorSpace/DeviceRGB"
    Colours = "\xFF\x20\x10\x10\xE0\x30\x20\x30\xF0\xF0\xF0\x10"
    Key = "/Mask[16 16 224 224 48 48]" ## The second pixel of these.
  var
    forms: seq[string] = @[]
    page, masks = ""
  for part in parts:
    page.add part.content(forms, masks)
  var resources = "<</Font<</T 8 0 R>>/ExtGState<<"
  for i in 0 .. 10:
    resources.add &"/A{i}<</ca {i / 10}/CA {i / 10}>>/L{i}<</CA {i / 10}>>"
  for mode in BlendMode:
    resources.add &"/{mode}<</BM/{($mode)[2 .. ^1]}>>"
  resources.add "/Shape<</AIS true>>" & states & masks &
    ">>/XObject<</Image 10 0 R/Masked 11 0 R" &
    "/Keyed 13 0 R/Both 14 0 R/Fitted 15 0 R/Dotted 17 0 R"
  for i in 0 ..< forms.len:
    resources.add &"/F{i} {FirstMore + Fixed + i} 0 R"
  let file = pageFile(
    [page],
    resources & ">>>>",
    @[
      "<</Subtype/TrueType/BaseFont/A/Encoding/WinAnsiEncoding/FirstChar 65/Widths[600 " &
        "600]/FontDescriptor<</Flags 32/FontFile2 9 0 R>>>>",
      stream("", Program),
      stream(
        "/Subtype/Image/Width 2/Height 2/BitsPerComponent 8/ColorSpace/DeviceRGB",
        "\xFF\x20\x10\x10\xE0\x30\x20\x30\xF0\xF0\xF0\x10",
      ),
      stream(
        "/Subtype/Image/Width 2/Height 2/BitsPerComponent 8/ColorSpace/DeviceRGB" &
          "/SMask 12 0 R",
        "\xFF\x20\x10\x10\xE0\x30\x20\x30\xF0\xF0\xF0\x10",
      ),
      stream(
        "/Subtype/Image/Width 3/Height 1/BitsPerComponent 8/ColorSpace/DeviceGray",
        "\x00\x90\xFF",
      ),
      stream("/Subtype/Image/Width 2/Height 2" & Rgb & Key, Colours),
      stream("/Subtype/Image/Width 2/Height 2/SMask 12 0 R" & Rgb & Key, Colours),
      stream("/Subtype/Image/Width 2/Height 2/SMask 16 0 R" & Rgb, Colours),
      stream(
        "/Subtype/Image/Width 2/Height 2/BitsPerComponent 8/ColorSpace/DeviceGray",
        "\x40\x00\xFF\xA0",
      ),
      stream(
        "/Subtype/Image/Width 128/Height 128/BitsPerComponent 2/Mask[1 1]" &
          "/ColorSpace[/Indexed/DeviceRGB 3<E03010FFFFFF2060D0F0E020>]",
        Dots,
      ),
    ] & forms,
  )
  const PageStart = "/Type/Page/Parent"
  doAssert file.count(PageStart) == 1
  result = Source(
    reader: openPdf(file.replace(PageStart, "/Type/Page" & pageGroup & "/Parent"))
  )
  let drawing = result.reader.drawList(result.reader.page(result.reader.readPages, 0))
  for note in drawing.notes:
    doAssert note.feature == dfGroup or states != "", $note
    result.notes += note.count
  result.list = drawing.list

proc paint*(
    source: var Source, view = Upright, maxLayerBytes = NoLimit
): tuple[canvas: Canvas, rgba: seq[byte]] =
  let shown = source.list.shown([])
  var images: PageImages
  images.load(source.reader, source.list, shown, view)
  result.canvas = paintCanvas(source.list, images, shown, view, maxLayerBytes)
  result.rgba = result.canvas.layers.take

proc paint*(parts: openArray[PagePart], view = Upright): seq[byte] =
  var source = open(parts)
  result = source.paint(view).rgba

func sums*(rgba: openArray[byte]): Sums =
  result = newSeq[array[4, float64]](rgba.len div 4)
  for i, value in rgba:
    result[i div 4][i mod 4] = value.float64 / 255

func distance*(rgba: openArray[byte], sums: Sums): float64 =
  ## The largest one, in 1/255.
  for i, value in rgba:
    result = max(result, abs(value.float64 - 255 * sums[i div 4][i mod 4]))

func cut*(rgba: openArray[byte], left, top, width, height: int): seq[byte] =
  for y in top ..< top + height:
    let first = 4 * (y * Size + left)
    result.add rgba[first ..< first + 4 * width]

proc checkTiles*(
    source: var Source, whole: openArray[byte], view: PictureView, side = 16
) =
  let shown = source.list.shown([])
  var images: PageImages
  images.load(source.reader, source.list, shown, view)
  for top in countup(0, Size - 1, side):
    for left in countup(0, Size - 1, side):
      var tile = view
      tile.width = min(side, Size - left)
      tile.height = min(side, Size - top)
      tile.toPixels[4] -= left.float64
      tile.toPixels[5] -= top.float64
      doAssert source.list.picture(images, shown, tile, side * side).rgba ==
        whole.cut(left, top, tile.width, tile.height), "a tile is its part of the whole"

const
  Grounds* = [
    item("0 0 50 100 re f", [0.8, 0.4, 0.2]), item("50 0 50 100 re f", [0.2, 0.6, 0.7])
  ]
  Spots = [20, 45, 55, 75]
    ## Under the first area, under both on each ground, the second.

func first*(alpha = 10, clip = "", blend = bmNormal): PagePart =
  item("10 10 50 80 re f", [0.9, 0.8, 0.1], alpha, clip, blend = blend)

func second*(alpha = 10, blend = bmNormal, isShape = false): PagePart =
  item("40 10 50 80 re f", [0.3, 0.2, 0.9], alpha, blend = blend, isShape = isShape)

func spots*(rgba: openArray[byte]): string =
  ## The colours halfway up, as the table has them.
  for x in Spots:
    let at = 4 * (Size div 2 * Size + x * Size div 100)
    result.add rgba[at].toHex & rgba[at + 1].toHex & rgba[at + 2].toHex & " "
  result = result.strip.toLowerAscii

func near*(a, b: string, most: int): bool =
  ## Whether no colour of two rows of spots differs by more than `most`.
  result = a.len == b.len
  if result:
    for i in countup(0, a.len - 2, 1):
      if i mod 7 in [0, 2, 4]:
        result =
          result and abs(parseHexInt(a[i .. i + 1]) - parseHexInt(b[i .. i + 1])) <= most

proc at*(r: var Rand): string =
  &"{r.rand(100.0):.2f} {r.rand(100.0):.2f}"

proc clip*(r: var Rand): string =
  ## Half of the parts have none.
  case r.rand(5)
  of 0:
    &"{r.at} {r.rand(20.0 .. 80.0):.2f} {r.rand(20.0 .. 80.0):.2f} re W n"
  of 1:
    &"{r.at} m {r.at} l {r.at} l h W n"
  of 2:
    &"{r.at} m {r.at} {r.at} {r.at} c h W* n"
  else:
    ""

proc randomParts*(
    r: var Rand, count, depth: int, modes: openArray[BlendMode] = [], knocksOut = false
): seq[PagePart] =
  ## Areas, lines, texts, images and groups in one another, half of them with one of `modes`.
  ## With `knocksOut` half of the groups do, a fifth of the opacities count as shape, and some
  ## areas come with their outline.
  for i in 0 ..< count:
    let
      ink = [r.rand(100) / 100, r.rand(100) / 100, r.rand(100) / 100]
      alpha = r.rand(3 .. 10)
      kind = r.rand(if depth > 0: 7 else: 4)
    var part =
      case kind
      of 0:
        item(&"{r.at} m {r.at} l {r.at} {r.at} {r.at} c f", ink)
      of 1:
        item(&"{r.at} {r.rand(60.0):.2f} {r.rand(60.0):.2f} re f", ink)
      of 2:
        item(&"{r.rand(9.0):.2f} w {r.at} m {r.at} l {r.at} l S", ink)
      of 3:
        item(&"BT /T 40 Tf {r.at} Td (AB) Tj ET", ink, isPath = false)
      of 4:
        item(&"q 50 0 0 40 {r.at} cm /Image Do Q", isPath = false)
      else:
        group(
          r.randomParts(r.rand(1 .. 3), depth - 1, modes, knocksOut),
          entry =
            if knocksOut:
              r.sample([Plain, Isolated, Knockout, IsolatedKnockout])
            else:
              r.sample([Plain, Plain, Isolated]),
        )
    part.alpha = alpha
    part.clip = r.clip
    if modes.len > 0 and r.rand(1) == 0:
      part.blend = r.sample(modes)
    if knocksOut:
      part.isShape = r.rand(4) == 0
      if kind == 2 and r.rand(1) == 0:
        part.ops = part.ops[0 ..^ 2] & "B"
        part.line = r.rand(-1 .. 10)
        part.lineInk = [r.rand(100) / 100, r.rand(100) / 100, r.rand(100) / 100]
    result.add part

const Slack = 1e-6 ## For float64.

type
  Rgb = array[3, float64]
  Pixel* = array[4, float64] ## Premultiplied, whole at 1.

# The formulas of the standard, in float64

func light(c: Rgb): float64 =
  0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]

func withLight(c: Rgb, light: float64): Rgb =
  for i in 0 .. 2:
    result[i] = c[i] + light - c.light
  let
    now = result.light
    (low, high) = (min(result), max(result))
  if low < -Slack:
    for part in result.mitems:
      part = now + (part - now) * now / (now - low)
  if high > 1 + Slack:
    for part in result.mitems:
      part = now + (part - now) * (1 - now) / (high - now)

func range(c: Rgb): float64 =
  max(c) - min(c)

func withRange(c: Rgb, range: float64): Rgb =
  if c.range > 0:
    for i in 0 .. 2:
      result[i] = (c[i] - min(c)) * range / c.range

func hardLight(b, s: float64): float64 =
  if s <= 0.5:
    2 * b * s
  else:
    b + (2 * s - 1) - b * (2 * s - 1)

func softLight(b, s: float64): float64 =
  let curve =
    if b <= 0.25:
      ((16 * b - 12) * b + 4) * b
    else:
      sqrt(b)
  result =
    if s <= 0.5:
      b - (1 - 2 * s) * b * (1 - b)
    else:
      b + (2 * s - 1) * (curve - b)

func blend(mode: BlendMode, b, s: Rgb): Rgb =
  case mode
  of bmHue:
    result = s.withRange(b.range).withLight(b.light)
  of bmSaturation:
    result = b.withRange(s.range).withLight(b.light)
  of bmColor:
    result = s.withLight(b.light)
  of bmLuminosity:
    result = b.withLight(s.light)
  else:
    for i in 0 .. 2:
      let (b, s) = (b[i], s[i])
      result[i] =
        case mode
        of bmMultiply:
          b * s
        of bmScreen:
          b + s - b * s
        of bmOverlay:
          hardLight(s, b)
        of bmDarken:
          min(b, s)
        of bmLighten:
          max(b, s)
        of bmColorDodge:
          if b <= 0:
            0.0
          elif s >= 1:
            1.0
          else:
            min(1, b / (1 - s))
        of bmColorBurn:
          if b >= 1:
            1.0
          elif s <= 0:
            0.0
          else:
            1 - min(1, (1 - b) / s)
        of bmHardLight:
          hardLight(b, s)
        of bmSoftLight:
          softLight(b, s)
        of bmDifference:
          abs(b - s)
        of bmExclusion:
          b + s - 2 * b * s
        else:
          s

func step*(
    layer, backdrop, source: Pixel, level: float64, mode: BlendMode, shape: float64
): Pixel =
  ## What a pixel painted at a level leaves on its layer, by the formula of the standard.
  ## `shape` is how much of the layer it takes away.
  let
    (a, ab) = (source[3], backdrop[3])
    kept = 1 - shape
  var mixed: Rgb
  if a > 0 and ab > 0:
    var b, s: Rgb
    for i in 0 .. 2:
      b[i] = backdrop[i] / ab
      s[i] = source[i] / a
    mixed = mode.blend(b, s)
  for i in 0 .. 2:
    result[i] = level * (source[i] * (1 - ab) + a * ab * mixed[i]) + kept * layer[i]
  result[3] = level * a + kept * layer[3]

func step*(layer, backdrop, source: Pixel, level: float64, mode: BlendMode): Pixel =
  ## The same outside of a group that knocks out, where it takes away what it hides.
  step(layer, backdrop, source, level, mode, level * source[3])

func whole*(p: openArray[byte]): Pixel =
  [p[0].float64 / 255, p[1].float64 / 255, p[2].float64 / 255, p[3].float64 / 255]

# The slow compositor for a page

type Layer = object
  rgba, behind: seq[Pixel]
  shape: seq[float64] ## How far all that was painted on it reaches together.
  knocksOut: bool

func initLayer(size: int, knocksOut = false): Layer =
  Layer(
    rgba: newSeq[Pixel](size),
    behind: newSeq[Pixel](size),
    shape: newSeq[float64](size),
    knocksOut: knocksOut,
  )

func rounded(v: float64): float64 =
  floor(255 * v + 0.5) / 255

func rounded(p: Pixel): Pixel =
  for i in 0 .. 3:
    result[i] = p[i].rounded

func backdrop(layer: Layer, x: int): Pixel =
  ## In a group that knocks out, what stands before an item is no part of it.
  if layer.knocksOut:
    result = layer.behind[x]
  else:
    for i in 0 .. 3:
      result[i] = layer.rgba[x][i] + (1 - layer.rgba[x][3]) * layer.behind[x][i]
    result = result.rounded

func add(
    layer: var Layer,
    x: int,
    source: Pixel,
    level: float64,
    mode: BlendMode,
    shape: float64,
) =
  ## Every step is rounded to a byte, as the layers of the library are. Only so can the
  ## modes be compared whose formula jumps: from there on 1 of 255 can become 200.
  let taken =
    if layer.knocksOut:
      shape
    else:
      level * source[3]
  layer.rgba[x] =
    layer.rgba[x].step(layer.backdrop(x), source, level, mode, taken).rounded
  layer.shape[x] = rounded(shape + (1 - shape) * layer.shape[x])

proc isBeside(part: PagePart, clip: string): bool =
  ## Whether a path or text lies wholly beside the rectangle around a clip. It is not
  ## painted then, though the two may share a pixel that the clip shows whole.
  open([item(part.ops, clip = clip)]).list.items[0].box.isEmpty

proc opening(clip: string, view: PictureView): Sums =
  ## What a clip lets through, as the opacity of its pixels.
  if clip.strip == "":
    result = newSeq[Pixel](view.width * view.height)
    for pixel in result.mitems:
      pixel[3] = 1
  else:
    result = paint([item("-9 -9 200 200 re f", clip = clip)], view).sums

func asPlain(ops: string): string =
  ## The same place for the image that has neither a mask nor a key.
  ops.multiReplace(
    ("/Masked", "/Image"),
    ("/Keyed", "/Image"),
    ("/Both", "/Image"),
    ("/Fitted", "/Image"),
    ("/Dotted", "/Image"),
  )

proc addPart(
  layer: var Layer, part: PagePart, around, layers: string, view: PictureView
)

proc softMask(part: PagePart, view: PictureView): seq[float64] =
  if part.mask.len > 0:
    var mask = initLayer(view.width * view.height)
    for mark in part.mask:
      mask.addPart(mark, "", "", view)
    result = newSeq[float64](mask.rgba.len)
    for i, pixel in mask.rgba:
      let light = 0.3 * pixel[0] + 0.59 * pixel[1] + 0.11 * pixel[2]
      result[i] = (if part.maskLuminosity: light else: pixel[3]).rounded

func at(mask: seq[float64], pixel: int): float64 =
  if mask.len > 0:
    mask[pixel]
  else:
    1.0

proc addItem(layer: var Layer, part: PagePart, clip: string, view: PictureView) =
  ## What a path or text covers alone is taken from the library, painted in the normal mode,
  ## and so are the colours of an image with what its own mask or key leaves of them.
  const Letters = "(AB) Tj"
  if Letters in part.ops:
    for letter in ["(A) Tj", "24 0 Td (B) Tj"]: # They overlap, and count one by one.
      var alone = part
      alone.ops = part.ops.replace(Letters, letter)
      layer.addItem(alone, clip, view)
  elif part.isPath or "Tj" in part.ops:
    let
      mask = part.softMask(view)
      covered = paint([item(part.ops, part.ink, part.alpha, clip)], view).sums
      reach = paint([item(part.ops, part.ink, 10, clip)], view).sums
    var ink = [0.0, 0, 0, 1]
    for i in 0 .. 2:
      ink[i] = round(255 * part.ink[i]) / 255
    for x, pixel in covered:
      let
        strength = rounded(pixel[3] * mask.at(x))
        shape =
          if part.isShape:
            strength
          else:
            reach[x][3]
      layer.add(x, ink, strength, part.blend, shape)
  else:
    let
      colours = paint([item(part.ops)], view).sums
      through = clip.opening(view)
      isKeyed = "/Keyed" in part.ops or "/Dotted" in part.ops
      # An opaque one reaches a little further than one that is seen through.
      mask =
        if "/Masked" in part.ops or "/Both" in part.ops or "/Fitted" in part.ops:
          newSeq[float64]()
        else:
          part.softMask(view)
      isOpaque = part.alpha == 10 and mask.len == 0 and "/Image" in part.ops
      square =
        paint([item(part.ops.asPlain, alpha = if isOpaque: 10 else: 5)], view).sums
      opacity = float32(part.alpha / 10).float64 # As the list has it.
    for x, colour in colours:
      if square[x][3] > 0:
        let
          level = rounded(opacity * rounded(through[x][3] * mask.at(x)))
          shape =
            if part.isShape:
              level * colour[3]
            elif isKeyed:
              through[x][3] * colour[3]
            else:
              through[x][3]
        layer.add(x, colour, level, part.blend, shape)

proc addGroup(
    layer: var Layer, part: PagePart, clip, layers: string, view: PictureView
) =
  var inner = initLayer(layer.rgba.len, part.knocksOut)
  if not part.isIsolated:
    for x in 0 ..< inner.behind.len:
      inner.behind[x] = layer.backdrop(x)
  for child in part.parts:
    inner.addPart(child, "", layers & clip, view)
  let
    through = clip.opening(view)
    mask = part.softMask(view)
  for x, pixel in inner.rgba:
    # As fine as the library has it.
    let level =
      floor(round(part.alpha / 10 * 65280) * rounded(through[x][3] * mask.at(x)) + 0.5) /
      65280
    layer.add(
      x,
      pixel,
      level,
      part.blend,
      inner.shape[x] * (if part.isShape: level else: through[x][3]),
    )

proc addBoth(
    layer: var Layer, part: PagePart, clip, layers: string, view: PictureView
) =
  ## An area and its outline, which one operator paints: a group that knocks out unless both
  ## are opaque and in the normal mode. Each has the clip.
  var parts: array[2, PagePart]
  for i, operator in ["f", "S"]:
    parts[i] = part
    parts[i].ops = part.ops[0 ..^ 2] & operator
  parts[1].alpha = part.lineOpacity
  parts[1].ink = part.lineInk
  if parts[1].alpha == 0:
    layer.addPart(parts[0], clip, layers, view)
  elif part.alpha == 10 and parts[1].alpha == 10 and part.blend == bmNormal and
      part.mask.len == 0:
    for each in parts:
      layer.addPart(each, clip, layers, view)
  else:
    var together = group([], entry = Knockout)
    for each in parts.mitems:
      each.clip = clip
      together.parts.add each
    layer.addGroup(together, "", layers, view)

proc addPart(
    layer: var Layer, part: PagePart, around, layers: string, view: PictureView
) =
  ## `around` clips what stands around the part and has no layer of its own, `layers` the
  ## layers around that.
  let clip = around & part.clip & " "
  if part.isBoth:
    var each = part
    each.clip = ""
    layer.addBoth(each, clip, layers, view)
  elif not part.isForm:
    if not part.isBeside(layers & clip):
      layer.addItem(part, clip, view)
  elif part.isGroup and (
    part.alpha < 10 or part.isIsolated or part.knocksOut or part.blend != bmNormal or
    layer.knocksOut or part.mask.len > 0
  ):
    layer.addGroup(part, clip, layers, view)
  else:
    for child in part.parts:
      var each = child
      if not part.isGroup and each.blend == bmNormal:
        each.blend = part.blend # A form that is no group hands its mode on.
      layer.addPart(each, clip, layers, view)

proc composited*(parts: openArray[PagePart], view = Upright): seq[Pixel] =
  ## The picture of a page by the formulas of the standard, one pixel after the other.
  var page = initLayer(view.width * view.height)
  for part in parts:
    page.addPart(part, "", "", view)
  result = page.rgba
