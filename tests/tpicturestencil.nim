## Stencil images in the picture of a page: one colour, painted where the samples say. Before
## they were painted each counted in `skipped`, and every block failed.
##
## Each of these was removed or changed alone, and the block named here failed:
## knockout: what a stencil leaves open as no part of its shape
## oddInput: rows told alike by the alpha of a stencil, not by its missing colours
## asAnArea: the colour handed to the painter, and randomScenes: only for a stencil, and its
## product with the opacity rounded as that of an image is
## notPainted, aHandMadePaint: a paint that the list has, and one that is a colour
## held: one channel in the estimate, in the plan and in what a view needs, the rows that the
## file has in the plan and where it is halved, and what is held after a refusal
##
## Stencils packed as fax or JBIG2 data were read and painted already, so their blocks were
## seen to fail by breaking the code:
## packedOnAPage, damaged, packedThumbnail: fax and JBIG2 stencils refused again
## sharedByTwoPages: the held symbol dictionaries never taken for the ones asked for
## packedRefused: the rows of fax data, or of a JBIG2 page, not counted
## packedStop: `load` not asking `stop` between two images
##
## The pixels are held against areas of the same shape, against images of one colour behind a
## soft mask, and against the counts that MuPDF and Poppler gave for the same pages.

import std/[assertions, importutils, math, random, sequtils, strutils]
import nimPDFio/[geometry, layerid, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
from nimPDFio/draw/readimage import bytes, globalsBytes
import nimPDFio/images/ccitt
import nimPDFio/picture/[picture, thumbnail]
import nimPDFio/picture/pageimages {.all.}
import ./[faxencoder, timagejbig2text]
from ./timagejbig2generic import blank, info, region
from ./timagejbig2symbols import Letter, dictionary, segment, usual
from ./fuzz/fdocpages import fileOf
from ./fuzz/freadimage import streamObject

const
  Side = 40 ## Of a page, in points, and of its picture at first.
  Whole = "40 0 0 40 0 0 cm " ## Puts an image on all of the page.
  Mask = "/Subtype/Image/ImageMask true"
  Eight = Mask & "/Width 8/Height 8"
  Corner = "\x00" & "\x0F".repeat(7)
    ## Eight by eight samples that paint the top row and the left half: 36 cells of 25 pixels.
  Upright: Matrix = [1.0, 0, 0, -1, 0, 0] ## One pixel a point, y downwards.
  Page = Box(x0: -1e9, y0: -1e9, x1: 1e9, y1: 1e9)

type Drawn = object ## A page painted in one go.
  rgba: seq[byte]
  skipped: int ## Images.
  images: PageImages

func cells(samples: string): string =
  ## The painted cells of eight by eight samples as an area, in the unit square of an image.
  for row, bits in samples:
    for col in 0 .. 7:
      if (bits.ord shr (7 - col) and 1) == 0:
        result.add $(col / 8) & " " & $((7 - row) / 8) & " .125 .125 re "
  result.add "f"

proc open(
    content: string, objects: openArray[string], limits = PdfLimits()
): (PdfReader, DrawList) =
  ## A page whose content can name the objects from 5 on: `/S`, and `/T`, `/U` and `/V` after.
  const Resources =
    "/XObject<</S 5 0 R/T 6 0 R/U 7 0 R/V 8 0 R>>" &
    "/ExtGState<</Half<</ca .5>>/None<</ca 0>>/Shape<</AIS true>>/Mul<</BM/Multiply>>" &
    "/Light<</SMask<</S/Luminosity/G 6 0 R>>>>/Veil<</SMask<</S/Alpha/G 6 0 R>>>>>>" &
    "/ColorSpace<</Spot[/Separation/Ink/DeviceRGB<</FunctionType 2/Domain[0 1]" &
    "/C0[1 1 1]/C1[1 .5 0]/N 1>>]>>" &
    "/Pattern<</Tile 7 0 R/Shade<</PatternType 2/Shading<</ShadingType 2" &
    "/ColorSpace/DeviceGray/Coords[0 0 40 0]/Function<</FunctionType 2/Domain[0 1]/N 1>>" &
    ">>>>>>/Properties<</Off 9 0 R>>"
  result[0] = openPdf(
    fileOf(
      @[
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1>>",
        "<</Type/Page/Parent 2 0 R/MediaBox[0 0 40 40]/Contents 4 0 R/Resources<<" &
          Resources & ">>>>",
        streamObject("", content),
      ] & @objects
    ),
    limits,
  )
  result[1] = result[0].drawList(result[0].page(result[0].readPages, 0)).list

proc draw(content: string, objects: openArray[string], pixels = Side): Drawn =
  var (r, list) = open(content, objects)
  let
    scale = pixels / Side
    view = PictureView(
      toPixels: [scale, 0, 0, -scale, 0, pixels.float64], width: pixels, height: pixels
    )
  result.images.load(r, list, list.shown([]), view)
  let drawn = list.picture(result.images, list.shown([]), view, 1_000_000)
  result.rgba = drawn.rgba
  result.skipped = drawn.skipped[dkImage]

func painted(d: Drawn): int =
  ## How many pixels are opaque. All others are to be empty.
  for x in 0 ..< d.rgba.len div 4:
    doAssert d.rgba[4 * x + 3] in [0'u8, 255]
    result += d.rgba[4 * x + 3].int div 255

func distance(a, b: openArray[byte]): int =
  doAssert a.len == b.len
  for i in 0 ..< a.len:
    result = max(result, abs(a[i].int - b[i].int))

# Pages that were painted with MuPDF and Poppler

block oddInput:
  # `readImage` says what odd entries mean. Where both viewers agree the count is theirs.
  let bytes = ["\0".repeat(8), "\0\0\0\0\xFF\xFF\xFF\xFF".repeat(7)].join
  for (name, entries, data, want) in [
    ("plain", Eight, Corner, 900),
    ("one bit", Eight & "/BitsPerComponent 1", Corner, 900),
    ("decode as it is", Eight & "/Decode[0 1]", Corner, 900),
    ("more data", Eight, Corner & "\0\0\0", 900),
    ("decode turned", Eight & "/Decode[1 0]", Corner, 700),
    ("three numbers", Eight & "/Decode[1 0 1]", Corner, 700),
    ("almost turned", Eight & "/Decode[.9 0]", Corner, 700),
    ("hardly turned", Eight & "/Decode[.3 1]", Corner, 900),
    ("no array", Eight & "/Decode 1", Corner, 900),
    ("bytes", Eight & "/BitsPerComponent 8", bytes, 1600),
    ("a colour space", Eight & "/ColorSpace/DeviceGray", Corner, 900),
    ("a key", Eight & "/Mask[0 0]", Corner, 900),
    ("a stencil", Eight & "/Mask 6 0 R", Corner, 900),
    ("a soft mask", Eight & "/SMask 7 0 R", Corner, 900),
    ("half of the rows", Eight, Corner[0 .. 3], 500),
    ("two rows and a half", Mask & "/Width 16/Height 8", "\0\0\x0F\x0F\0", 300),
    ("one sample", Mask & "/Width 1/Height 1", "\x7F", 1600),
    ("one that is off", Mask & "/Width 1/Height 1", "\x80", 0),
  ]:
    let drawn = draw(
      Whole & "/S Do",
      [
        streamObject(entries, data),
        streamObject(Eight, "\x55".repeat(8)),
        streamObject(
          "/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8",
          "@",
        ),
      ],
    )
    doAssert drawn.skipped == 0 and 0 in drawn.images, name
    doAssert drawn.painted == want, name & " paints " & $drawn.painted

block asAnArea:
  # The same cells filled as an area give the same bytes: each kind of colour, an opacity, a
  # blend mode, clips, soft masks, quarter turns and mirrors, nearer and farther.
  let
    stencil = streamObject(Eight, Corner)
    light = streamObject(
      "/Subtype/Form/BBox[0 0 40 40]/Group<</S/Transparency/CS/DeviceGray>>",
      ".6 g 0 0 25 40 re f",
    )
  for colour in [
    "0 g ", ".5 g ", "1 0 0 rg ", "1 0 0 0 k ", "/Spot cs 1 scn ",
    ".2 .4 .6 rg /Half gs ",
  ]:
    for state in [
      "", "/Mul gs ", "5 5 20 25 re W n ", "0 0 m 40 0 l 20 40 l h W n ", "/Light gs ",
      "/Veil gs ", "0 0 m 40 0 l 20 40 l h W n /Veil gs /Mul gs ",
    ]:
      for place in [
        Whole, "0 40 -40 0 40 0 cm ", "-40 0 0 40 40 0 cm ", "0 -40 -40 0 40 40 cm ",
        "16 0 0 24 10 5 cm ",
      ]:
        for pixels in [40, 160]:
          let
            before = "1 1 0 rg 0 0 30 40 re f " & colour & state & place
            drawn = draw(before & "/S Do", [stencil, light], pixels)
            area = draw(before & Corner.cells, [stencil, light], pixels)
          doAssert drawn.skipped == 0
          doAssert drawn.rgba.distance(area.rgba) <= 1, before & $pixels
          doAssert drawn.rgba.distance(draw(before, [stencil, light], pixels).rgba) > 50,
            before

block inASoftMask:
  # The content of a mask is a stencil: what it paints shows, by its light and by its alpha.
  for kind in ["/Light", "/Veil"]:
    for mark in [Whole & "/S Do", Whole & Corner.cells]:
      let drawn = draw(
        kind & " gs 1 0 0 rg 0 0 40 40 re f",
        [
          streamObject(Eight, Corner),
          streamObject(
            "/Subtype/Form/BBox[0 0 40 40]/Group<</S/Transparency/CS/DeviceGray>>" &
              "/Resources<</XObject<</S 5 0 R>>>>",
            "1 g " & mark,
          ),
        ],
      )
      doAssert drawn.skipped == 0 and drawn.painted == 900, kind & mark

block notPainted:
  # Each is counted, and `load` does not read what only a pattern fills.
  let objects = [
    streamObject(Eight, Corner),
    streamObject(Eight, ""),
    streamObject(
      "/PatternType 1/PaintType 1/TilingType 1/BBox[0 0 4 4]/XStep 4/YStep 4/Resources<<>>",
      "1 0 0 rg 0 0 2 4 re f",
    ),
    streamObject(Eight.replace("8", "0"), Corner),
    "<</Type/OCG/Name(Off)>>",
  ]
  for pattern in ["/Tile", "/Shade"]:
    let drawn = draw("/Pattern cs " & pattern & " scn " & Whole & "/S Do", objects)
    doAssert drawn.skipped == 1 and drawn.painted == 0, pattern
    doAssert 0 notin drawn.images and drawn.images.refusal(0) == "", pattern
  for (name, refusal) in [("/T", "no whole row of data"), ("/V", "size of 0 x 0")]:
    let drawn = draw(Whole & name & " Do", objects)
    doAssert drawn.skipped == 1 and refusal in drawn.images.refusal(0),
      drawn.images.refusal(0)
  doAssert draw("30 17 -17 30 17 0 cm /S Do", objects).skipped == 1, "at an angle"
  doAssert draw(Whole & "/S Do 40 0 3 40 0 0 cm /S Do", objects).skipped == 1, "skewed"

# Lists made by hand

proc place(
    b: var DrawBuilder,
    source: DrawImage,
    m: Matrix,
    rgb: array[3, byte],
    clip = WholePage,
    alpha = 1.0,
    blend = bmNormal,
    paint = Paint(),
) =
  ## An image, or a stencil in a colour.
  let
    xs = [m[4], m[4] + m[0], m[4] + m[2], m[4] + m[0] + m[2]]
    ys = [m[5], m[5] + m[1], m[5] + m[3], m[5] + m[1] + m[3]]
    box = Box(
      x0: xs.min.float32, y0: ys.min.float32, x1: xs.max.float32, y1: ys.max.float32
    )
  b.addItem(
    DrawItem(
      kind: dkImage,
      box: box.grown(0.01),
      alpha: alpha.float32,
      blend: blend,
      clip: clip,
      paint:
        if source.isStencil:
          b.addPaint(Paint(kind: paint.kind, rgb: rgb))
        else:
          -1,
      data: b.addImage(ImagePlace(image: b.addSource(source), m: m)),
    )
  )

func stencil(width, height: int, number = 2): DrawImage =
  DrawImage(
    id: PdfRef(num: number.int32),
    width: width.int32,
    height: height.int32,
    isStencil: true,
  )

func view(width, height: int, toPixels = Upright): PictureView =
  PictureView(toPixels: toPixels, width: width, height: height)

func packed(painted: openArray[bool], width: int): string =
  ## The samples of a stencil, 0 where it is painted, each row from a byte of its own on.
  for y in 0 ..< painted.len div width:
    for first in countup(0, width - 1, 8):
      var bits = 0
      for x in first ..< min(first + 8, width):
        if not painted[y * width + x]:
          bits = bits or 128 shr (x - first)
      result.add char(bits)

proc draw(list: DrawList, file: string, view: PictureView): Picture =
  var
    r = openPdf(file)
    images: PageImages
  images.load(r, list, list.shown([]), view)
  result = list.picture(images, list.shown([]), view, 1_000_000)
  doAssert result.skipped[dkImage] == 0

const Ways: array[8, array[4, float64]] = [
  # As it is, mirrored, upside down, half a turn, and the same after a quarter turn.
  [1.0, 0, 0, 1],
  [-1.0, 0, 0, 1],
  [1.0, 0, 0, -1],
  [-1.0, 0, 0, -1],
  [0.0, 1, 1, 0],
  [0.0, -1, 1, 0],
  [0.0, 1, -1, 0],
  [0.0, -1, -1, 0],
]

proc somewhere(random: var Rand): Matrix =
  ## Upright or turned by quarters, from a tenth of a pixel to 50 wide, around a view of 30
  ## by 22.
  let
    way = Ways[random.rand(7)]
    wide = exp(random.rand(-2.0 .. 4.0))
    high = exp(random.rand(-2.0 .. 4.0))
    x = random.rand(3.0 .. 26.0)
    y = random.rand(-20.0 .. -2.0)
  [
    way[0] * wide,
    way[1] * high,
    way[2] * wide,
    way[3] * high,
    x - (way[0] + way[2]) * wide / 2,
    y - (way[1] + way[3]) * high / 2,
  ]

block sideBySide:
  # Two stencils meet between two pixels, or miss each other by the rounding of a file's
  # numbers: no pixel is left out, and with an opacity none is painted twice.
  var random = initRand(9)
  let file = fileOf(["<</Type/Catalog>>", streamObject("", "\0".repeat(3))])
  for i in 0 ..< 400:
    let
      joint = 20 + random.rand(1.0)
      isAcross = i mod 2 == 0
      opacity = [1.0, 0.5][i div 2 mod 2]
    var b = initDrawBuilder(Page)
    for (low, high) in [(-3.0, joint), (joint, 43.0)]:
      let m: Matrix =
        if isAcross:
          [high - low, 0, 0, 50, low, -45]
        else:
          [50.0, 0, 0, high - low, -5, -high]
      b.place(stencil(8, 3), m, [0'u8, 0, 0], alpha = opacity)
    let drawn = b.finish().draw(file, view(40, 40))
    for x in 0 ..< 40 * 40:
      doAssert drawn.rgba[4 * x + 3] == [255'u8, 128][i div 2 mod 2], $joint

block asABox:
  # Programs draw boxes and rules with a stencil of one sample. It has hard edges, by the
  # pixels whose centre it covers, and is never too thin to show.
  let file = fileOf(["<</Type/Catalog>>", streamObject("", "\0")])
  for (x, y, wide, high, want) in [
    (5.0, 5.0, 20.0, 10.0, 200),
    (5.4, 5.4, 20.0, 10.0, 200),
    (5.6, 5.2, 20.0, 10.6, 220),
    (5.3, 5.0, 0.1, 10.0, 10),
    (5.0, 5.9, 20.0, 0.02, 20),
    (5.0, 5.0, 0.01, 0.01, 1),
  ]:
    var b = initDrawBuilder(Page)
    b.place(stencil(1, 1), [wide, 0, 0, high, x, -y - high], [9'u8, 8, 7])
    let drawn = b.finish().draw(file, view(40, 40))
    var count = 0
    for at in 0 ..< 40 * 40:
      let pixel = drawn.rgba[4 * at ..< 4 * at + 4]
      if pixel[3] > 0:
        inc count
        doAssert pixel == @[9'u8, 8, 7, 255]
        doAssert at mod 40 >= 5 and at div 40 >= 5
    doAssert count == want, $(x, y, wide, high, count)

block aHandMadePaint:
  # A stencil is painted in the one colour of its item, or counted: never in that of another.
  let file = fileOf(["<</Type/Catalog>>", streamObject("", "\0")])
  for (paint, want) in [(0'i32, 0), (1, 1), (2, 1), (-1, 1), (int32.high, 1)]:
    var b = initDrawBuilder(Page)
    b.place(stencil(1, 1), [40.0, 0, 0, 40, 0, -40], [9'u8, 8, 7])
    discard b.addPaint(Paint(kind: pkTiling))
    var list = b.finish()
    privateAccess(DrawList)
    list.items[0].paint = paint
    var
      r = openPdf(file)
      images: PageImages
    images.load(r, list, list.shown([]), view(40, 40))
    doAssert list.picture(images, list.shown([]), view(40, 40), 1600).skipped[dkImage] ==
      want, $paint
    doAssert (0 in images) == (want == 0)

block randomScenes:
  # 3,000 scenes of one to three stencils: byte for byte the picture of a single pixel of
  # that colour behind a soft mask with the same samples, and each tile a part of the whole.
  const
    Width = 30
    Height = 22
    Pixel = "/Width 1/Height 1/ColorSpace/DeviceRGB/BitsPerComponent 8"
    Soft = "/ColorSpace/DeviceGray/BitsPerComponent 8"
  var
    random = initRand(52)
    shown = 0
  for i in 0 ..< 3000:
    let view = view(Width, Height, [1.0, 0, 0, -1, random.rand(3.0), random.rand(3.0)])
    var
      b, other = initDrawBuilder(Page)
      stencils, images = @["<</Type/Catalog>>"]
      clips: array[2, ClipId]
    if random.rand(1) == 0:
      let box = Box(x0: 4.3, y0: -20.2, x1: 4.3 + random.rand(25.0), y1: -2.6)
      clips = [b.addClip(WholePage, ckRect, box), other.addClip(WholePage, ckRect, box)]
    for k in 0 .. random.rand(2):
      let
        width = 1 + random.rand(40)
        height = 1 + random.rand(40)
        painted = newSeqWith(width * height, random.rand(1) == 0)
        rgb = [byte(random.rand(255)), byte(random.rand(255)), byte(random.rand(255))]
        m = random.somewhere
        alpha = [1.0, 1.0, random.rand(1.0)][random.rand(2)]
        blend = [bmNormal, bmMultiply, bmHue][random.rand(2)]
      b.place(stencil(width, height, 2 + k), m, rgb, clips[0], alpha, blend)
      stencils.add streamObject("", painted.packed(width))
      let image = DrawImage(id: PdfRef(num: int32(2 + 2 * k)), width: 1, height: 1)
      other.place(image, m, rgb, clips[1], alpha, blend)
      images.add streamObject(
        Pixel & "/SMask " & $(3 + 2 * k) & " 0 R", rgb.mapIt(char(it)).join
      )
      images.add streamObject(
        "/Width " & $width & "/Height " & $height & Soft,
        painted.mapIt(char(255 * ord(it))).join,
      )
    var
      r = openPdf(fileOf(stencils))
      held: PageImages
    let list = b.finish()
    held.load(r, list, list.shown([]), view)
    let whole = list.picture(held, list.shown([]), view, 1000)
    doAssert whole.skipped[dkImage] == 0
    doAssert whole == other.finish().draw(fileOf(images), view), "scene " & $i
    shown += ord(whole.rgba.anyIt(it > 0))
    for top in countup(0, Height - 1, 9):
      for left in countup(0, Width - 1, 13):
        var tile = view
        tile.width = min(13, Width - left)
        tile.height = min(9, Height - top)
        tile.toPixels[4] -= left.float64
        tile.toPixels[5] -= top.float64
        let part = list.picture(held, list.shown([]), tile, 1000).rgba
        for y in 0 ..< tile.height:
          let
            row = 4 * y * tile.width
            first = 4 * ((top + y) * Width + left)
          doAssert part[row ..< row + 4 * tile.width] ==
            whole.rgba[first ..< first + 4 * tile.width], "tile of scene " & $i
  doAssert shown > 2500, $shown

block bigScan:
  # A sheet at 600 dots an inch on a small picture: a stroke thinner than a pixel is as dark
  # as the part of the pixels that it covers, not gone and not black.
  const
    Width = 5000
    Height = 7000
    Strokes = [(500, 1), (1300, 2), (2100, 4), (2900, 8), (3700, 16)]
  var painted = newSeq[bool](Width)
  for (first, wide) in Strokes:
    for x in first ..< first + wide:
      painted[x] = true
  var
    b = initDrawBuilder(Page)
    r = openPdf(
      fileOf(
        ["<</Type/Catalog>>", streamObject("", painted.packed(Width).repeat(Height))]
      )
    )
    images: PageImages
  b.place(stencil(Width, Height), [595.0, 0, 0, 833, 0, -833], [0'u8, 0, 0])
  let
    list = b.finish()
    view = view(595, 833)
  images.load(r, list, list.shown([]), view)
  doAssert images[0].alpha.halvings == 2 and images[0].alpha.bytes.len == 1250 * 1750
  let drawn = list.picture(images, list.shown([]), view, 1_000_000)
  for y in [0, 400, 832]:
    for (first, wide) in Strokes:
      let middle = first * 595 div Width
      var ink = 0.0
      for x in middle - 3 .. middle + 5:
        ink += drawn.rgba[4 * (y * 595 + x) + 3].float64 / 255
      doAssert abs(ink - wide * 595 / Width) < 0.02, $wide & " samples: " & $ink

# In a group that knocks out

block knockout:
  # A stencil takes away what the group held where it is painted, and nothing elsewhere: as
  # an area of its cells does, with an opacity and with /AIS too.
  func group(content, entries: string): string =
    streamObject(
      "/Subtype/Form/BBox[0 0 40 40]/Group<</S/Transparency" & entries & ">>" &
        "/Resources<</XObject<</S 5 0 R>>/ExtGState<</Half<</ca .5>>/None<</ca 0>>" &
        "/Shape<</AIS true>>/Mul<</BM/Multiply>>/Veil<</SMask<</S/Alpha/G 7 0 R>>>>>>>>",
      content,
    )

  let
    stencil = streamObject(Eight, Corner)
    veil = group("/Half gs 0 0 25 40 re f", "")
    ground = "1 0 0 rg 0 0 40 40 re f /T Do"
  for entries in ["/K true", "/K true/I true", "/I true", ""]:
    for alpha in ["", "/Half gs ", "/None gs "]:
      for flag in ["", "/Shape gs "]:
        for state in ["", "/Mul gs ", "/Veil gs ", "0 0 m 40 0 l 20 40 l h W n "]:
          let before =
            "0 0 1 rg 0 0 40 30 re f 0 1 0 rg " & alpha & flag & state & Whole
          let
            drawn = draw(ground, [stencil, group(before & "/S Do", entries), veil])
            area = draw(ground, [stencil, group(before & Corner.cells, entries), veil])
          doAssert drawn.skipped == 0
          doAssert drawn.rgba.distance(area.rgba) <= 1, entries & " " & before
  # Half of the samples under a pixel: the stencil is there by half, and at half opacity.
  let fine = streamObject(Mask & "/Width 160/Height 160", "\xAA".repeat(20 * 160))
  for (flag, want) in [("", @[64, 64, 128]), ("/Shape gs ", @[0, 64, 191])]:
    let
      form = group(
        "0 0 1 rg 0 0 40 40 re f 0 1 0 rg /Half gs " & flag & Whole & "/S Do", "/K true"
      )
      rgba = draw(ground, [fine, form]).rgba
    for i in 0 .. 2:
      doAssert abs(rgba[i].int - want[i]) <= 2, flag & $rgba[0 .. 2]

# What is held

proc passingFor(file: string, r: PdfReader): PdfReader =
  ## A reader of another file that `load` takes for `r`: what it shows of a stencil that
  ## this file lacks was held, not read.
  privateAccess(PdfReader)
  result = openPdf(file)
  result.opening = r.opening

block held:
  # A stencil counts with its one channel, and with the rows that its file has: here 50 of
  # 120, so 200 * 50 bytes at the finest. Beside it lies another one, out of sight.
  var random = initRand(3)
  let
    painted = newSeqWith(200 * 50, random.rand(1) == 0)
    file = fileOf(
      [
        "<</Type/Catalog>>",
        streamObject("", painted.packed(200)),
        streamObject("", painted.packed(200)),
      ]
    )
    near = view(200, 120)
    beside = view(200, 120, [1.0, 0, 0, -1, -300, 0])
    middle = view(40, 24, [0.2, 0, 0, -0.2, 0, 0])
    far = view(10, 6, [0.05, 0, 0, -0.05, 0, 0])
  var b = initDrawBuilder(Page)
  for i in 0 .. 1:
    b.place(
      stencil(200, 120, 2 + i), [200.0, 0, 0, 120, 300 * i.float64, -120], [0'u8, 0, 0]
    )
  let list = b.finish()
  var
    r = openPdf(file)
    other = fileOf(["<</Type/Catalog>>"]).passingFor(r) # Has nothing to read.

  proc fresh(view: PictureView, limit = 1_000_000): PageImages =
    result.load(r, list, list.shown([]), view, limit)

  func bytes(images: PageImages): int =
    images[0].alpha.bytes.len + images[0].colour.bytes.len

  block limits:
    privateAccess(ImageView)
    doAssert estimatedBytes(
      stencil(200, 120), ImageView(sides: PictureSides(across: 200, down: 120))
    ) == 200 * 120
    let whole = near.fresh(200 * 50)
    doAssert whole.bytes == 200 * 50 and not whole.isCoarser(0)
    let coarse = near.fresh(200 * 50 - 1)
    doAssert coarse.bytes == 100 * 25 and coarse.isCoarser(0)

  block halvedWhereItIsHeld:
    for (view, halvings) in [(middle, 1), (far, 3)]:
      var images = near.fresh
      images.load(other, list, list.shown([]), view)
      doAssert images.refusal(0) == "", "a farther view reads nothing"
      doAssert images[0] == view.fresh[0] and images[0].alpha.halvings == halvings
    var images = near.fresh
    images.load(other, list, list.shown([]), near, 200 * 50 - 1)
    doAssert images.refusal(0) == "" and images[0] == near.fresh(200 * 50 - 1)[0]

  block finerRefused:
    var images = middle.fresh
    images.load(other, list, list.shown([]), near)
    doAssert images.refusal(0) != "" and images[0] == middle.fresh[0]
    images.load(r, list, list.shown([]), far)
    doAssert images[0] == far.fresh[0], "still halved for a farther view"
    images.load(r, list, list.shown([]), near)
    doAssert images[0] == middle.fresh[0], "as fine as it was held, and no finer"

  block awayAndBack:
    for limit in [100 * 25, 200 * 50]:
      var images = near.fresh(limit)
      images.load(r, list, list.shown([]), beside, limit)
      doAssert 0 notin images and 1 in images, "one of the two fits"
      images.load(other, list, list.shown([]), beside, limit)
      doAssert images.refusal(1) == ""
      images.load(r, list, list.shown([]), near, limit)
      doAssert images[0] == near.fresh(limit)[0] and images.bytes == limit

  block besideAHugeClaim:
    # What the dictionary of another image claims costs a stencil that is held no detail.
    var b = initDrawBuilder(Page)
    for source in [stencil(200, 120), stencil(60_000, 60_000, 9)]:
      b.place(source, [200.0, 0, 0, 120, 0, -120], [0'u8, 0, 0])
    let two = b.finish()
    var images = near.fresh(200 * 50)
    images.load(other, two, two.shown([]), near, 200 * 50)
    doAssert images.refusal(0) == "" and images[0] == near.fresh[0]
    doAssert images.refusal(1) != ""

# Packed as fax or JBIG2 data

const
  Scan = 320
    ## Pixels a side, so that pictures of 320 to 40 show it whole and in eighths.
  ScanMask = Mask & "/Width 320/Height 320"
  Fax = ScanMask & "/Filter/CCITTFaxDecode/DecodeParms<</K -1/Columns 320>>"
  Jbig2 = ScanMask & "/Filter/JBIG2Decode"

func spot(x, y: int): bool =
  (x * x + 3 * y * y) mod 9700 < 4000 or (x + 2 * y) mod 230 < 50

func plainData(rows: int): string =
  ## The samples of the first `rows` of the scan, as a stencil without a filter has them.
  var painted: seq[bool] = @[]
  for y in 0 ..< rows:
    for x in 0 ..< Scan:
      painted.add spot(x, y)
  painted.packed(Scan)

proc faxData(): string =
  var rows: seq[string] = @[]
  for y in 0 ..< Scan:
    var row = '0'.repeat(Scan)
    for x in 0 ..< Scan:
      if spot(x, y):
        row[x] = '1'
    rows.add row
  for value in rows.encode(CcittParams(k: -1, columns: Scan)).toBytes:
    result.add char(value)

proc jbig2Data(): string =
  var pixels = blank(Scan, Scan, 0)
  for y in 0 ..< Scan:
    for x in 0 ..< Scan:
      pixels[y][x] = ord(spot(x, y))
  info(Scan, Scan) & segment(38, 2, pixels.region(usual(0)))

let packings = [(Fax, faxData()), (Jbig2, jbig2Data())]

block packedOnAPage:
  # The same bytes as the plain stencil, held as halved as it is, at each size of the scan.
  for pixels in [320, 160, 80, 40]:
    let
      content = "1 0 0 rg " & Whole & "/S Do"
      plain = draw(content, [streamObject(ScanMask, plainData(Scan))], pixels)
    for (entries, data) in packings:
      let drawn = draw(content, [streamObject(entries, data)], pixels)
      doAssert drawn.skipped == 0 and 0 in drawn.images, entries
      doAssert drawn.images[0] == plain.images[0], entries & $pixels
      doAssert drawn.rgba == plain.rgba, entries & $pixels
  let small =
    draw(Whole & "/S Do", [streamObject(Fax, packings[0][1])], 40).images[0].alpha
  doAssert small.halvings == 2 and small.bytes.len == 80 * 80

block damaged:
  # The rows that can be read are painted, the others are not, and the image tells of it.
  for (entries, data, cut, faults) in [
    (Fax, packings[0][1], packings[0][1].len div 2, {ifSamples}),
    (Jbig2, packings[1][1], packings[1][1].len div 2, {ifSamples, ifUncertain}),
  ]:
    for pixels in [320, 80]:
      let drawn =
        draw(Whole & "/S Do", [streamObject(entries, data[0 ..< cut])], pixels)
      doAssert drawn.skipped == 0, drawn.images.refusal(0)
      let rows = drawn.images[0].rows
      doAssert rows in 40 ..< Scan and drawn.images[0].faults == faults,
        $rows & $drawn.images[0].faults
      let plain =
        draw(Whole & "/S Do", [streamObject(ScanMask, plainData(rows))], pixels)
      doAssert drawn.rgba == plain.rgba, entries & $pixels

block packedRefused:
  for (entries, data) in packings:
    var (r, list) = open(
      Whole & "/S Do",
      [streamObject(entries, data)],
      PdfLimits(maxImageBytes: Scan * Scan div 8 - 1),
    )
    var images: PageImages
    let view = view(40, 40, [1.0, 0, 0, -1, 0, 40])
    images.load(r, list, list.shown([]), view)
    doAssert "maxImageBytes" in images.refusal(0), images.refusal(0)
    let drawn = list.picture(images, list.shown([]), view, 1_000_000)
    doAssert drawn.skipped[dkImage] == 1 and drawn.rgba.allIt(it == 0), entries

block packedStop:
  # Asked to stop between two stencils, `load` keeps the first.
  for (entries, data) in packings:
    let stencil = streamObject(entries, data)
    var (r, list) = open(Whole & "/S Do /T Do", [stencil, stencil])
    let view = view(40, 40, [1.0, 0, 0, -1, 0, 40])
    var held: set[0 .. 2] = {}
    for calls in 1 .. 20:
      var
        images: PageImages
        left = calls
      let stop: PdfStop = proc(): bool {.gcsafe, raises: [].} =
        dec left
        left <= 0
      try:
        images.load(r, list, list.shown([]), view, stop = stop)
      except PdfStoppedError:
        held.incl ord(0 in images) + ord(1 in images)
    doAssert held == {0, 1, 2}, entries & $held

block sharedByTwoPages:
  # One `PageImages` for two pages decodes their symbol dictionaries once.
  const
    Width = 64
    Height = 40
  let
    letter = Letter(width: 32, height: 20, pixels: blank(32, 20, 1))
    layout = Layout(corner: 1)
    scan =
      info(Width, Height) &
      segment(
        6,
        2,
        layout.textHeader(Width, Height, 1) & layout.encodeText([letter], [(0, 0, 0)]),
        @[1],
      )
    stencil = streamObject(
      Mask & "/Width 64/Height 40/Filter/JBIG2Decode/DecodeParms<</JBIG2Globals 8 0 R>>",
      scan,
    )
    page =
      "<</Type/Page/Parent 2 0 R/MediaBox[0 0 64 40]/Contents 7 0 R" &
      "/Resources<</XObject<</S "
    file = fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2>>",
        page & "5 0 R>>>>>>",
        page & "6 0 R>>>>>>",
        stencil,
        stencil,
        streamObject("", "1 0 0 rg 64 0 0 40 0 0 cm /S Do"),
        streamObject("", dictionary(1, [letter])),
      ]
    )
    view = view(64, 40, [1.0, 0, 0, -1, 0, 40])
  var
    r = openPdf(file)
    images: PageImages
  privateAccess(PageImages)
  let pages = r.readPages
  for i in 0 .. 1:
    let
      list = r.drawList(r.page(pages, i)).list
      before = images.count.bytes
    images.load(r, list, list.shown([]), view)
    let drawn = list.picture(images, list.shown([]), view, 1_000_000)
    for y in 0 ..< Height:
      for x in 0 ..< Width:
        let at = 4 * (y * Width + x)
        let want =
          if x < 32 and y < 20:
            @[255'u8, 0, 0, 255]
          else:
            @[0'u8, 0, 0, 0]
        doAssert drawn.rgba[at .. at + 3] == want, $(i, x, y)
    # The rows, and one byte for every 8 pixels decoded and pasted.
    let own = Height * Width div 8 + (Width * Height + 32 * 20) div 8
    let shared = images.count.globalsBytes + 32 * 20 div 8
    doAssert images.count.bytes - before == (if i == 0: own + shared else: own),
      $(i, images.count.bytes - before)

block packedThumbnail:
  for (entries, data) in packings:
    var (r, _) = open("1 0 0 rg " & Whole & "/S Do", [streamObject(entries, data)])
    var (plain, _) =
      open("1 0 0 rg " & Whole & "/S Do", [streamObject(ScanMask, plainData(Scan))])
    let small = r.thumbnail(r.page(r.readPages, 0), 40)
    doAssert small.missing == 0, entries
    doAssert small == plain.thumbnail(plain.page(plain.readPages, 0), 40), entries
