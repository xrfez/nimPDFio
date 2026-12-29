## With drawList's entry, stream, operator, annotation or completion polls removed one at a time,
## the matching block returned a list instead of raising PdfStoppedError.
## With polls removed from image loading, picking, painting, clip masks or halving,
## those operations went past the requested stop. Removing polls from the curve, stroke
## or letter loops reduced the number of checks made during the same work.
## With the code poll in placeString removed, one Tj of 200,000 letters returned a list
## instead of raising PdfStoppedError. A TJ of numbers or empty strings expects the
## member poll and the skip before the array, about 1560 calls. With the number poll
## in readNumbers removed, one dash array of 200,000 numbers returned a list. With
## the question in skipOperand left off for an array, drawSkippedArray asked only the
## calls that were already there. With the question in scanLongString or in
## askForOperands removed, drawLongStrings counted a handful of calls.

## Omitting the operator polls in mask forms or either stop-aware pass over their
## items makes the soft-mask regression return before the requested poll.

import std/[assertions, sequtils, strutils]
import nimPDFio
import nimPDFio/geometry
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
import nimPDFio/picture/picture {.all.}
import ./fuzz/fdrawpage

proc stopAfter(calls: int): PdfStop =
  let caller = getThreadId()
  var left = calls
  result = proc(): bool {.gcsafe, raises: [].} =
    doAssert getThreadId() == caller
    dec left
    left <= 0

proc countStops(bytes: string): int =
  var calls = 0
  let counter = proc(): bool {.gcsafe, raises: [].} =
    inc calls
    false
  var r = openPdf(bytes)
  discard r.drawList(r.page(r.readPages, 0), stop = counter)
  result = calls

proc checkDraw(bytes: string, calls: int, message: string) =
  var r = openPdf(bytes)
  let page = r.page(r.readPages, 0)
  var stopped = false
  try:
    discard r.drawList(page, stop = stopAfter(calls))
  except PdfStoppedError:
    stopped = true
  doAssert stopped, message

  var fresh = openPdf(bytes)
  let expected = fresh.drawList(fresh.page(fresh.readPages, 0))
  doAssert r.drawList(page).text == expected.text, "the reader can retry"
  doAssert r.drawList(page, stop = stopAfter(int.high)).text == expected.text

block drawEntry:
  checkDraw(pageFile([]), 2, "drawList did not check before reading the page")

block drawStreams:
  checkDraw(
    pageFile(["q ", "Q ", "0 0 4 4 re f"]), 4, "drawList did not check between streams"
  )

block drawPageOperators:
  let content = "0 g\n".repeat(1_000_000) & "0 0 4 4 re f"
  checkDraw(pageFile([content]), 3, "drawList did not stop among page operators")
  # One operator with a long dictionary: without the scanner's `stop` it is read in one go.
  checkDraw(
    pageFile(["/T <<" & "/A 1 ".repeat(100_000) & ">> BDC EMC"]),
    100,
    "drawList did not stop in a long dictionary",
  )
  checkDraw(pageFile([content]), 5, "drawList did not keep checking page operators")

block drawFormOperators:
  let
    content = "0 g\n".repeat(4096) & "0 0 4 4 re f"
    inner =
      "<</Subtype/Form/BBox[0 0 4 4]/Length " & $content.len & ">>stream\n" & content &
      "\nendstream"
    outer = "<</Subtype/Form/BBox[0 0 4 4]/Length 9>>stream\n/Inner Do\nendstream"
    resources = "<</XObject<</Outer 8 0 R/Inner 9 0 R>>>>"
  checkDraw(
    pageFile(["/Outer Do"], resources, [outer, inner]),
    5,
    "drawList did not keep checking inside a nested form",
  )

block drawAnnotations:
  # Each entry asks, also when all are hidden and no operator runs.
  let page = "/Annots[" & "<</F 2>>".repeat(2_000) & "]"
  checkDraw(
    pageFile([], page = page), 1_000, "drawList did not check at each annotation"
  )

block drawCompletion:
  checkDraw(
    pageFile(["0 0 4 4 re f"]), 3, "drawList did not check before returning a list"
  )

block drawOneString:
  let content = "BT /T5 12 Tf (" & "A".repeat(200_000) & ") Tj ET"
  checkDraw(pageFile([content]), 4, "drawList did not stop inside one Tj")
  checkDraw(pageFile([content]), 8, "drawList did not keep checking inside one Tj")

block drawOneTextArray:
  let content = "BT /T5 12 Tf [" & "(A)".repeat(200_000) & "] TJ ET"
  checkDraw(pageFile([content]), 4, "drawList did not stop inside one TJ")
  checkDraw(pageFile([content]), 8, "drawList did not keep checking inside one TJ")

block drawArrayMembers:
  # Numbers and empty strings show no code, so they are counted themselves: after 255
  # letters every one of them would ask, and after one letter none would. The skip
  # before the array is read asks as many again.
  for letters in [1, 255]:
    for member in ["1 ", "()"]:
      let content =
        "BT /T5 12 Tf [(" & "A".repeat(letters) & ")" & member.repeat(200_000) &
        "] TJ ET"
      var calls = 0
      let counter = proc(): bool {.gcsafe, raises: [].} =
        inc calls
        false
      var r = openPdf(pageFile([content]))
      discard r.drawList(r.page(r.readPages, 0), stop = counter)
      doAssert calls in 1_400 .. 1_800,
        "a TJ of " & member & "asked " & $calls & " times"

block drawOneDash:
  let content = "[" & "1 ".repeat(200_000) & "] 0 d"
  checkDraw(pageFile([content]), 4, "drawList did not stop inside one dash array")
  checkDraw(
    pageFile([content]), 8, "drawList did not keep checking inside one dash array"
  )

block drawSkippedArray:
  # The pass over an array asks every 256 tokens, a dictionary inside one too,
  # and so does the pass that runs before the array is read. Removed, the two
  # before q ask a handful of times, and the dash array only what readNumbers asks.
  let numbers = countStops(pageFile(["[" & "1 ".repeat(1_000_000) & "] q"]))
  doAssert numbers > 1_000, "an array of numbers before q asked " & $numbers
  let nested = countStops(pageFile(["[<<" & "/A 1 ".repeat(1_000_000) & ">>] q"]))
  doAssert nested > 1_000, "a dictionary in an array asked " & $nested
  let dash = countStops(pageFile(["[" & "1 ".repeat(1_000_000) & "] 0 d"]))
  doAssert dash > 6_000, "the skip before a dash array asked " & $dash

block drawLongStrings:
  # A long string, one as /ActualText too, and operands outside an array ask on the way.
  # Without these questions drawList asks a handful of times.
  for content in [
    "(" & "a".repeat(10_000_000) & ") q",
    "/S<</ActualText(" & "a".repeat(10_000_000) & ")>>BDC EMC",
  ]:
    let asked = countStops(pageFile([content]))
    doAssert asked > 100, "a long string asked " & $asked
  let operands = countStops(pageFile(["[1] ".repeat(1_000_000) & "q"]))
  doAssert operands > 3_000, "operands asked " & $operands

block drawTextPolls:
  let content = "BT /T5 12 Tf [" & "(A)".repeat(200_000) & "] TJ ET"
  var calls = 0
  let counter = proc(): bool {.gcsafe, raises: [].} =
    inc calls
    false
  var r = openPdf(pageFile([content]))
  discard r.drawList(r.page(r.readPages, 0), stop = counter)
  doAssert calls > 1_000, "one text loop did not ask: " & $calls

const
  PageBox = Box(x1: 100, y1: 100)
  View = PictureView(toPixels: IdentityMatrix, width: 48, height: 8)
  Pixels = View.width * View.height
  Corners = [Point(x: 1, y: 1), Point(x: 4, y: 1), Point(x: 4, y: 4), Point(x: 1, y: 4)]

template expectStop(message: string, body: untyped) =
  block:
    var stopped = false
    try:
      body
    except PdfStoppedError:
      stopped = true
    doAssert stopped, message

proc square(b: var DrawBuilder, x = 0'f32): PathId =
  b.moveTo(Point(x: x + 2, y: 2))
  b.lineTo(Point(x: x + 3, y: 2))
  b.lineTo(Point(x: x + 3, y: 3))
  b.lineTo(Point(x: x + 2, y: 3))
  b.closePath()
  result = b.endPath()

proc pathPage(
    kind: DrawKind,
    count: int,
    clip = false,
    far = false,
    dashes: openArray[float32] = [],
): DrawList =
  var b = initDrawBuilder(PageBox)
  let paint = b.addPaint(Paint(rgb: [255'u8, 0, 0]))
  b.moveTo(Corners[0])
  for i in 1 ..< count:
    let p =
      if far and i == 1:
        Point(x: 1e12'f32, y: 5)
      else:
        Corners[i and 3]
    b.lineTo(p)
  let path = b.endPath()
  if clip:
    let id = b.addPathClip(WholePage, path)
    b.addItem(DrawItem(kind: dkFill, clip: id, paint: paint, data: b.square().int32))
  else:
    let style = b.addStyle(StrokeStyle(width: 1), dashes)
    b.addItem(DrawItem(kind: kind, paint: paint, style: style, data: path.int32))
  result = b.finish()

proc checkPicture(list: DrawList, calls: int, message: string, view = View) =
  expectStop(message):
    discard
      list.picture(list.shown([]), view, view.width * view.height, stopAfter(calls))

proc curvePage(kind: DrawKind): DrawList =
  var b = initDrawBuilder(Box(x1: 65_536, y1: 4))
  b.moveTo(Point(x: 1, y: 0.25))
  b.cubicTo(Point(x: 65_000, y: 0.75), Point(x: 1, y: 0.25), Point(x: 50_000, y: 0.75))
  let
    paint = b.addPaint(Paint())
    style = b.addStyle(StrokeStyle(width: 1))
  b.addItem(DrawItem(kind: kind, paint: paint, style: style, data: b.endPath().int32))
  result = b.finish()

proc checkPolls(list: DrawList, expected: int, message: string, view = View) =
  let
    shown = list.shown([])
    plain = list.picture(shown, view, view.width * view.height)
  var calls = 0
  let observe: PdfStop = proc(): bool {.gcsafe, raises: [].} =
    inc calls
    false
  doAssert list.picture(shown, view, view.width * view.height, observe) == plain
  doAssert calls >= expected, message

block pictureEntryAndCompletion:
  let list = initDrawBuilder(PageBox).finish()
  checkPicture(list, 1, "picture did not check at entry", PictureView())
  checkPicture(list, 2, "picture did not check at completion")

block longPaths:
  const Points = 5_000_000
  checkPicture(pathPage(dkStroke, Points), 3, "picture did not stop in one long stroke")
  checkPicture(pathPage(dkFill, Points), 3, "picture did not stop in one long fill")
  checkPicture(
    pathPage(dkFill, Points, clip = true),
    3,
    "picture did not stop in one long clip path",
  )

block fillAndClip:
  checkPicture(pathPage(dkFill, 768), 4, "picture did not keep checking a fill")
  checkPicture(
    pathPage(dkFill, 4, clip = true), 3, "picture did not check the clip mask"
  )

block curves:
  let wide = PictureView(toPixels: IdentityMatrix, width: 65_536, height: 2)
  checkPolls(curvePage(dkFill), 8, "picture did not check curve stretches", wide)
  checkPolls(curvePage(dkStroke), 15, "picture did not check cubic steps", wide)

block strokeStages:
  let turned = PictureView(toPixels: [1.0, 0.15, 0.2, 1, 0, 0], width: 48, height: 8)
  checkPolls(pathPage(dkStroke, 512), 7, "picture did not check the stroke scans")
  checkPolls(
    pathPage(dkStroke, 512, far = true), 9, "picture did not check the cut stroke"
  )
  checkPolls(
    pathPage(dkStroke, 512, dashes = [10_000'f32, 1]),
    20,
    "picture did not check a long dash",
  )
  checkPolls(
    pathPage(dkStroke, 512, dashes = [10_000'f32, 1]),
    24,
    "picture did not check a long dash under a turned clip",
    turned,
  )
  checkPolls(
    pathPage(dkStroke, 4, dashes = newSeqWith(512, 1'f32)),
    4,
    "picture did not check the dash pattern",
  )

block dashes:
  var b = initDrawBuilder(Box(x1: 20_000, y1: 8))
  b.moveTo(Point(x: 1, y: 2))
  b.lineTo(Point(x: 10_000, y: 2))
  let
    paint = b.addPaint(Paint())
    style = b.addStyle(StrokeStyle(width: 1), [1'f32, 1])
  b.addItem(
    DrawItem(kind: dkStroke, paint: paint, style: style, data: b.endPath().int32)
  )
  checkPicture(
    b.finish(), 3, "picture did not stop among thousands of dashes of one line"
  )
  checkPicture(
    pathPage(dkStroke, 1024, dashes = [10_000'f32, 1]),
    4,
    "picture did not check the segments of a dashed contour",
  )

block textRun:
  var b = initDrawBuilder(PageBox)
  let
    paint = b.addPaint(Paint())
    font = b.addFont(DrawFont(name: "Test"))
    glyph = b.addGlyphInfo(GlyphInfo(outline: b.square().int32))
    run = b.addGlyphRun(
      newSeqWith(200_000, Glyph(info: glyph)), GlyphRun(font: font, m: [1'f32, 0, 0, 1])
    )
  b.addItem(DrawItem(kind: dkGlyphs, paint: paint, data: run, box: PageBox))
  let list = b.finish()
  checkPicture(list, 3, "picture did not stop in one long text run")
  checkPicture(list, 4, "picture did not keep checking a text run")

block invisibleItems:
  var b = initDrawBuilder(PageBox)
  let
    path = b.square(90)
    paint = b.addPaint(Paint())
  for i in 0 ..< 512:
    b.addItem(DrawItem(kind: dkFill, data: path.int32, paint: paint))
  let list = b.finish()
  checkPicture(list, 3, "picture did not check while skipping off-tile items")
  var
    images: PageImages
    r: PdfReader
  expectStop("load did not check while finding images for the view"):
    images.load(r, list, list.shown([]), View, stopAfter(3))

block pixelSweep:
  let view = PictureView(toPixels: [30.0, 0, 0, 30, 0, 0], width: 256, height: 256)
  let list = drawn(["0 0 8 8 re f"]).list
  checkPicture(list, 3, "picture did not check before an expensive sweep", view)

block halves:
  var b = initDrawBuilder(PageBox)
  let
    paint = b.addPaint(Paint())
    path = b.square()
    outside = b.square(90)
  for i in 0 ..< 512:
    b.addItem(DrawItem(kind: dkFill, paint: paint, data: outside.int32))
  discard b.beginGroup(alpha = 0.5)
  b.addItem(DrawItem(kind: dkFill, paint: paint, data: path.int32))
  b.endGroup()
  let list = b.finish()
  let shown = list.shown([])
  let small = PictureView(toPixels: IdentityMatrix, width: 4, height: 4)
  expectStop("picture did not check between halves"):
    discard paintCanvas(
      list, PageImages(), shown, small, maxLayerBytes = 8, stop = stopAfter(76)
    )

block imageLoadAndPaint:
  var
    document = initPdfDocument()
    content: Content
  for i in 0 ..< 20:
    let image = document.addImage(1, 1, 3, char(i) & "\x80\xFF")
    content.image(image, (i * 2 + 1).float64, 1, 1, 1)
  document.addPage(PageSize(width: 100, height: 100), content)
  document.finish()
  var r = openPdf(document.take())
  let
    list = r.drawList(r.page(r.readPages, 0)).list
    shown = list.shown([])
  doAssert list.sources.len == 20
  var
    images: PageImages
    fresh: PageImages
  expectStop("load did not check at entry"):
    images.load(r, list, shown, PictureView(), stopAfter(1))
  expectStop("load did not check between images"):
    images.load(r, list, shown, View, stopAfter(6))
  for i in 0 ..< list.sources.len:
    doAssert (i in images) == (i < 4), "load retains only the completed images"
  expectStop("load did not check at completion"):
    images.load(r, list, shown, View, stopAfter(22))
  images.load(r, list, shown, View)
  fresh.load(r, list, shown, View)
  expectStop("picture did not check between images"):
    discard list.picture(images, shown, View, Pixels, stopAfter(3))
  let expected = list.picture(fresh, shown, View, Pixels)
  doAssert list.picture(images, shown, View, Pixels) == expected
  doAssert list.picture(images, shown, View, Pixels, stopAfter(int.high)) == expected

block softMaskContent:
  let
    marks = "0 0 4 4 re f ".repeat(257)
    mask =
      "<</Subtype/Form/BBox[0 0 4 4]/Group<</S/Transparency/CS/DeviceRGB>>/Length " &
      $marks.len & ">>stream\n" & marks & "\nendstream"
    bytes = pageFile(
      ["/M gs 1 0 0 rg 0 0 4 4 re f"],
      "<</ExtGState<</M<</SMask<</S/Alpha/G 8 0 R>>>>>>>>",
      [mask],
    )
  var r = openPdf(bytes)
  let page = r.page(r.readPages, 0)
  # Entry and the page stream account for the first two polls. The next two
  # are between operators of the mask, before the completion poll.
  expectStop("drawList did not keep checking operators in the soft mask"):
    discard r.drawList(page, stop = stopAfter(4))
  let
    list = r.drawList(page).list
    shown = list.shown([])
  doAssert list.items.len == 1 and list.partItems.len == 257

  # One poll at entry, two in each pass over the mask part, one at completion.
  checkPicture(list, 6, "picture did not check both passes over the soft mask")
  var images: PageImages
  # One poll at entry, two over the mask part and one at completion.
  expectStop("load did not check the contents of the soft mask"):
    images.load(r, list, shown, View, stop = stopAfter(4))
  images.load(r, list, shown, View)
  let expected = list.picture(shown, View, Pixels)
  doAssert expected.rgba[0 .. 3] == @[255'u8, 0, 0, 255]
  doAssert list.picture(images, shown, View, Pixels, stopAfter(int.high)) == expected
