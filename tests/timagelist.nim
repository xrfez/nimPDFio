## The images of the pages of a file, each once with its places, with `import nimPDFio`
## alone.
##
## Each was taken out of imagelist.nim alone, and the block named here failed. `listed`
## compares the two calls, so it can fail in the first block that uses it.
##
## usedFiveTimes: that an image is listed once, the order of the corners, that a kind of
##   note without a count is left out, and that only a stencil counts as patterned
## onTwoPages: `repeated`, and the page number in `pageImages`
## inPoints: `userUnit`, in the width and in the height
## masksAndLetters: that only the items of the page are listed, not its parts
## farOut: the bound of x and that of y
## inLayers: the rule of each item, and the layers of the file in both calls
## noImage: an impossible size counts as `inInline`; a wrong `/Subtype` gives no note
## notListed: the counts of `dfPattern` and `dfContent`, and that of a stencil in a
##   pattern. A surplus operand and an annotation without a look give no note
## noNote: counting `dfForm`, `dfAnnotation` or `dfDamage` in `inSkipped` (imagelist.nim),
##   and the words of that note. A link, a highlight, a surplus operand and a form that
##   draws itself hide no picture
## pageThatFails: the next page after one that fails, and why it failed
## numberOfAPage: the default -1 of `ImageList`, and the number that `images` looks up
## stopped: `stop` for the list and for its places, and that it is raised
## limitOfPlaces: that a passed limit is raised
## manyPages: one page at a time. With all of them kept, the memory held grew.
##
## Each of these blocks was run alone with one thing broken, and failed:
##
## inAFormDrawnTwice: the offset of a corner left out
## turnedMirroredSkewed: a side measured along one axis only
## cutAwayOrOffThePage: items with an empty box passed over
## namedAndNotPainted: the names of `/XObject` listed as well
## inAnAnnotation: the list made with `auNone`
## noImages: notes with a count of 0
## manyPlaces: only the first 65,536 items looked at
## ofNoSize: the check of the matrix taken out of draw/interpret.nim
## lookNotEntered: `dfContent` no longer told for a look that cannot be unpacked, or
##   told for one that has no place (draw/interpret.nim)

import std/[assertions, math, sequtils, strutils]
import nimPDFio
from nimPDFio/draw/interpret import drawList
from ./fuzz/fdocpages import fileOf

const
  FirstMore = 5 ## The number of the first object that a test adds.
  A = PdfRef(num: 3)
  B = PdfRef(num: 4)
  Gray = "/Subtype/Image/BitsPerComponent 8/ColorSpace/DeviceGray"
  Largest = 3.4028234663852886e38'f32
  SmallA = "q 10 0 0 20 5 5 cm /A Do Q "
  SmallB = "q 30 0 0 20 5 50 cm /B Do Q "

func stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func imagesFile(
    pages: openArray[string],
    more: openArray[string] = [],
    resources = "",
    page = "",
    catalog = "",
): string =
  ## A file with one page of 100 by 100 units for each stream of `pages`. All can paint `A`
  ## of 2 by 3 and `B` of 4 by 5 pixels, objects 3 and 4, and `X`, the first of `more`.
  ## `resources`, `page` and `catalog` hold further entries.
  let first = FirstMore + more.len
  var
    kids = ""
    bodies: seq[string] = @[]
  for i, data in pages:
    kids.add $(first + 2 * i) & " 0 R "
    bodies.add "<</Type/Page/Parent 2 0 R/Contents " & $(first + 2 * i + 1) & " 0 R" &
      page & ">>"
    bodies.add data
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & catalog & ">>",
      "<</Type/Pages/Kids[" & kids & "]/Count " & $pages.len &
        "/MediaBox[0 0 100 100]/Resources<</XObject<</A 3 0 R/B 4 0 R/X 5 0 R>>" &
        resources & ">>>>",
      stream("abcdef", Gray & "/Width 2/Height 3"),
      stream("a".repeat(20), Gray & "/Width 4/Height 5"),
    ] & @more & bodies
  )

proc first(r: var PdfReader): PdfPage =
  r.page(r.readPages, 0)

proc listed(file: string): ImageList =
  ## The images of the first page, the same by both calls.
  var r = openPdf(file)
  result = r.images(r.first)
  for page in r.pageImages:
    if page.page == 0:
      doAssert page == result, $page & " and " & $result

func ids(page: ImageList): seq[PdfRef] =
  page.images.mapIt(it.id)

func counted(page: ImageList): seq[(ImageNoteKind, int)] =
  page.notes.mapIt((it.kind, it.count))

func corners(points: varargs[(float, float)]): Quad =
  result = default(Quad)
  for i, (x, y) in points:
    result[i] = Point(x: float32(x), y: float32(y))

block usedFiveTimes:
  var content = ""
  for i in 0 ..< 5:
    content.add "q 10 0 0 20 " & $(15 * i) & " 5 cm /B Do Q "
    if i == 1:
      content.add SmallA
  let page = listed(imagesFile([stream(content)]))
  doAssert page.ids == @[B, A] and page.notes.len == 0 and page.failed == ""
  let image = page.images[0]
  doAssert image.width == 4 and image.height == 5
  doAssert not image.isStencil and not image.repeated
  doAssert image.uses.len == 5 and page.images[1].uses.len == 1
  for i, use in image.uses:
    let x = float(15 * i)
    doAssert use.quad == corners((x, 5.0), (x + 10, 5.0), (x + 10, 25.0), (x, 25.0))
    doAssert use.width == 10 and use.height == 20 and use.shown

block onTwoPages:
  # The third page has both, and the first one an image that only it has.
  let file = imagesFile([stream(SmallA), stream(SmallB), stream(SmallA & SmallB)])
  var r = openPdf(file)
  for walk in 1 .. 2:
    var said: seq[(int, PdfRef, bool)] = @[]
    for page in r.pageImages:
      for image in page.images:
        doAssert image.uses.len == 1
        said.add (page.page, image.id, image.repeated)
    doAssert said == @[(0, A, false), (1, B, false), (2, A, true), (2, B, true)],
      "walk " & $walk & ": " & $said
  doAssert not r.images(r.page(r.readPages, 2)).images[0].repeated

block inAFormDrawnTwice:
  let form = stream("/A Do", "/Subtype/Form/BBox[0 0 1 1]/Matrix[4 0 0 2 1 3]")
  let page =
    listed(imagesFile([stream("/X Do q 2 0 0 2 15 20 cm /X Do Q")], more = [form]))
  doAssert page.ids == @[A] and page.images[0].uses.len == 2
  doAssert page.images[0].uses[0].quad ==
    corners((1.0, 3.0), (5.0, 3.0), (5.0, 5.0), (1.0, 5.0))
  doAssert page.images[0].uses[1].quad ==
    corners((17.0, 26.0), (25.0, 26.0), (25.0, 30.0), (17.0, 30.0))
  doAssert page.images[0].uses[1].width == 8 and page.images[0].uses[1].height == 4

block turnedMirroredSkewed:
  for (matrix, quad, width, height) in [
    (
      "0 30 -20 0 40 25",
      corners((40.0, 25.0), (40.0, 55.0), (20.0, 55.0), (20.0, 25.0)),
      30.0,
      20.0,
    ),
    (
      "-30 0 0 20 60 10",
      corners((60.0, 10.0), (30.0, 10.0), (30.0, 30.0), (60.0, 30.0)),
      30.0,
      20.0,
    ),
    (
      "20 5 10 20 5 60",
      corners((5.0, 60.0), (25.0, 65.0), (35.0, 85.0), (15.0, 80.0)),
      hypot(20.0, 5.0),
      hypot(10.0, 20.0),
    ),
  ]:
    let use = listed(imagesFile([stream(matrix & " cm /A Do")])).images[0].uses[0]
    doAssert use.quad == quad, matrix & ": " & $use.quad
    doAssert use.width == width and use.height == height, matrix

block inPoints:
  let page = listed(imagesFile([stream(SmallA)], page = "/UserUnit 2"))
  let use = page.images[0].uses[0]
  doAssert use.width == 20 and use.height == 40
  doAssert use.quad[2] == Point(x: 15, y: 25), "corners are in units of the page"

block ofNoSize:
  # The doc of `images` says that no note tells of the first three.
  for matrix in ["0 0 0 0 5 5", "0 0 0 20 5 5", "1 2 2 4 5 5"]:
    doAssert listed(imagesFile([stream(matrix & " cm /A Do")])) == ImageList(page: 0),
      matrix
  let use = listed(imagesFile([stream("0.001 0 0 20 5 5 cm /A Do")])).images[0].uses[0]
  doAssert use.width == 0.001

block farOut:
  # Beyond a float32, where a corner would be infinite.
  let far = "9".repeat(60)
  let content = far & " 0 0 -" & far & " 0 0 cm /A Do"
  let use = listed(imagesFile([stream(content)])).images[0].uses[0]
  doAssert use.quad[2].x == Largest and use.quad[2].y == -use.quad[2].x, $use.quad
  doAssert use.width > 9e59 and use.width < 2e60

block cutAwayOrOffThePage:
  let content = "q 5 5 1 1 re W n 50 0 0 50 40 40 cm /A Do Q 9 0 0 9 500 500 cm /B Do"
  doAssert listed(imagesFile([stream(content)])).ids == @[A, B]

block namedAndNotPainted:
  doAssert listed(imagesFile([stream(SmallB)])).ids == @[B]

block inLayers:
  const
    Group = "<</Type/OCG/Name(a)>>"
    Marked = "/OC /M BDC " & SmallA & "EMC "
  for (off, expected) in {"/OFF[5 0 R]": @[false, true], "": @[true, true]}:
    let page = listed(
      imagesFile(
        [stream(Marked & SmallA)],
        more = [Group],
        resources = "/Properties<</M 5 0 R>>",
        catalog = "/OCProperties<</OCGs[5 0 R]/D<<" & off & ">>>>",
      )
    )
    doAssert page.ids == @[A]
    doAssert page.images[0].uses.mapIt(it.shown) == expected, off
  # Shown while a layer is off that the file does not list. Such a layer is on.
  let page = listed(
    imagesFile(
      [stream(Marked)],
      more = [Group],
      resources = "/Properties<</M<</Type/OCMD/VE[/Not 5 0 R]>>>>",
    )
  )
  doAssert not page.images[0].uses[0].shown and page.notes.len == 0

block inAnAnnotation:
  let look = stream("9 0 0 9 1 1 cm /B Do", "/Subtype/Form/BBox[0 0 10 10]")
  for (flags, expected) in {"": @[A, B], "/F 2": @[A]}:
    let page = listed(
      imagesFile(
        [stream(SmallA)],
        more = [look],
        page =
          "/Annots[<</Subtype/Stamp/Rect[20 20 40 40]/AP<</N 5 0 R>>" & flags & ">>]",
      )
    )
    doAssert page.ids == expected and page.notes.len == 0, flags & $page
    if expected.len == 2:
      doAssert page.images[1].uses[0].quad[0] == Point(x: 22, y: 22)

block noImage:
  # A stream always is an object of its own. What stands in its place in the resources,
  # as in the last row, is a dictionary, so no image is without an `id`. A wrong
  # `/Subtype`, or none, is a damaged operator: `drawList` tells of it, and no note here.
  for (body, notes) in {
    stream("abcdef", "/Subtype/Picture/Width 2/Height 3"): @[],
    stream("abcdef", "/Width 2/Height 3"): @[],
    stream("abcdef", "/Subtype/Image/Width 2147483648/Height 3"): @[(inInline, 1)],
    "<</Subtype/Image/Width 2/Height 3>>": @[],
  }:
    let page = listed(imagesFile([stream("/X Do " & SmallA)], more = [body]))
    doAssert page.ids == @[A] and page.counted == notes, body & ": " & $page.notes
  for (size, width, height) in [
    ("/Height 3", 0, 3), ("/Width 2/Height -3", 2, 0), ("/Width/Two/Height 3", 0, 3)
  ]:
    let page = listed(
      imagesFile([stream("/X Do")], more = [stream("", "/Subtype/Image" & size)])
    )
    doAssert page.images[0].width == width and page.images[0].height == height, size
    doAssert page.notes.len == 0

block notListed:
  const
    Inline = "BI /W 1/H 1/BPC 8/CS/G ID x EI "
    Pattern = "/Pattern cs /P scn "
    Stencil = "/Subtype/Image/ImageMask true/Width 8/Height 1"
    Broken = "/Subtype/Form/BBox[0 0 9 9]/Filter/FooDecode"
  for (content, body, expected) in [
    (Inline & Inline, "null", @[(inInline, 2)]),
    (Pattern & "0 0 9 9 re f", "null", @[(inPattern, 1)]),
    ("/Pattern CS /P SCN 0 0 9 9 re S", "null", @[(inPattern, 1)]),
    (
      Pattern & "BT /C 10 Tf 10 80 Td (one) Tj ET",
      "null",
      @[(inPattern, 1)], # Letters filled with a pattern.
    ),
    ("/X Do " & Pattern & "/X Do", stream("a", Stencil), @[(inPattern, 1)]),
    (Pattern & "/X Do", stream("a", Gray & "/Width 1/Height 1"), @[]),
    ("/X Do", stream("/A Do", Broken), @[(inSkipped, 1)]),
    ("0 0 m 1 2 l S", "null", @[]), # A surplus operand on `l`.
    (
      Inline & Pattern & "0 0 9 9 re f /X Do 1 l",
      stream("/A Do", Broken),
      @[(inInline, 1), (inPattern, 1), (inSkipped, 1)],
    ),
  ]:
    let page = listed(
      imagesFile(
        [stream(content)],
        more = [body],
        resources = "/Font<</C<</Type/Font/Subtype/Type1/BaseFont/Courier>>>>",
      )
    )
    doAssert page.counted == expected, content & " with " & body & ": " & $page.notes
  # One of two streams of a page. A stamp without a look holds no picture.
  let file = imagesFile(
    [stream(SmallA)],
    more = [stream("/B Do", "/Filter/FooDecode")],
    page = "/Annots[<</Subtype/Stamp/Rect[2 2 4 4]>>]",
  )
  let page = listed(file.replace("/Contents 7 0 R", "/Contents[5 0 R 7 0 R]"))
  doAssert page.ids == @[A] and page.counted == @[(inSkipped, 1)], $page.notes

block lookNotEntered:
  # A look that cannot be unpacked may hold a picture, as a form does. Without a `/BBox`
  # it has no place, and no viewer shows it.
  for (look, expected) in {
    stream("/B Do", "/Subtype/Form/BBox[0 0 9 9]/Filter/FooDecode"): @[(inSkipped, 1)],
    stream("/B Do", "/Subtype/Form"): @[],
    stream("/B Do", "/Subtype/Form/Filter/FooDecode"): @[],
  }:
    let page = listed(
      imagesFile(
        [stream(SmallA)],
        more = [look],
        page = "/Annots[<</Subtype/Stamp/Rect[2 2 4 4]/AP<</N 5 0 R>>>>]",
      )
    )
    doAssert page.ids == @[A] and page.counted == expected, look & ": " & $page.notes

block noNote:
  # A link or a highlight without a look, and a surplus operand, hold no picture.
  doAssert $inSkipped ==
    "forms and streams of content that cannot be unpacked, which may hold images"
  doAssert $inPattern == "things painted with a pattern, which may hold images"
  # A form that draws itself is left out the second time, when its images are listed.
  let itself = listed(
    imagesFile(
      [stream("/X Do")],
      more = [stream(SmallB & "/X Do", "/Subtype/Form/BBox[0 0 99 99]")],
    )
  )
  doAssert itself.ids == @[B] and itself.notes.len == 0, $itself
  for kind in ["Link", "Highlight"]:
    let page = listed(
      imagesFile(
        [stream(SmallA)], page = "/Annots[<</Subtype/" & kind & "/Rect[2 2 8 8]>>]"
      )
    )
    doAssert page.ids == @[A] and page.notes.len == 0, kind & ": " & $page.notes
  let surplus = listed(imagesFile([stream(SmallA & "0 0 m 1 2 l S")]))
  doAssert surplus.ids == @[A] and surplus.notes.len == 0, $surplus.notes

block masksAndLetters:
  # The doc of `images` says that no note tells of these.
  const
    Mask = "/ExtGState<</S<</SMask<</S/Alpha/G 5 0 R>>>>>>"
    Letters =
      "/Font<</L<</Type/Font/Subtype/Type3/FontBBox[0 0 1 1]/FontMatrix[1 0 0 1 0 0]" &
      "/CharProcs<</a 6 0 R>>/Encoding<</Differences[97/a]>>/FirstChar 97/LastChar 97" &
      "/Widths[1]/Resources<</XObject<</A 3 0 R>>>>>>>>"
  let page = listed(
    imagesFile(
      [stream("q /S gs " & SmallB & "Q BT /L 10 Tf 10 10 Td (a) Tj ET")],
      more = [
        stream(SmallA, "/Subtype/Form/BBox[0 0 99 99]/Group<</S/Transparency>>"),
        stream("1 0 0 0 1 1 d1 /A Do"),
      ],
      resources = Mask & Letters,
    )
  )
  doAssert page.ids == @[B] and page.notes.len == 0, $page

block pageThatFails:
  # A filter that nobody knows refuses the second page.
  let file =
    imagesFile([stream(SmallA), stream(SmallA, "/Filter/FooDecode"), stream(SmallA)])
  var r = openPdf(file)
  var
    found: seq[int] = @[]
    failures: seq[string] = @[]
  for page in r.pageImages:
    doAssert page.page == found.len
    found.add page.images.len
    failures.add page.failed
  doAssert found == @[1, 0, 1], $found
  doAssert failures == @["", "unsupported PDF feature: FooDecode as a filter", ""],
    $failures
  doAssertRaises PdfUnsupportedError:
    discard r.images(r.page(r.readPages, 1))

block noImages:
  doAssert listed(imagesFile([stream("0 0 9 9 re f")])) == ImageList(page: 0)
  var r = openPdf(imagesFile([]))
  for page in r.pageImages:
    doAssert false, "a file without pages"

block numberOfAPage:
  # The second page is the first one again, and the third has no object of its own.
  var r = openPdf(
    imagesFile([stream(SmallA), stream(SmallA)]).replace(
      "/Kids[5 0 R 7 0 R ]", "/Kids[5 0 R 5 0 R<</Contents 6 0 R>>]"
    )
  )
  var numbers, alone: seq[int] = @[]
  for page in r.pageImages:
    doAssert page.ids == @[A] and page.images[0].repeated == (page.page > 0)
    numbers.add page.page
    alone.add r.images(r.page(r.readPages, page.page)).page
  doAssert numbers == @[0, 1, 2], $numbers
  doAssert alone == @[0, 0, -1], $alone
  doAssert ImageList().page == -1

proc stopAfter(asks: int, asked: ref int): PdfStop =
  ## Says true at the ask with that number, counted from 1.
  result = proc(): bool {.gcsafe, raises: [].} =
    inc asked[]
    asked[] == asks

block stopped:
  let file = imagesFile([stream(SmallA), stream("/A Do ".repeat(1000)), stream(SmallA)])
  var
    r = openPdf(file)
    asked = new int
  let page = r.page(r.readPages, 1)
  discard r.drawList(page, r.layers, stop = stopAfter(-1, asked))
  let byList = asked[]
  asked[] = 0
  discard r.images(page, stopAfter(-1, asked))
  doAssert asked[] == byList + 3, "the places are gone through without an ask"
  for asks in [1, byList, byList + 1]:
    asked[] = 0
    doAssertRaises PdfStoppedError:
      discard r.images(page, stopAfter(asks, asked))
  var read = 0
  asked[] = 0
  doAssertRaises PdfStoppedError:
    for page in r.pageImages(stopAfter(byList + 1, asked)):
      doAssert page.failed == ""
      inc read
  doAssert read == 1, $read
  doAssert r.images(page).images[0].uses.len == 1000 # The reader can be used on.

block limitOfPlaces:
  let file = imagesFile([stream(SmallA), stream(SmallA.repeat(3)), stream(SmallA)])
  var r = openPdf(file, PdfLimits(maxPoolLen: 2))
  var read = 0
  try:
    for page in r.pageImages:
      inc read
    doAssert false, "no limit"
  except PdfLimitError as error:
    doAssert error.limit == "maxPoolLen", error.limit
  doAssert read == 1, "the page past the limit was passed over"

block manyPlaces:
  const Places = 100_000
  let page = listed(imagesFile([stream(SmallA.repeat(Places))]))
  doAssert page.images.len == 1 and page.images[0].uses.len == Places

block manyPages:
  # What is held must not grow with the pages behind. The cache of the reader has a limit
  # of its own, and is off here.
  const
    Pages = 10_000
    Places = 20
  var r = openPdf(
    imagesFile(newSeqWith(Pages, stream(SmallA.repeat(Places)))),
    PdfLimits(maxCachedBytes: 0),
  )
  var
    early, late = 0 ## The most that was held in the first and the last hundred pages.
    read = 0
  for page in r.pageImages:
    doAssert page.images[0].uses.len == Places
    doAssert page.images[0].repeated == (page.page > 0)
    inc read
    if page.page < 100:
      early = max(early, getOccupiedMem())
    elif page.page >= Pages - 100:
      late = max(late, getOccupiedMem())
  doAssert read == Pages
  doAssert late - early < 20 * Places * sizeof(ImageUse),
    $(late - early) & " bytes more"
