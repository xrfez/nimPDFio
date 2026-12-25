## Groups in the picture of a page. Without layers each group was counted as skipped, and
## `rows` failed at its first one.
##
## Each of these was removed or changed alone, and the block named here failed:
## rows: a layer for an opaque group under a clip that cuts pixels, the clip chosen again at
## the end of a group, the place of an item cut to its layer, the note of what an item or a
## layer touched, more room for a larger layer, a group without opacity cut to nothing
## layersOpened: no layer for one that is opaque, has no opacity or no pixels, and the page
## as a clip in a turned view
## straight: the place of what follows a group that is painted straight
## clipKeptForThePicture: a clip worked out for the layer in which it is first met
## touchedOnly, manyGroups: all of a layer laid down, not what was touched
## roomIsClean: a layer that is not cleared when it was laid down
## halves: the limit on the bytes of layers, `skipped` begun anew for each part, and a part
## of one pixel, which has no halves
## contracts: each `doAssert` of layers.nim, and that of an item beside its layer
## randomPages: an image cut to its layer, with and without a mask, and the note of what it
## touched
import std/[assertions, importutils, math, random, strformat, strutils]
import nimPDFio/[geometry, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
import nimPDFio/picture/[coverage, layers]
import nimPDFio/picture/picture {.all.}
import ./fuzz/[fdocpages, fdrawpage, ffontsfnt]

privateAccess(Canvas)

const
  Size = 40 ## Pixels on each side of a picture.
  Upright = PictureView(toPixels: [0.4, 0, 0, -0.4, 0, 40], width: Size, height: Size)
  Turned =
    PictureView(toPixels: [0.55, 0.45, 0.45, -0.55, -30, 22], width: Size, height: Size)
    ## It shows no edge of the page.
  NoLimit = int.high

# A page as a tree, which becomes a file and is painted by a slow compositor

type
  Part = object
    clip: string ## Operators that clip it.
    alpha: int ## In tenths.
    case isForm: bool
    of true:
      group: string ## The `/Group` entry.
      parts: seq[Part]
    of false:
      ops: string
      ink: array[3, float64]
      isPath: bool ## What it covers does not depend on its opacity.

  Source = object ## A file's page.
    reader: PdfReader
    list: DrawList
    notes: int ## How often `dfGroup` was told.

  Sums = seq[array[4, float64]] ## Premultiplied pixels, whole at 1.

const
  Plain = "/Group<</S/Transparency>>"
  Isolated = "/Group<</S/Transparency/I true>>"

func item(ops: string, ink = [0.0, 0, 0], alpha = 10, clip = "", isPath = true): Part =
  Part(isForm: false, ops: ops, ink: ink, alpha: alpha, clip: clip, isPath: isPath)

func group(parts: openArray[Part], alpha = 10, clip = "", entry = Plain): Part =
  Part(isForm: true, group: entry, parts: @parts, alpha: alpha, clip: clip)

func isGroup(part: Part): bool =
  part.isForm and part.group in [Plain, Isolated]

func stream(entries, data: string): string =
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

func content(part: Part, forms: var seq[string]): string =
  ## Operators that draw a part, whose forms are numbered from `forms.len` on.
  let start = &"q {part.clip} /A{part.alpha} gs "
  if part.isForm:
    var inner = ""
    for child in part.parts:
      inner.add child.content(forms)
    forms.add stream("/Subtype/Form/BBox[-9 -9 109 109]" & part.group, inner)
    result = &"{start}/F{forms.high} Do Q\n"
  else:
    let (r, g, b) = (part.ink[0], part.ink[1], part.ink[2])
    result =
      &"{start}{r:.3f} {g:.3f} {b:.3f} rg {r:.3f} {g:.3f} {b:.3f} RG {part.ops} Q\n"

proc open(parts: openArray[Part]): Source =
  const Fixed = 3 ## Objects before those of the forms.
  var
    forms: seq[string] = @[]
    page = ""
  for part in parts:
    page.add part.content(forms)
  var resources = "<</Font<</T 8 0 R>>/ExtGState<<"
  for i in 0 .. 10:
    resources.add &"/A{i}<</ca {i / 10}/CA {i / 10}>>"
  resources.add ">>/XObject<</Image 10 0 R"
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
    ] & forms,
  )
  result = Source(reader: openPdf(file))
  let drawing = result.reader.drawList(result.reader.page(result.reader.readPages, 0))
  for note in drawing.notes:
    doAssert note.feature == dfGroup, $note
    result.notes = note.count
  result.list = drawing.list

proc paint(
    source: var Source, view = Upright, maxLayerBytes = NoLimit
): tuple[canvas: Canvas, rgba: seq[byte]] =
  let shown = source.list.shown([])
  var images: PageImages
  images.load(source.reader, source.list, shown, view)
  result.canvas = paintCanvas(source.list, images, shown, view, maxLayerBytes)
  result.rgba = result.canvas.layers.take

proc paint(parts: openArray[Part], view = Upright): seq[byte] =
  var source = open(parts)
  result = source.paint(view).rgba

func sums(rgba: openArray[byte]): Sums =
  result = newSeq[array[4, float64]](rgba.len div 4)
  for i, value in rgba:
    result[i div 4][i mod 4] = value.float64 / 255

func lay(below: var Sums, above: Sums, opacity: float64, clip: Sums) =
  for i in 0 ..< below.len:
    let
      level = opacity * clip[i][3]
      rest = 1 - above[i][3] * level
    for k in 0 .. 3:
      below[i][k] = above[i][k] * level + below[i][k] * rest

proc isBeside(part: Part, clip: string): bool =
  ## Whether a path or text lies wholly beside the rectangle around a clip. It is not
  ## painted then, though the two may share a pixel that the clip shows whole.
  open([item(part.ops, clip = clip)]).list.items[0].box.isEmpty

proc composite(below: var Sums, part: Part, around, layers: string, view: PictureView) =
  ## Lays a part over `below` by the formula of the standard, in float64. What each path,
  ## text, image or clip covers alone is taken from the library. `around` clips what stands
  ## around the part and has no layer of its own, `layers` the layers around that.
  let clip = around & part.clip & " "
  var all = newSeq[array[4, float64]](below.len)
  for pixel in all.mitems:
    pixel = [1.0, 1, 1, 1]
  if not part.isForm and part.isBeside(layers & clip):
    discard
  elif not part.isForm:
    var alone = part
    alone.clip = clip
    if part.isPath:
      # Its coverage, in the colour of the list and with the opacity that no byte rounds.
      alone.alpha = 10
      all = paint([alone], view).sums
      var ink = [0.0, 0, 0, 1]
      for i in 0 .. 2:
        ink[i] = round(255 * part.ink[i]) / 255
      var full = newSeq[array[4, float64]](below.len)
      for pixel in full.mitems:
        pixel = ink
      below.lay(full, part.alpha / 10, all)
    else:
      below.lay(paint([alone], view).sums, 1, all)
  elif part.isGroup and (part.alpha < 10 or part.group == Isolated):
    var layer = newSeq[array[4, float64]](below.len)
    for child in part.parts:
      layer.composite(child, "", layers & clip, view)
    if clip.strip != "":
      all = paint([item("-9 -9 200 200 re f", clip = clip)], view).sums
    below.lay(layer, part.alpha / 10, all)
  else:
    for child in part.parts:
      var each = child
      if not part.isGroup:
        # A form that is no group hands on its opacity, which `gs` in it replaces.
        each.alpha = min(each.alpha, part.alpha)
      below.composite(each, clip, layers, view)

proc composited(parts: openArray[Part], view = Upright): Sums =
  result = newSeq[array[4, float64]](view.width * view.height)
  for part in parts:
    result.composite(part, "", "", view)

func distance(rgba: openArray[byte], sums: Sums): float64 =
  ## The largest one, in 1/255.
  for i, value in rgba:
    result = max(result, abs(value.float64 - 255 * sums[i div 4][i mod 4]))

func cut(rgba: openArray[byte], left, top, width, height: int): seq[byte] =
  for y in top ..< top + height:
    let first = 4 * (y * Size + left)
    result.add rgba[first ..< first + 4 * width]

proc checkTiles(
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

# The rows of the measured table

const
  Grounds = [
    item("0 0 50 100 re f", [0.8, 0.4, 0.2]), item("50 0 50 100 re f", [0.2, 0.6, 0.7])
  ]
  Spots = [20, 45, 55, 75]
    ## Under the first area, under both on each ground, the second.

func first(alpha = 10, clip = ""): Part =
  item("10 10 50 80 re f", [0.9, 0.8, 0.1], alpha, clip)

func second(alpha = 10): Part =
  item("40 10 50 80 re f", [0.3, 0.2, 0.9], alpha)

func spots(rgba: openArray[byte]): string =
  ## The colours halfway up, as the table has them.
  for x in Spots:
    let at = 4 * (Size div 2 * Size + x * Size div 100)
    result.add rgba[at].toHex & rgba[at + 1].toHex & rgba[at + 2].toHex & " "
  result = result.strip.toLowerAscii

func near(a, b: string, most: int): bool =
  ## Whether no colour of two rows of spots differs by more than `most`.
  result = a.len == b.len
  if result:
    for i in countup(0, a.len - 2, 1):
      if i mod 7 in [0, 2, 4]:
        result =
          result and abs(parseHexInt(a[i .. i + 1]) - parseHexInt(b[i .. i + 1])) <= most

proc row(name: string, part: Part, want = "", notes = 0) =
  ## Checks a group over the two grounds, also against the formula of the table when `want`
  ## has it.
  let parts = @Grounds & part
  var source = open(parts)
  let (canvas, rgba) = source.paint()
  doAssert canvas.skipped == default(Canvas).skipped, name
  doAssert source.notes == notes, name & " told " & $source.notes
  let off = rgba.distance(composited(parts))
  doAssert off <= 1, &"{name} is {off} off the formula"
  if want != "":
    doAssert rgba.spots.near(want, 1), name & " gave " & rgba.spots
  source.checkTiles(rgba, Upright)

block rows:
  const
    A = first(5)
    B = second(5)
    AsForm = "d99926 936686 6c73a6 4066cc"
    AtHalf = "d2802d af665c 5086ac 3980bf"
    Bare = "cc6633 cc6633 3399b2 3399b2"
  row("g-none1", group([A, B], entry = ""), AsForm)
  row("g-none-outer", group([first(5), second(5)], entry = "", alpha = 5), AsForm)
  row("g-I0K0-ca1", group([A, B]), AsForm)
  row("g-I0K0-ca0.5", group([A, B], alpha = 5), AtHalf)
  row("g-I1K0-ca1", group([A, B], entry = Isolated), AsForm)
  row("g-I1K0-ca0.5", group([A, B], alpha = 5, entry = Isolated), AtHalf)
  row(
    "g-nest",
    group([A, group([A, B], alpha = 5)], alpha = 5),
    "d4862b c27644 5d9797 368cb9",
  )
  row(
    "g-nest-IinN", group([A, group([A, B], alpha = 7, entry = Isolated), B], alpha = 3)
  )
  row(
    "g-nest-NinI", group([A, group([A, B], alpha = 7), B], alpha = 3, entry = Isolated)
  )
  row("g-empty", group([], alpha = 5), Bare)
  row("g-ca0", group([A, B], alpha = 0), Bare)
  for (odd, entry) in [
    ("o-noS", "/Group<</I true>>"),
    ("o-badS", "/Group<</S/Foo>>"),
    ("o-num", "/Group 7"),
    ("o-name", "/Group/Transparency"),
    ("o-dead", "/Group 999 0 R"),
  ]:
    row(odd, group([A, B], entry = entry), AsForm, notes = 1)
  # Each clip around the group, in it, both, and one that lets nothing through.
  for alpha in [5, 10]:
    for entry in [Plain, Isolated]:
      for clip in [
        "13.3 21.7 60 41 re W n", "50 5 m 95 50 l 50 95 l 5 50 l h W n",
        "20 20 m 80 30 l 40 90 l h W n 5 5 m 95 50 l 5 95 l h W n", "30 30 m W n",
        "0 0 1 1 re W n",
      ]:
        let clipped = first(5, clip)
        row("g-clip-around", group([A, B], alpha = alpha, clip = clip, entry = entry))
        row("g-clip-inside", group([clipped, B], alpha = alpha, entry = entry))
        row("both", group([clipped, B], alpha = alpha, clip = clip, entry = entry))
  row("no area", group([A, B], alpha = 5, clip = "20 20 0 50 re W n"))

block knockoutIsLeftOut:
  # It is told, and the parts show one over the other.
  var
    knockout = open(
      [
        group(
          [first(5), second(5)], alpha = 5, entry = "/Group<</S/Transparency/K true>>"
        )
      ]
    )
    plain = open([group([first(5), second(5)], alpha = 5)])
  doAssert knockout.notes == 1 and knockout.paint().rgba == plain.paint().rgba

# Which groups get a layer

proc opened(parts: openArray[Part], view = Upright): int =
  var source = open(parts)
  result = source.paint(view).canvas.layers.opened

block layersOpened:
  const Slanted = "50 5 m 95 50 l 50 95 l 5 50 l h W n"
  let parts = [first(5), second(5)]
  doAssert opened([group(parts, alpha = 5)]) == 1
  doAssert opened([group([group(parts, alpha = 5)], alpha = 5)]) == 2
  # An opaque one is painted straight, also under a rectangle, but not under another clip.
  for clip in ["", "13.3 21.7 60 41 re W n"]:
    doAssert opened([group(parts, clip = clip, entry = Isolated)]) == 0
  doAssert opened([group(parts, clip = Slanted, entry = Isolated)]) == 1
  # In a turned view a rectangle cuts pixels, except for the page itself.
  doAssert opened([group(parts, entry = Isolated)], Turned) == 0
  doAssert opened([group(parts, clip = "0 0 100 100 re W n", entry = Isolated)], Turned) ==
    0
  doAssert opened([group(parts, clip = "20 20 60 60 re W n", entry = Isolated)], Turned) ==
    1
  # What cannot show needs none: no opacity, no area, beside the picture, also within.
  doAssert opened([group([group(parts, alpha = 5)], alpha = 0)]) == 0
  doAssert opened([group(parts, alpha = 5, clip = "30 30 m W n")]) == 0
  doAssert opened([group([], alpha = 5)]) == 0
  var beside = Upright
  beside.toPixels[4] += 200
  doAssert opened([group(parts, alpha = 5)], beside) == 0

block straight:
  # A group painted straight leaves the bytes that its parts leave, cut by its rectangle,
  # though their frames reach past that.
  const Clip = "13.3 21.7 60 41 re W n"
  let parts = [first(5), second(5), item("4 w 0 0 m 99 90 l S", alpha = 7)]
  for view in [Upright, Turned]:
    var clip = Clip
    if view == Turned:
      clip = "0 0 100 100 re W n"
    let after = second(3)
    doAssert paint([group(parts, clip = clip, entry = Isolated), after], view) ==
      paint([group(parts, clip = clip, entry = ""), after], view)

block pageEdge:
  # The edge of the page, which a turned view cuts pixels at, counts once.
  let
    parts = [
      item("-9 -9 200 200 re f", [0.9, 0.9, 0.9]),
      item("-9 -9 200 200 re f", [1.0, 0, 0], 5),
    ]
    view =
      PictureView(toPixels: [0.3, 0.1, 0.1, -0.3, 3, 31], width: Size, height: Size)
    plain = [group(parts, alpha = 5)]
    clipped = [group(parts, alpha = 5, clip = "0 0 100 100 re W n")]
  doAssert paint(plain, view) == paint(clipped, view)
  doAssert paint(plain, view).distance(composited(plain, view)) <= 1

# Work and memory

func box(x0, y0, x1, y1: float32): Box =
  Box(x0: x0, y0: y0, x1: x1, y1: y1)

proc fill(
    b: var DrawBuilder, points: openArray[Point], clip = WholePage, vis = Always
) =
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.closePath()
  b.addItem(
    DrawItem(
      kind: dkFill,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [200'u8, 60, 20])),
      alpha: 0.6,
      clip: clip,
      vis: vis,
    )
  )

proc fill(b: var DrawBuilder, area: Box, clip = WholePage, vis = Always) =
  b.fill(
    [
      Point(x: area.x0, y: area.y0),
      Point(x: area.x1, y: area.y0),
      Point(x: area.x1, y: area.y1),
      Point(x: area.x0, y: area.y1),
    ],
    clip,
    vis,
  )

const
  Page = Box(x0: 0, y0: 0, x1: Size, y1: Size)
  Direct = PictureView(toPixels: IdentityMatrix, width: Size, height: Size)

proc canvas(list: DrawList, on: openArray[bool] = [], limit = NoLimit): Canvas =
  paintCanvas(list, PageImages(), list.shown(on), Direct, limit)

block hiddenGroup:
  # A group of a layer that is off, in one that shows, and the same the other way round.
  proc drawn(inner, outer: bool): DrawList =
    var b = initDrawBuilder(Page)
    let layer = b.addRule(voLayer, layer = LayerId(0))
    discard b.beginGroup(alpha = 0.5, vis = if outer: layer else: Always)
    b.fill(box(2, 2, 20, 20))
    discard b.beginGroup(alpha = 0.5, vis = if inner: layer else: Always)
    b.fill(box(10, 10, 30, 30))
    b.endGroup()
    b.endGroup()
    b.fill(box(15, 5, 25, 35))
    b.finish()

  proc pixels(list: DrawList, on: bool): seq[byte] =
    var c = list.canvas([on])
    doAssert c.skipped == default(Canvas).skipped
    result = c.layers.take

  var without = initDrawBuilder(Page)
  discard without.beginGroup(alpha = 0.5)
  without.fill(box(2, 2, 20, 20))
  without.endGroup()
  without.fill(box(15, 5, 25, 35))
  doAssert drawn(true, false).pixels(false) == without.finish().pixels(true)
  var alone = initDrawBuilder(Page)
  alone.fill(box(15, 5, 25, 35))
  doAssert drawn(false, true).pixels(false) == alone.finish().pixels(true)
  doAssert drawn(true, false).pixels(true) == drawn(false, true).pixels(true)

block clipKeptForThePicture:
  # A clip met first in a small layer is worked out for all of the picture, as another one
  # of the same shape is that is met outside.
  proc drawn(sameClip: bool): seq[byte] =
    var b = initDrawBuilder(Page)
    var clips: array[2, ClipId]
    for clip in clips.mitems:
      b.moveTo(Point(x: 20, y: 1))
      b.lineTo(Point(x: 39, y: 20))
      b.lineTo(Point(x: 20, y: 39))
      b.lineTo(Point(x: 1, y: 20))
      clip = b.addPathClip(WholePage, b.endPath())
    discard b.beginGroup(alpha = 0.5)
    b.fill(box(15, 15, 18, 18), clips[0])
    b.endGroup()
    b.fill(Page, clips[if sameClip: 0 else: 1])
    var c = b.finish().canvas
    result = c.layers.take

  doAssert drawn(true) == drawn(false)

block touchedOnly:
  # A curve whose control points lie far from it, in a group as large as they reach. What
  # is laid down is what the curve touches, and the room is clean for the next group.
  var b = initDrawBuilder(Page)
  for i in 1 .. 2:
    discard b.beginGroup(alpha = 0.5)
    b.moveTo(Point(x: 5, y: 5))
    b.cubicTo(Point(x: 5, y: 39), Point(x: 35, y: -30), Point(x: 35, y: 5))
    b.closePath()
    b.addItem(
      DrawItem(kind: dkFill, data: b.endPath().int32, paint: b.addPaint(Paint()))
    )
    b.endGroup()
  let c = b.finish().canvas
  doAssert c.layers.opened == 2
  doAssert c.layers.laid in 1 .. 2 * 34 * 20, $c.layers.laid

block roomIsClean:
  # The second group is smaller, so its rows lie elsewhere in the room of the first.
  proc drawn(first: bool): seq[byte] =
    var b = initDrawBuilder(Page)
    if first:
      discard b.beginGroup(alpha = 0.001)
      b.fill(Page)
      b.endGroup()
    discard b.beginGroup(alpha = 0.5)
    b.fill([Point(x: 5, y: 5), Point(x: 15, y: 5), Point(x: 5, y: 30)])
    b.endGroup()
    var c = b.finish().canvas
    c.layers.take

  doAssert drawn(true) == drawn(false)

block manyGroups:
  # As many as a page of 700 KB asks for, of one line each.
  const Count = 100_000
  var source = open([group([item("0 w 10 20 m 15 22 l S")], alpha = 5)])
  let page = pageFile(
    ["/A gs " & "/F Do ".repeat(Count)],
    "<</ExtGState<</A<</ca 0.5>>>>/XObject<</F 8 0 R>>>>",
    [stream("/Subtype/Form/BBox[0 0 100 100]" & Plain, "10 20 m 15 22 l S")],
  )
  source.reader = openPdf(page)
  source.list =
    source.reader.drawList(source.reader.page(source.reader.readPages, 0)).list
  let c = source.paint().canvas
  doAssert c.layers.opened == Count
  doAssert c.layers.laid <= Count * 8 * 8, "each costs its own pixels alone"

block deep:
  # Sixty in one another, each with an area of its own. Every layer is rounded to a byte, and
  # that of a depth counts by the opacities around it: at most 1/2 / (1 - 0.7) in all.
  var
    part = group([first()], alpha = 7)
    parts = @Grounds
  for i in 1 ..< 60:
    let area = item(&"{i} {i} 60 30 re f", [(i mod 10) / 10, 0.5, 0.1], 1 + i mod 10)
    part = group([area, part], alpha = 7)
  parts.add part
  var source = open(parts)
  let (canvas, rgba) = source.paint()
  doAssert canvas.layers.opened == 60
  let off = rgba.distance(composited(parts))
  doAssert off <= 2, $off
  source.checkTiles(rgba, Upright)

block halves:
  # As few bytes for layers as one pixel of each needs, down to none at all.
  proc drawn(width, height: int, limit: int): tuple[c: Canvas, rgba: seq[byte]] =
    var b = initDrawBuilder(box(0, 0, 200, 200))
    for i in 0 ..< 3:
      discard b.beginGroup(alpha = 0.7)
      b.fill([Point(x: float32(i)), Point(x: 150, y: 9), Point(x: 3, y: 160)])
    discard b.beginGroup(blend = bmMultiply)
    b.fill(Page)
    for i in 0 .. 3:
      b.endGroup()
    b.fill(Page, b.addClip(WholePage, ckText, Page))
    let
      list = b.finish()
      view = PictureView(toPixels: IdentityMatrix, width: width, height: height)
    result.c = paintCanvas(list, PageImages(), list.shown([]), view, limit)
    result.rgba = result.c.layers.take

  for (width, height) in [(Size, Size), (150, 1), (1, 150), (31, 17)]:
    let (whole, rgba) = drawn(width, height, NoLimit)
    doAssert whole.layers.opened == 3
    for limit in [12 * width * height, 4 * width * height, 200, 0]:
      let (parted, same) = drawn(width, height, limit)
      doAssert same == rgba, "halves are equal to the whole"
      doAssert parted.skipped == whole.skipped, "an item is counted once"
      doAssert parted.skipped[dkFill] == 2 and parted.skipped[dkGroupBegin] == 1
      doAssert limit == 0 or parted.layers.room <= max(limit, 12), "within the limit"
    doAssert drawn(width, height, 200).c.layers.opened > 3

  doAssert MaxLayerBytes == 256 * 1024 * 1024

block contracts:
  # The loops run without checks, so what does not fit is refused before.
  proc start(): tuple[c: Coverage, layers: Layers] =
    result.c = initCoverage(8, 8, IdentityMatrix)
    result.layers = initLayers(result.c)

  block:
    var (c, layers) = start()
    doAssertRaises AssertionDefect: # The picture lies over nothing.
      layers.lay(c, 1)
  block:
    var (c, layers) = start()
    layers.open(c, PixelBox(left: 2, top: 2, right: 6, bottom: 6))
    doAssertRaises AssertionDefect:
      layers.lay(c, 1, newSeq[byte](15), PixelBox(right: 4, bottom: 4))
    doAssertRaises AssertionDefect:
      discard layers.take
    c.target.touch(PixelBox(left: 2, top: 2, right: 3, bottom: 6))
    doAssertRaises AssertionDefect: # It misses the last two rows.
      layers.lay(c, 1, newSeq[byte](16), PixelBox(right: 4, bottom: 4))
  block:
    var (c, layers) = start()
    layers.open(c, PixelBox(left: 2, top: 2, right: 6, bottom: 6))
    c.target.touch(PixelBox(left: 2, top: 2, right: 6, bottom: 7))
    doAssertRaises AssertionDefect: # A row that the layer does not have.
      layers.lay(c, 1)
  for area in [PixelBox(right: 6, bottom: 6), PixelBox(left: 2, right: 9, bottom: 1)]:
    var (c, layers) = start()
    layers.open(c, PixelBox(left: 2, top: 2, right: 6, bottom: 6))
    c.begin(area) # Beside the layer.
    var pixels = newSeq[byte](4 * 16)
    doAssertRaises AssertionDefect:
      c.paint(false, [0'u8, 0, 0], 1, pixels)
  block:
    var (c, layers) = start()
    layers.open(c, PixelBox(right: 4, bottom: 4))
    layers.open(c, PixelBox(right: 8, bottom: 4)) # Wider than the one below.
    doAssertRaises AssertionDefect:
      layers.lay(c, 1)

# Against the slow compositor

proc at(r: var Rand): string =
  &"{r.rand(100.0):.2f} {r.rand(100.0):.2f}"

proc clip(r: var Rand): string =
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

proc randomParts(r: var Rand, count, depth: int): seq[Part] =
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
          r.randomParts(r.rand(1 .. 3), depth - 1),
          entry = r.sample([Plain, Plain, Isolated]),
        )
    part.alpha = alpha
    part.clip = r.clip
    result.add part

block randomPages:
  var
    r = initRand(11)
    groups, layers = 0
    worst = 0.0
  for i in 1 .. 1000:
    let
      view = if i mod 4 == 0: Turned else: Upright
      parts = r.randomParts(r.rand(1 .. 3), 3) & group(r.randomParts(2, 2), alpha = 6)
    var source = open(parts)
    let (whole, rgba) = source.paint(view)
    doAssert whole.skipped[dkFill] == 0 and whole.skipped[dkGroupBegin] == 0
    groups += source.list.groups.len
    layers += whole.layers.opened
    doAssert source.paint(view, r.rand(40 .. 8000)).rgba == rgba, "halves, page " & $i
    source.checkTiles(rgba, view, 23)
    let off = rgba.distance(composited(parts, view))
    worst = max(worst, off)
    doAssert off <= 2, &"page {i} is {off} off"
  doAssert groups > 1000 and layers > 800
  when defined(measure):
    echo "worst ", worst, ", groups ", groups, ", layers ", layers
