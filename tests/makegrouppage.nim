## Pages of areas, lines, texts, images and transparency groups, for the tests of their
## picture. A page is given as a tree of parts, becomes a file, and is read and painted.
import std/[assertions, importutils, random, strformat, strutils]
import nimPDFio/reader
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

type
  PagePart* = object
    clip*: string ## Operators that clip it.
    alpha*: int ## In tenths.
    blend*: BlendMode
    case isForm*: bool
    of true:
      group*: string ## The `/Group` entry.
      parts*: seq[PagePart]
    of false:
      ops*: string
      ink*: array[3, float64]
      isPath*: bool ## What it covers does not depend on its opacity.

  Source* = object ## A file's page.
    reader*: PdfReader
    list*: DrawList
    notes*: int ## How often something was told, a group unless `open` was given states.

  Sums* = seq[array[4, float64]] ## Premultiplied pixels, whole at 1.

const
  Plain* = "/Group<</S/Transparency>>"
  Isolated* = "/Group<</S/Transparency/I true>>"

func item*(
    ops: string,
    ink = [0.0, 0, 0],
    alpha = 10,
    clip = "",
    isPath = true,
    blend = bmNormal,
): PagePart =
  PagePart(
    isForm: false,
    ops: ops,
    ink: ink,
    alpha: alpha,
    clip: clip,
    isPath: isPath,
    blend: blend,
  )

func group*(
    parts: openArray[PagePart], alpha = 10, clip = "", entry = Plain, blend = bmNormal
): PagePart =
  PagePart(
    isForm: true, group: entry, parts: @parts, alpha: alpha, clip: clip, blend: blend
  )

func isGroup*(part: PagePart): bool =
  part.isForm and part.group in [Plain, Isolated]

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

func content(part: PagePart, forms: var seq[string]): string =
  ## Operators that draw a part, whose forms are numbered from `forms.len` on.
  var start = &"q {part.clip} /A{part.alpha} gs "
  if part.blend != bmNormal:
    start.add &"/{part.blend} gs "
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

proc open*(parts: openArray[PagePart], states = "", pageGroup = ""): Source =
  ## Reads a page of these parts. `states` are more entries of its `/ExtGState`, and
  ## `pageGroup` one of the page itself.
  const Fixed = 5 ## Objects before those of the forms.
  var
    forms: seq[string] = @[]
    page = ""
  for part in parts:
    page.add part.content(forms)
  var resources = "<</Font<</T 8 0 R>>/ExtGState<<"
  for i in 0 .. 10:
    resources.add &"/A{i}<</ca {i / 10}/CA {i / 10}>>"
  for mode in BlendMode:
    resources.add &"/{mode}<</BM/{($mode)[2 .. ^1]}>>"
  resources.add states & ">>/XObject<</Image 10 0 R/Masked 11 0 R"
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

func second*(alpha = 10, blend = bmNormal): PagePart =
  item("40 10 50 80 re f", [0.3, 0.2, 0.9], alpha, blend = blend)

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
    r: var Rand, count, depth: int, modes: openArray[BlendMode] = []
): seq[PagePart] =
  ## Areas, lines, texts, images and groups in one another, half of them with one of `modes`.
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
          r.randomParts(r.rand(1 .. 3), depth - 1, modes),
          entry = r.sample([Plain, Plain, Isolated]),
        )
    part.alpha = alpha
    part.clip = r.clip
    if modes.len > 0 and r.rand(1) == 0:
      part.blend = r.sample(modes)
    result.add part
