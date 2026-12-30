## A thumbnail is held against pictures of the same page with a view typed in by hand.
##
## Each of these was seen to fail:
## - With the sides of a turned page not exchanged, `turned` got 40 by 20 pixels for 40 by
##   80. With `userUnit` left out of the scale, `userUnitTwo` got a picture with the page
##   twice as large.
## - Without the least height of 1, `veryWide` got no row at all.
## - Without the check of `maxPixels` at the start, `veryLong` got a `PdfValueError` after
##   `stop` had been asked.
## - Without the translation, `pageBeyondNumbers` let a `ValueError` out.
## - With the states of the layers all on, `hiddenLayer` painted the hidden square.
## - With `stop` kept from `drawList`, `load` or `picture`, `stopped` counted fewer
##   questions than the three ask.
## - With the colours not laid on paper, `onWhite` got the bytes of `picture`.
## - Each count left out of `countMissing` failed its row in `missing` or `kindsLeftOut`,
##   and so did each other note put into it, `dfStandIn` in `fontsNotInTheFile`. A sum for
##   the text counted `(abc)` as 4.
## - With `dfAnnotation` told beside `dfContent`, `missing` counted 2 for a look that
##   cannot be unpacked.
## - With `fonts` kept from `drawList`, `fontsNotInTheFile` lacked 2 letters, not 0.

import std/[assertions, math, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/picture/picture
import nimPDFio/picture/thumbnail {.all.}
import nimPDFio/standins
import ./fuzz/[fdrawpage, ffontsfnt]
from ./fuzz/freadimage import streamObject

const
  Red = "\xFF\0\0"
  White = "\xFF\xFF\xFF"
  Corner = "1 0 0 rg 0 0 10 10 re f" ## The lower left one of a page that is not turned.
  Jpx = streamObject("/Subtype/Image/Width 2/Height 2/Filter/JPXDecode", "none")

proc small(
    file: string,
    width: Positive,
    maxPixels: Natural = 4_000_000,
    stop: PdfStop = nil,
    fonts = StandIns(),
): Pixels =
  var r = openPdf(file)
  r.thumbnail(r.page(r.readPages, 0), width, fonts, maxPixels, stop)

func at(p: Pixels, x, y: int): string =
  let first = 3 * (y * p.width + x)
  p.pixels[first .. first + 2]

proc check(p: Pixels, width, height: int, missing = 0) =
  doAssert (p.width, p.height, p.channels) == (width, height, 3), $(p.width, p.height)
  doAssert p.pixels.len == 3 * width * height and p.alpha == ""
  doAssert p.missing == missing, "missing " & $p.missing

# The shape of the page

block turned:
  # A quarter turn to the right brings the lower left corner to the upper left.
  for (turn, x, y) in [(90, 0, 0), (270, 39, 79)]:
    let p = pageFile([Corner], page = "/MediaBox[0 0 100 50]/Rotate " & $turn).small(40)
    p.check(40, 80)
    for (cx, cy) in [(0, 0), (39, 0), (0, 79), (39, 79)]:
      doAssert p.at(cx, cy) == (if (cx, cy) == (x, y): Red else: White), $turn

block upsideDown:
  let p = pageFile([Corner], page = "/Rotate 180").small(20)
  p.check(20, 20)
  doAssert p.at(19, 0) == Red and p.at(0, 19) == White

block cropBoxOffTheOrigin:
  let p = pageFile(
      ["1 0 0 rg 20 30 10 10 re f 0 g 0 0 20 100 re f"], page = "/CropBox[20 30 60 90]"
    )
    .small(20)
  p.check(20, 30)
  doAssert p.at(0, 29) == Red and p.at(4, 25) == Red
  doAssert p.at(5, 29) == White and p.at(0, 24) == White

block userUnitTwo:
  let p = pageFile([Corner], page = "/UserUnit 2").small(20)
  p.check(20, 20)
  doAssert p.pixels == pageFile([Corner]).small(20).pixels

block widthAsAsked:
  # The width comes back through a division and a product, which are both rounded.
  for box in ["0 0 595.276 841.89", "0.1 0.7 612.3 792.9", "-7 -3 0.333 0.1"]:
    let file = pageFile([], page = "/MediaBox[" & box & "]")
    for width in 1 .. 300:
      doAssert file.small(width).width == width, box & " at " & $width

block oneAndMany:
  let half = pageFile(["0 g 0 0 100 50 re f"])
  let one = half.small(1)
  one.check(1, 1)
  doAssert one.pixels[0].ord in 127 .. 128
  let wide = pageFile([Corner], page = "/MediaBox[0 0 1000 10]").small(10_000)
  wide.check(10_000, 100)
  doAssert wide.at(99, 50) == Red and wide.at(100, 50) == White

block veryWide:
  let p =
    pageFile(["0 g 0 0 3000000 1 re f"], page = "/MediaBox[0 0 3000000 1]").small(1)
  p.check(1, 1)

block veryLong:
  let file = pageFile([Corner], page = "/MediaBox[0 0 10 1000]")
  file.small(200).check(200, 20_000) # As many pixels as `maxPixels` allows.
  var asked = 0
  let counter = proc(): bool {.gcsafe, raises: [].} =
    inc asked
  limited "maxPixels":
    discard file.small(201, stop = counter)
  doAssert asked == 0, "the page was read before it was refused"
  file.small(3, 900).check(3, 300)
  limited "maxPixels":
    discard file.small(3, 899)

block pageBeyondNumbers:
  let most = '1' & '0'.repeat(308)
  # A side of twice this length is more than a float64 can say.
  for box in ["-$1 -$1 $1 $1", "-$1 0 $1 100"]:
    doAssertRaises PdfValueError:
      discard pageFile([], page = "/MediaBox[" & box % most & "]").small(20)
  limited "maxPixels":
    discard pageFile([], page = "/MediaBox[0 -$1 100 $1]" % most).small(20)

# What the page shows

block emptyPage:
  let p = pageFile([]).small(20)
  p.check(20, 20)
  doAssert p.pixels == '\xFF'.repeat(3 * 20 * 20)

block hiddenLayer:
  const
    Layers = ["null", "null", "null", "<</Type/OCG/Name(a)>>", "<</Type/OCG/Name(b)>>"]
    Content =
      "/OC/L0 BDC 1 0 0 rg 0 0 50 100 re f EMC /OC/L1 BDC 0 g 50 0 50 100 re f EMC"
  let p = pageFile(
      [Content],
      more = Layers,
      catalog = "/OCProperties<</OCGs[11 0 R 12 0 R]/D<</OFF[12 0 R]>>>>",
    )
    .small(20)
  p.check(20, 20)
  doAssert p.at(5, 5) == Red and p.at(15, 5) == White

block stampOnThePage:
  func stamped(flags: string): string =
    pageFile(
      [],
      more = [streamObject("/Subtype/Form/BBox[0 0 10 10]", Corner)],
      page = "/Annots[<</Subtype/Stamp/Rect[0 0 50 50]/AP<</N 8 0 R>>" & flags & ">>]",
    )

  let shown = stamped("").small(20)
  shown.check(20, 20)
  doAssert shown.at(5, 15) == Red and shown.at(5, 5) == White
  # A stamp for the printer alone does not show on the screen.
  let printed = stamped("/F 36").small(20)
  printed.check(20, 20)
  doAssert printed.at(5, 15) == White

block onWhite:
  # Edges, opacities and a blend mode, against `picture` with a view typed in here, and
  # against the same page on a sheet that its own content paints.
  const Content =
    "/Clear gs 1 0 0 rg 13 17 50 41 re f 0 .4 1 rg 30 30 m 90 35 l 44 91 l f " &
    "/Blend gs .9 .8 .1 rg 40 20 40 60 re f 0 0 m 100 93 l S"
  let
    file = pageFile([Content])
    p = file.small(37)
    view = PictureView(toPixels: [0.37, 0, 0, -0.37, 0, 37], width: 37, height: 37)
  p.check(37, 37)
  var r = openPdf(file)
  let
    list = r.drawList(r.page(r.readPages, 0)).list
    rgba = list.picture(list.shown([]), view, 37 * 37).rgba
  var seen: set[byte] = {}
  for i in 0 ..< 37 * 37:
    let alpha = rgba[4 * i + 3].float / 255
    seen.incl rgba[4 * i + 3]
    for c in 0 .. 2:
      let mixed = rgba[4 * i + c].float / 255 + (1 - alpha)
      doAssert p.pixels[3 * i + c].ord == int(round(255 * mixed)), $(i, c)
  doAssert seen.len > 20, "the test needs pixels of many opacities"

  let onSheet = pageFile(["/Clear gs 1 0 0 rg 13 17 50 41 re f"]).small(37)
  let ownSheet =
    pageFile(["1 g 0 0 100 100 re f /Clear gs 1 0 0 rg 13 17 50 41 re f"]).small(37)
  for i, sample in onSheet.pixels:
    doAssert abs(sample.ord - ownSheet.pixels[i].ord) <= 1, $i

# What it lacks

block missing:
  const
    Resources =
      "<</ExtGState<</Veil<</SMask<</S/Alpha/G 10 0 R>>>>/New<</BM/New>>>>" &
      "/ColorSpace<</Profile[/ICCBased 1 0 R]/Hatch[/Pattern/DeviceRGB]>>" &
      "/Pattern<</P 1 0 R>>/Shading<</S 1 0 R>>" &
      "/Font<</F<</Subtype/Type1/BaseFont/Courier>>/Own<</Subtype/TrueType/BaseFont/A" &
      "/FirstChar 65/LastChar 65/Widths[600]/FontDescriptor<</Flags 32/FontFile2 12 0 R>>>>>>" &
      "/XObject<</Refused 8 0 R/Stencil 9 0 R/Self 11 0 R>>>>"
    Off = "/OCProperties<</OCGs[5 0 R]/D<<>>>>"
  let more = [
    Jpx,
    streamObject(
      "/Subtype/Image/ImageMask true/Width 8/Height 1/BitsPerComponent 1", "\x55"
    ),
    streamObject(
      "/Subtype/Form/BBox[0 0 100 100]/Group<</S/Transparency>>" &
        "/Resources<</XObject<</Refused 8 0 R>>>>",
      "50 0 0 50 0 0 cm /Refused Do",
    ),
    streamObject(
      "/Subtype/Form/BBox[0 0 100 100]/Resources<</XObject<</Self 11 0 R>>>>",
      Corner & " /Self Do",
    ),
    streamObject("", fontFile(triangleTables([('A'.ord, 1)]))),
  ]

  proc lacks(content: string, count: int, page = "") =
    let file = pageFile([content], Resources, more, Off, page)
    let got = file.small(20).missing
    doAssert got == count, content & page & " lacks " & $got

  const Hatched = "/Hatch cs 1 0 0/P scn /Hatch CS 1 0 0/P SCN "
  # Images: refused at each place, a stencil, which is painted, one in the content, one at a slant.
  lacks "20 0 0 20 0 0 cm /Refused Do 2 0 0 2 2 2 cm /Refused Do", 2
  lacks "20 0 0 20 0 0 cm /Stencil Do", 0
  lacks "BI/W 1/H 1/BPC 8/CS/G ID x EI", 1
  # Outside of what the page shows.
  lacks "1 0 0 1 500 500 cm /Refused Do", 0
  # Patterns and shadings.
  lacks Hatched & "0 0 9 9 re f", 1
  lacks Hatched & "0 0 9 9 re S", 1
  lacks Hatched & "20 0 0 20 0 0 cm /Stencil Do", 1
  lacks "/S sh", 1
  # A text that the notes and `skipped` both count.
  lacks "BT/F 9 Tf(abc)Tj ET", 3
  lacks "BT/None 9 Tf(abc)Tj ET", 1
  lacks "BT/Own 9 Tf(A)Tj ET", 0
  lacks Hatched & "BT/Own 9 Tf(A)Tj ET", 1
  lacks "BT/Own 9 Tf 5 Tr(A)Tj ET", 1 # What follows should be cut to the letter.
  lacks "BT/F 9 Tf 3 Tr(abc)Tj ET", 0
  # In a soft mask, which the area and the line under it share.
  lacks "/Veil gs " & Corner & " 0 0 m 9 9 l S", 1
  # Annotations that a viewer shows, and one that it does not.
  lacks "", 1, "/Annots[<</Subtype/Highlight/Rect[0 0 9 9]>>]"
  lacks "", 1, "/Annots[<</Subtype/Link/Rect[0 0 9 9]>>]"
  lacks "", 0, "/Annots[<</Subtype/Link/Rect[0 0 9 9]/Border[0 0 0]>>]"
  # A look that cannot be unpacked is one thing, with a place or without one.
  for box in ["/BBox[0 0 9 9]", ""]:
    let file = pageFile(
      [""],
      more = [streamObject("/Subtype/Form/Filter/FooDecode" & box, "f")],
      page = "/Annots[<</Subtype/Stamp/Rect[2 2 9 9]/AP<</N 8 0 R>>>>]",
    )
    let got = file.small(20).missing
    doAssert got == 1, box & " lacks " & $got
  # Shown as other programs show it: a profile, an unknown blend mode, a stray operator,
  # a mark of no known layer, a form that draws itself, and a page that knocks out.
  lacks "/Profile cs .5 sc 0 0 9 9 re f", 0
  lacks "/New gs " & Corner, 0
  lacks Corner & " Q EMC what", 0
  lacks "/OC/Nothing BDC " & Corner & " EMC", 0
  lacks "/Self Do", 0
  lacks Corner, 0, "/Group<</S/Transparency/K true>>"

block fontsNotInTheFile:
  let file = pageFile(
    ["BT/F 40 Tf 10 30 Td(HI)Tj ET"],
    "<</Font<</F<</Subtype/Type1/BaseFont/Helvetica>>>>>>",
  )
  let without = file.small(100)
  without.check(100, 100, missing = 2)
  doAssert without.pixels == '\xFF'.repeat(3 * 100 * 100)
  let with = file.small(100, fonts = liberationFonts())
  with.check(100, 100)
  doAssert with.at(15, 50) == "\0\0\0", "the left stem of the H"
  # The stand-in has an A alone.
  let onlyA = standIns(initStandIn(fontFile(triangleTables([('A'.ord, 1)]))))
  file.small(100, fonts = onlyA).check(100, 100, missing = 2)

block kindsLeftOut:
  # An area, a line or a group is seldom left out by `picture`: under masks nested too deep.
  for kind in DrawKind:
    var skipped: array[DrawKind, int]
    skipped[kind] = 3
    let isMark = kind in {dkGroupBegin, dkGroupEnd}
    doAssert countMissing([], skipped) == (if isMark: 0 else: 3), $kind

block contentThatCannotBeUnpacked:
  let p = pageFile([Corner, "<</Filter/Nothing>>\nxyz"]).small(20)
  p.check(20, 20, missing = 1)
  doAssert p.at(0, 19) == Red

# Stopping

block stopped:
  const Images = "<</XObject<</A 8 0 R/B 9 0 R>>>>"
  let
    grey = streamObject(
      "/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8", "\x80"
    )
    file = pageFile(
      [Corner & " 20 0 0 20 40 40 cm /A Do 1 0 0 1 1 1 cm /B Do"], Images, [grey, grey]
    )
  var asked = 0
  let counter = proc(): bool {.gcsafe, raises: [].} =
    inc asked
  var
    r = openPdf(file)
    images = PageImages()
  let
    page = r.page(r.readPages, 0)
    view = initPictureView(page, 0.2)
    list = r.drawList(page, stop = counter).list
    drawing = asked
  images.load(r, list, list.shown([]), view, stop = counter)
  let loading = asked - drawing
  discard list.picture(images, list.shown([]), view, 400, counter)
  let all = asked
  doAssert drawing > 2 and loading > 2 and all - drawing - loading > 2
  asked = 0
  let whole = r.thumbnail(page, 20, stop = counter)
  doAssert asked == all, $asked & " questions, not " & $all
  for calls in 1 .. all:
    var left = calls
    let stop = proc(): bool {.gcsafe, raises: [].} =
      dec left
      left <= 0
    doAssertRaises PdfStoppedError:
      discard r.thumbnail(page, 20, stop = stop)
  doAssert r.thumbnail(page, 20) == whole, "the reader can be used on"
