## Before image XObjects were listed, onlyImage found no item and a dfImage note.
## Removing source reuse failed repeated. Removing /OC presence and conjunction
## failed onlyImage and layersAndClip. Removing the type and range checks failed
## onlyImage, sizes, oversized and otherObjects. Removing the matrix check failed
## badTransforms. Removing either stencil paint condition failed onlyImage or
## flagsAndPaint. Bypassing the resource and item limits failed resourceBudget and
## itemLimit. Suppressing unknown-object or inline-image notes failed otherObjects.
## Removing any one min or max of the image bounds failed turned.

import std/[assertions, strformat, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]
import nimPDFio/picture/picture
import ./fuzz/fdrawpage

const
  Names = "<</XObject<</Im0 8 0 R>>>>"
  DoImage = "/Im0 Do"
  Size = "/Width 3/Height 5"
  Placed = "q 100 0 0 50 10 20 cm /Im0 Do Q"

func stream(entries: string, data = ""): string =
  &"<<{entries}/Length {data.len}>>stream\n{data}\nendstream"

func image(entries = Size): string =
  stream("/Subtype/Image" & entries)

proc draw(
    content: string, objects: openArray[string], resources = Names, limits = PdfLimits()
): PageDrawing =
  var r = openPdf(pageFile([content], resources, objects), limits)
  result = r.drawList(r.page(r.readPages, 0))

block onlyImage:
  let d = draw(Placed, [image()])
  doAssert d.list.items.len == 1, "Do placed no image"
  let item = d.list.items[0]
  doAssert item.kind == dkImage and d.notes.len == 0
  doAssert d.list.sources == @[DrawImage(id: PdfRef(num: 8), width: 3, height: 5)]
  doAssert d.list.images[item.data] == ImagePlace(
    image: 0, m: [100.0, 0, 0, 50, 10, 20]
  )
  doAssert item.box == Box(x0: 10, y0: 20, x1: 100, y1: 70)
  doAssert item.paint == -1 and d.list.paints.len == 0, "ordinary image used fill paint"
  let view = PictureView(width: 100, height: 100, toPixels: IdentityMatrix)
  doAssert picture(d.list, d.list.shown([]), view, 10000).skipped[dkImage] == 1

block turned:
  for (transform, wanted) in [
    ([0.0, 30, -20, 0, 40, 25], Box(x0: 20, y0: 25, x1: 40, y1: 55)),
    ([0.0, -30, 20, 0, 40, 60], Box(x0: 40, y0: 30, x1: 60, y1: 60)),
    ([-30.0, 0, 0, -20, 95, 60], Box(x0: 65, y0: 40, x1: 95, y1: 60)),
    ([20.0, 5, 10, 20, 5, 60], Box(x0: 5, y0: 60, x1: 35, y1: 85)),
  ]:
    let d = draw(transform.join(" ") & " cm /Im0 Do", [image()])
    let item = d.list.items[0]
    let m = d.list.images[item.data].m
    doAssert m == transform
    doAssert item.box ==
      box([m.apply(0, 0), m.apply(1, 0), m.apply(0, 1), m.apply(1, 1)])
    doAssert item.box == wanted, "wrong bounds for " & $transform

block repeated:
  let d = draw(
    (DoImage & " ").repeat(999) & "/Alias Do",
    [image(), "8 0 R"],
    "<</XObject<</Im0 8 0 R/Alias 9 0 R>>>>",
  )
  doAssert d.list.items.len == 1000 and d.list.images.len == 1000
  doAssert d.list.sources.len == 1, "the same reference took more than one source"
  for i, item in d.list.items:
    doAssert item.data == i and d.list.images[item.data].image == 0

block inForm:
  const Resources = "<</XObject<</Im0 8 0 R/F 10 0 R>>>>"
  for (formResources, id) in [("", 8), ("/Resources<</XObject<</Im0 9 0 R>>>>", 9)]:
    let form =
      stream("/Subtype/Form/BBox[0 0 1 1]/Matrix[4 0 0 2 1 3]" & formResources, DoImage)
    let d = draw(
      "/F Do q 2 0 0 2 15 20 cm /F Do Q /Im0 Do",
      [image(), image("/Width 7/Height 9"), form],
      Resources,
    )
    doAssert d.list.images.len == 3
    doAssert d.list.sources.len == (if id == 8: 1 else: 2)
    doAssert d.list.sources[0].id.num == id
    doAssert d.list.sources[d.list.images[2].image].id.num == 8
    doAssert d.list.images[0] == ImagePlace(image: 0, m: [4.0, 0, 0, 2, 1, 3])
    doAssert d.list.images[1] == ImagePlace(image: 0, m: [8.0, 0, 0, 4, 17, 26])
    doAssert d.list.images[2].m == IdentityMatrix
    doAssert d.list.items[1].box == Box(x0: 17, y0: 26, x1: 25, y1: 30)
    doAssert d.notes.len == 0

block layersAndClip:
  const
    Resources =
      "<</XObject<</Im0 8 0 R/Plain 12 0 R>>/Properties<</A 9 0 R>>" &
      "/ExtGState<</Half 11 0 R>>>>"
    Catalog = "/OCProperties<</OCGs[9 0 R 10 0 R]/D<</OFF[9 0 R 10 0 R]>>>>"
    Content =
      "q /Half gs 15 25 25 25 re W n 60 0 0 40 10 20 cm " &
      "/OC /A BDC /Im0 Do /Plain Do EMC /Im0 Do Q /Plain Do"
  var r = openPdf(
    pageFile(
      [Content],
      Resources,
      [
        image(Size & "/OC 10 0 R"),
        "<</Type/OCG/Name(a)>>",
        "<</Type/OCG/Name(b)>>",
        "<</ca .5/CA .25>>",
        image(),
      ],
      Catalog,
    )
  )
  let layers = r.layers
  let d = r.drawList(r.page(r.readPages, 0), layers)
  doAssert d.list.items.len == 4 and d.notes.len == 0
  let item = d.list.items[0]
  for (states, wanted) in [
    (layers.states, @[false, false, false, true]),
    (@[false, true], @[false, false, true, true]),
    (@[true, false], @[false, true, false, true]),
    (@[true, true], @[true, true, true, true]),
  ]:
    let shown = d.list.shown(states)
    for i, entry in d.list.items:
      doAssert shown[entry.vis.int] == wanted[i], "image lost a visibility rule"
  doAssert item.alpha == 0.5 and d.list.items[3].alpha == 1
  doAssert item.clip != WholePage and d.list.items[3].clip == WholePage
  doAssert item.box == Box(x0: 15, y0: 25, x1: 40, y1: 50)

block sizes:
  for (entries, width, height) in [
    ("", 0'i32, 0'i32),
    ("/Width 0/Height -1", 0'i32, 0'i32),
    ("/Width -2/Height 0", 0'i32, 0'i32),
    ("/Width 2.0/Height 2.5", 0'i32, 0'i32),
    ("/Width /odd/Height true", 0'i32, 0'i32),
    ("/Width 2147483647", int32.high, 0'i32),
    ("/Height 2147483647", 0'i32, int32.high),
  ]:
    let d = draw(DoImage, [image(entries)])
    doAssert d.list.items.len == 1 and d.notes.len == 0, entries
    doAssert d.list.sources[0].width == width and d.list.sources[0].height == height,
      "wrong fallback size for " & entries

block oversized:
  for entries in ["/Width 2147483648/Height 1", "/Width 1/Height 1099511627776"]:
    let d = draw(DoImage, [image(entries)])
    doAssert d.list.items.len == 0 and d.list.sources.len == 0,
      "oversized image was listed"
    doAssert d.notes == @[DrawNote(feature: dfImage, count: 1)],
      "oversized image was not told"

block flagsAndPaint:
  let d = draw(
    "1 0 0 rg /Im0 Do /Pattern cs /P scn /Im0 Do /Odd Do",
    [
      image(Size & "/ImageMask true/Interpolate true"),
      image(Size & "/ImageMask 1/Interpolate /True"),
    ],
    "<</XObject<</Im0 8 0 R/Odd 9 0 R>>>>",
  )
  doAssert d.list.items.len == 3 and d.notes.len == 0
  doAssert d.list.sources[0].isStencil and d.list.sources[0].isSmooth
  doAssert not d.list.sources[1].isStencil and not d.list.sources[1].isSmooth,
    "a non-boolean flag was used"
  doAssert d.list.paints[d.list.items[0].paint].rgb == [255'u8, 0, 0]
  doAssert d.list.items[1].paint == -1, "a pattern used the stencil's plain paint"

block badTransforms:
  let huge = '9'.repeat(170)
  let scale = &"{huge} 0 0 {huge} 0 0 cm "
  for transform in ["1 2 2 4 1 1 cm ", scale & scale]:
    let d = draw(transform & DoImage, [image()])
    doAssert d.list.items.len == 0 and d.list.sources.len == 0,
      "unusable matrix placed an image"
    doAssert d.notes.len == 0, "unusable matrix was told as missing"
  let d = draw(scale & DoImage, [image()])
  doAssert d.list.items[0].box == Box(x0: 0, y0: 0, x1: 100, y1: 100)

block otherObjects:
  let d = draw(
    "/Missing Do /NonImage Do /Wrong Do BI ID x EI",
    [stream("/Subtype/PS"), "<</Subtype/Image>>"],
    "<</XObject<</Missing 100 0 R/NonImage 8 0 R/Wrong 9 0 R>>>>",
  )
  doAssert d.list.items.len == 0 and d.list.sources.len == 0
  doAssert d.notes ==
    @[DrawNote(feature: dfImage, count: 1), DrawNote(feature: dfDamage, count: 3)]

block dictionaryOnly:
  let d = draw(
    DoImage,
    [
      stream(
        "/Subtype/Image/Width 9 0 R/Height 5/ImageMask 10 0 R/Interpolate 10 0 R" &
          "/Filter/Unrecognized/Mask 11 0 R/SMask 11 0 R/Decode 11 0 R/ColorSpace 11 0 R",
        "encoded",
      ), "3", "true", "12 0 R", "null",
    ],
    limits = PdfLimits(maxReferenceHops: 1),
  )
  doAssert d.notes.len == 0 and d.list.images.len == 1, "drawing needed image data"
  doAssert d.list.sources[0] ==
    DrawImage(id: PdfRef(num: 8), width: 3, height: 5, isStencil: true, isSmooth: true)

block resourceBudget:
  discard draw("/Im0 Do /Im0 Do", [image()], limits = PdfLimits(maxResourceValues: 7))
  limited("maxResourceValues"):
    discard draw(DoImage, [image()], limits = PdfLimits(maxResourceValues: 6))

block itemLimit:
  limited("maxPoolLen"):
    discard draw(
      "0 0 m 20 20 l S /Im0 Do /Im0 Do", [image()], limits = PdfLimits(maxPoolLen: 2)
    )
