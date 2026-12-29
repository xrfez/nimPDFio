## With the held-budget checks removed, movingWindow keeps six images, recentlyShown
## drops an image just shown, and lowerLimit drops a visible copy or keeps an empty
## window's images. Without exact sizing, estimates leaves a gray image too coarse,
## coarseWindow uses the wrong number of halvings or keeps an offscreen copy, and
## smallestCopies holds more than one cell per image. Removing mask accounting or
## its correction breaks differentlySizedMask and stoppedMask. Removing refusal
## retention retries refused. Without extra halvings during decoding, packedSamples
## fails at maxDecodedStreamBytes. Without the between-read stop, interrupted completes
## the whole load. The coarseWindow tiles also check that all the images are painted.
## Planning a short mask by alpha.fullHeight instead of the rows its stream had leaves
## shortMask coarser after a move than a fresh PageImages: 3 halvings and 16 bytes,
## not 2 and 56.
## Making room after every read although nothing can be freed makes limitNothingFits look
## at 5,000 copies in its first load, not at most 100. Giving up making room after one try,
## also when it left the held copies within the limit, fails heldOutsideTheWindow.
## Symbol dictionaries that stay although they pass the limit, or go although they do not,
## fail sharedDictionaries.

import std/[assertions, importutils, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/draw/[build, list]
from nimPDFio/draw/readimage import bytes, globalsBytes
import nimPDFio/picture/picture
import nimPDFio/picture/pageimages {.all.}
from ./fuzz/fdocpages import fileOf
from ./fuzz/freadimage import streamObject
from ./timagejbig2generic import blank, info, region
from ./timagejbig2symbols import dictionary, segment, usual, word

const
  RGB = "/ColorSpace/DeviceRGB/BitsPerComponent 8"
  Gray = "/ColorSpace/DeviceGray/BitsPerComponent 8"
  Page = Box(x0: 0, y0: 0, x1: 1e6, y1: 1e6)
  Gap = 12

func strip(sources: openArray[DrawImage], side: int): DrawList =
  var builder = initDrawBuilder(Page)
  for i, source in sources:
    let
      x = float64(i * (side + Gap))
      m: Matrix = [side.float64, 0, 0, side.float64, x, 0]
    builder.addItem(
      DrawItem(
        kind: dkImage,
        box: Box(x0: x.float32, y0: 0, x1: (x + side.float64).float32, y1: side.float32),
        alpha: 1,
        data: builder.addImage(ImagePlace(image: builder.addSource(source), m: m)),
      )
    )
  result = builder.finish()

func setup(
    count, side: int, mask = "", unsupported = -1, rgb = true
): tuple[drawing: DrawList, pdf: string] =
  var
    bodies = @["<</Type/Catalog>>"]
    sources: seq[DrawImage] = @[]
  for i in 0 ..< count:
    var entries = if rgb: RGB else: Gray
    if i == unsupported:
      entries.add "/Filter/JPXDecode"
    if mask.len > 0 and i == 0:
      entries.add "/SMask " & $(count + 2) & " 0 R"
    bodies.add streamObject(
      entries, char(50 + i).repeat(side * side * (if rgb: 3 else: 1))
    )
    sources.add DrawImage(
      id: PdfRef(num: (i + 2).int32), width: side.int32, height: side.int32
    )
  if mask.len > 0:
    bodies.add mask
  result = (strip(sources, side), fileOf(bodies))

func window(side: int, first = 0, count = 1, zoom = 1.0): PictureView =
  PictureView(
    toPixels:
      [zoom, 0, 0, -zoom, -float64(first * (side + Gap)) * zoom, side.float64 * zoom],
    width: int(float64(count * (side + Gap) - Gap) * zoom),
    height: int(side.float64 * zoom),
  )

proc draw(
    drawing: DrawList, images: PageImages, shown: openArray[bool], view: PictureView
): Picture =
  drawing.picture(images, shown, view, view.width * view.height)

func held(images: PageImages, count: int): int =
  for i in 0 ..< count:
    if i in images:
      result += images[i].colour.bytes.len + images[i].alpha.bytes.len

func emptyFile(): string =
  fileOf(["<</Type/Catalog>>"])

proc passingFor(file: string, r: PdfReader): PdfReader =
  ## A reader of another file that `load` takes for `r`: what it shows of an image that
  ## this file lacks was held, not read. Given a reader of its own, `load` starts over.
  privateAccess(PdfReader)
  result = openPdf(file)
  result.opening = r.opening

block movingWindow:
  const
    Side = 1000
    Bytes = Side * Side * 3
    Budget = Bytes * 5
  let (drawing, pdf) = setup(20, Side)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    images: PageImages
  for first in 0 .. 18:
    images.load(r, drawing, shown, window(Side, first, 2), maxHeldBytes = Budget)
    doAssert images.held(20) == min(5, first + 2) * Bytes, "only excess images go"
    for i in first .. first + 1:
      doAssert i in images and not images.isCoarser(i), "the visible copies stay fine"
  doAssert 14 notin images and 15 in images
  doAssertRaises KeyError:
    discard images[14]
  var empty = emptyFile().passingFor(r)
  images.load(empty, drawing, shown, window(Side, 17, 2), maxHeldBytes = Budget)
  doAssert 17 in images and 18 in images, "a step back reads nothing"
  doAssert images.refusal(17) == "" and images.refusal(18) == ""

block recentlyShown:
  let (drawing, pdf) = setup(5, 16)
  let shown = drawing.shown([])
  const Bytes = 16 * 16 * 3
  var
    r = openPdf(pdf)
    images: PageImages
  for i in [0, 1, 2, 0]:
    images.load(r, drawing, shown, window(16, i), maxHeldBytes = Bytes * 3)
  doAssert images.held(5) == 3 * Bytes, "all that fit are held between views"
  images.load(r, drawing, shown, window(16, 3), maxHeldBytes = Bytes * 3)
  doAssert 0 in images and 2 in images and 3 in images, "keep the recently shown copies"
  doAssert 1 notin images and images.refusal(1) == "", "the least recent goes first"
  var empty = emptyFile().passingFor(r)
  images.load(empty, drawing, shown, window(16, 1), maxHeldBytes = Bytes * 3)
  doAssert images.refusal(1) != "", "an evicted copy is read again"

block lowerLimit:
  let (drawing, pdf) = setup(3, 16)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    empty = emptyFile().passingFor(r)
    images: PageImages
  for i in 0 .. 2:
    images.load(r, drawing, shown, window(16, i))
  images.load(empty, drawing, shown, window(16), maxHeldBytes = 768)
  doAssert 0 in images and images.refusal(0) == "" and images.held(3) == 768,
    "lowering the limit keeps a visible copy even if it is the oldest"
  images.load(empty, drawing, shown, PictureView(), maxHeldBytes = 0)
  doAssert images.held(3) == 0, "an empty window can release all its held images"

block estimates:
  let (drawing, pdf) = setup(2, 16, rgb = false)
  let (_, secondOnly) = setup(2, 16, unsupported = 0, rgb = false)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    missingFirst = secondOnly.passingFor(r)
    images: PageImages
  images.load(r, drawing, shown, window(16), maxHeldBytes = 512)
  images.load(missingFirst, drawing, shown, window(16, 0, 2), maxHeldBytes = 512)
  doAssert images.held(2) == 512 and images.refusal(0) == "",
    "an estimate cannot spoil a held copy"
  for i in 0 .. 1:
    doAssert not images.isCoarser(i) and images[i].colour.halvings == 0,
      "the exact layout fits at the requested size"

block coarseWindow:
  let (drawing, pdf) = setup(3, 32)
  let
    shown = drawing.shown([])
    near = window(32, 1, 2, zoom = 8)
    far = window(32, 1, 2, zoom = 0.125)
    bytes = 2 * 8 * 8 * 3
    budget = bytes + 3
  var
    r = openPdf(pdf)
    empty = emptyFile().passingFor(r)
    images: PageImages
  images.load(r, drawing, shown, window(32), maxHeldBytes = 3)
  images.load(r, drawing, shown, near, maxHeldBytes = budget)
  doAssert 0 notin images,
    "no offscreen image stays when the window needs extra halvings"
  doAssert images.held(3) == bytes, "use the smallest extra depth that fits"
  for i in 1 .. 2:
    doAssert images.isCoarser(i) and images[i].colour.halvings == 2,
      "halve both equally"
  let whole = drawing.draw(images, shown, near)
  doAssert whole.skipped[dkImage] == 0, "paint every visible image"
  for i in 0 .. 1:
    var tile = near
    tile.width = near.width div 2
    tile.toPixels[4] -= (i * tile.width).float64
    let drawn = drawing.draw(images, shown, tile)
    for y in 0 ..< tile.height:
      let
        part = y * tile.width * 4
        start = (y * near.width + i * tile.width) * 4
        size = tile.width * 4
      doAssert drawn.rgba.toOpenArray(part, part + size - 1) ==
        whole.rgba.toOpenArray(start, start + size - 1), "each tile matches the whole"
  images.load(empty, drawing, shown, near, maxHeldBytes = budget)
  doAssert images.refusal(1) == "" and drawing.draw(images, shown, near) == whole,
    "the same view and limit read nothing"
  images.load(empty, drawing, shown, far, maxHeldBytes = budget)
  doAssert not images.isCoarser(1) and images.refusal(1) == "",
    "a farther view needs less"
  var fresh: PageImages
  fresh.load(r, drawing, shown, far)
  doAssert drawing.draw(images, shown, far) == drawing.draw(fresh, shown, far)
  var probe = images
  probe.load(empty, drawing, shown, near)
  doAssert probe.refusal(1) != "", "sharpening a coarse copy reads it again"
  images.load(r, drawing, shown, near)
  doAssert images[1].colour.halvings == 0 and not images.isCoarser(1),
    "a larger limit sharpens"
  fresh = PageImages()
  fresh.load(r, drawing, shown, near, maxHeldBytes = int.high)
  doAssert drawing.draw(images, shown, near) == drawing.draw(fresh, shown, near)

block smallestCopies:
  let (drawing, pdf) = setup(2, 256)
  var
    r = openPdf(pdf)
    images: PageImages
  for budget in [1, 0, -1]:
    images.load(r, drawing, drawing.shown([]), window(256, 0, 2), maxHeldBytes = budget)
    doAssert images.held(2) == 6, "an impossible limit still keeps the smallest copies"
    for i in 0 .. 1:
      doAssert images.isCoarser(i) and images[i].colour.halvings == MaxHalvings
      doAssert images.refusal(i) == ""

block limitNothingFits:
  const Count = 50
  let (drawing, pdf) = setup(Count, 16)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    images: PageImages
  privateAccess(PageImages)
  for _ in 1 .. 2:
    let before = images.looked
    images.load(r, drawing, shown, window(16, 0, Count), maxHeldBytes = 0)
    doAssert images.looked - before <= 2 * Count,
      "made room after every read: " & $(images.looked - before) & " copies looked at"
    doAssert images.held(Count) == 3 * Count
    for i in 0 ..< Count:
      doAssert images.isCoarser(i) and images[i].colour.halvings == 4

block heldOutsideTheWindow:
  # The two copies of the window are planned before they are read again, and what is held
  # outside still has room after the first pass: it goes as the window's copies come back.
  let (drawing, pdf) = setup(4, 16)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    images: PageImages
    polls = 0
  images.load(r, drawing, shown, window(16, 0, 2), maxHeldBytes = 0)
  images.load(r, drawing, shown, window(16, 2, 2), maxHeldBytes = 0)
  proc stop(): bool {.gcsafe, raises: [].} =
    inc polls
    polls == 3

  doAssertRaises PdfStoppedError:
    images.load(r, drawing, shown, window(16, 0, 2), maxHeldBytes = 3, stop = stop)
  doAssert 0 in images and 1 notin images, "stopped between the two reads"
  doAssert 2 notin images and 3 notin images, "an outside copy stayed over the limit"

block packedSamples:
  let
    source = DrawImage(id: PdfRef(num: 2), width: 32, height: 32)
    drawing = strip([source], 32)
    packed =
      streamObject("/ColorSpace/DeviceGray/BitsPerComponent 1", '\xF0'.repeat(128))
  var
    r = openPdf(
      fileOf(["<</Type/Catalog>>", packed]), PdfLimits(maxDecodedStreamBytes: 256)
    )
    images: PageImages
  images.load(r, drawing, drawing.shown([]), window(32), maxHeldBytes = 256)
  doAssert 0 in images and images.refusal(0) == "" and images.held(1) == 256,
    "budgeted halvings happen before allocating the decoded plane"

block sharedDictionaries:
  # Two pages of one image each, with the same dictionaries.
  const Side = 32
  let
    letters = dictionary(1, word)
    scan = info(Side, Side) & segment(38, 2, blank(Side, Side, 1).region(usual(0)))
    entries =
      "/ColorSpace/DeviceGray/BitsPerComponent 1/Filter/JBIG2Decode" &
      "/DecodeParms<</JBIG2Globals 4 0 R>>"
    page = streamObject(entries, scan)
    file = fileOf(["<</Type/Catalog>>", page, page, streamObject("", letters)])
    view = window(Side)
  var pages: seq[DrawList] = @[]
  for num in [2, 3]:
    pages.add strip(
      [DrawImage(id: PdfRef(num: int32(num)), width: Side, height: Side)], Side
    )
  privateAccess(PageImages)
  var
    r = openPdf(file)
    images: PageImages
  images.load(r, pages[0], pages[0].shown([]), view)
  let size = images.count.globalsBytes
  doAssert 0 in images and size > letters.len, "held after the load"
  let before = images.count.bytes
  images.load(r, pages[1], pages[1].shown([]), view)
  doAssert 0 in images and images[0].faults == {}
  # The bytes of its rows, and one for every 8 pixels decoded.
  doAssert images.count.bytes - before == 2 * Side * Side div 8,
    "not decoded for the next page"
  # They only take what the images leave of the limit.
  for (limit, held) in [(Side * Side + size, size), (Side * Side + size - 1, 0)]:
    images = PageImages()
    images.load(r, pages[0], pages[0].shown([]), view, maxHeldBytes = limit)
    doAssert images.count.globalsBytes == held, $limit
    doAssert images.held(1) == Side * Side and not images.isCoarser(0),
      "the image stays"
  # Also when the load ends early.
  images = PageImages()
  images.load(r, pages[0], pages[0].shown([]), view)
  var polls = 0
  proc stop(): bool {.gcsafe, raises: [].} =
    inc polls
    polls == 2

  doAssertRaises PdfStoppedError:
    images.load(r, pages[0], pages[0].shown([]), view, maxHeldBytes = 0, stop = stop)
  doAssert images.count.globalsBytes == 0, "a stop left them past the limit"

block refused:
  let (drawing, pdf) = setup(3, 16, unsupported = 0)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    images: PageImages
  images.load(r, drawing, shown, window(16, 0, 2), maxHeldBytes = 768)
  let refusal = images.refusal(0)
  doAssert refusal.len > 0 and 0 notin images and not images.isCoarser(0)
  doAssert images.held(3) == 768, "a refusal costs no held bytes"
  images.load(r, drawing, shown, window(16, 2), maxHeldBytes = 768)
  doAssert 1 notin images and images.refusal(0) == refusal
  var empty = emptyFile().passingFor(r)
  images.load(empty, drawing, shown, window(16), maxHeldBytes = 768)
  doAssert images.refusal(0) == refusal, "a refusal is never retried"

block manyMoves:
  let (drawing, pdf) = setup(10, 16)
  let shown = drawing.shown([])
  const Bytes = 16 * 16 * 3
  var
    r = openPdf(pdf, PdfLimits(maxImageBytes: 10 * Bytes))
    images: PageImages
  for move in 0 ..< 1000:
    let i = move mod 10
    images.load(r, drawing, shown, window(16, i), maxHeldBytes = Bytes)
    doAssert i in images and images.refusal(i) == "",
      "revisits count the same unpacked bytes"
    doAssert images.held(10) == Bytes

block differentlySizedMask:
  let mask = streamObject(Gray & "/Width 64/Height 48", '\x99'.repeat(64 * 48))
  let (drawing, pdf) = setup(1, 16, mask = mask)
  let
    shown = drawing.shown([])
    view = window(16)
  var
    r = openPdf(pdf, PdfLimits(maxImageBytes: 16 * 16 * 3 + 64 * 48))
    empty = emptyFile().passingFor(r)
    images: PageImages
  images.load(r, drawing, shown, view, maxHeldBytes = 250)
  doAssert images.held(1) == 240, "count the differently sized mask alongside colour"
  doAssert images.isCoarser(0) and images[0].colour.halvings == 2
  doAssert images[0].alpha.halvings == 2 and images[0].alpha.width == 16
  images.load(empty, drawing, shown, view, maxHeldBytes = 250)
  doAssert images.refusal(0) == "" and images.held(1) == 240,
    "known mask size is reused"
  images.load(r, drawing, shown, view)
  doAssert not images.isCoarser(0) and images[0].alpha.width == 64

block maskEviction:
  let mask = streamObject(Gray & "/Width 64/Height 48", '\x99'.repeat(64 * 48))
  let (drawing, pdf) = setup(2, 16, mask = mask)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    images: PageImages
  images.load(r, drawing, shown, window(16), maxHeldBytes = 3840)
  doAssert images.held(2) == 3840
  images.load(r, drawing, shown, window(16, 1), maxHeldBytes = 3840)
  doAssert 0 notin images and images.held(2) == 768,
    "an offscreen mask costs held bytes"

block stoppedMask:
  let mask = streamObject(Gray & "/Width 64/Height 48", '\x99'.repeat(64 * 48))
  let (drawing, pdf) = setup(2, 16, mask = mask)
  let shown = drawing.shown([])
  var
    r = openPdf(pdf)
    images: PageImages
    polls = 0
  proc stop(): bool {.gcsafe, raises: [].} =
    inc polls
    polls == 3

  doAssertRaises PdfStoppedError:
    images.load(r, drawing, shown, window(16, 0, 2), maxHeldBytes = 400, stop = stop)
  doAssert 0 in images and 1 notin images and images.held(2) == 240,
    "a completed mask is budgeted before asking to stop"

block interrupted:
  let (drawing, pdf) = setup(5, 16)
  let
    shown = drawing.shown([])
    view = window(16, 0, 4)
  var
    r = openPdf(pdf)
    images, fresh: PageImages
    polls = 0
  images.load(r, drawing, shown, window(16, 4))
  proc stop(): bool {.gcsafe, raises: [].} =
    inc polls
    polls == 4

  doAssertRaises PdfStoppedError:
    images.load(r, drawing, shown, view, maxHeldBytes = 4 * 192, stop = stop)
  doAssert 0 in images and 1 in images and 2 notin images, "keep only completed reads"
  doAssert images.held(5) <= 4 * 192, "the completed part respects the limit"
  images.load(r, drawing, shown, view, maxHeldBytes = 4 * 192)
  fresh.load(r, drawing, shown, view, maxHeldBytes = 4 * 192)
  doAssert 4 notin images and
    drawing.draw(images, shown, view) == drawing.draw(fresh, shown, view),
    "a retry completes the same window"

block otherLists:
  let (drawing, pdf) = setup(3, 16)
  let again = strip(drawing.sources, 16)
  let other = strip([drawing.sources[2], drawing.sources[1]], 16)
  let view = window(16, 0, 2)
  var
    r = openPdf(pdf)
    empty = emptyFile().passingFor(r)
    images, fresh: PageImages
  images.load(r, drawing, drawing.shown([]), view, maxHeldBytes = 384)
  images.load(empty, again, again.shown([]), view, maxHeldBytes = 384)
  doAssert images.refusal(0) == "" and images.isCoarser(0),
    "a rebuilt list reuses its copy"
  doAssert other.draw(images, other.shown([]), view).skipped[dkImage] == 1
  images.load(r, other, other.shown([]), view, maxHeldBytes = 384)
  fresh.load(r, other, other.shown([]), view, maxHeldBytes = 384)
  doAssert images[0] == fresh[0] and images.held(3) == 384, "replace a different source"

block shortMask:
  let mask = streamObject(Gray & "/Width 32/Height 24", '\x99'.repeat(32 * 3))
  let (drawing, pdf) = setup(2, 16, mask = mask)
  let
    shown = drawing.shown([])
    near = window(16)
    away = window(16, 1)
  var
    r = openPdf(pdf)
    images, fresh, halved, tight: PageImages
  fresh.load(r, drawing, shown, near, maxHeldBytes = 80)
  doAssert fresh[0].colour.halvings == 2 and fresh[0].alpha.halvings == 2 and
    fresh[0].colour.bytes.len + fresh[0].alpha.bytes.len == 56,
    "a fresh load holds 2 halvings and 56 bytes"
  halved.load(r, drawing, shown, near, maxHeldBytes = 1000)
  halved.load(r, drawing, shown, near, maxHeldBytes = 80)
  doAssert halved[0] == fresh[0], "halving a short mask matches a fresh load"
  images.load(r, drawing, shown, near, maxHeldBytes = 80)
  images.load(r, drawing, shown, away, maxHeldBytes = 80)
  doAssert 0 notin images, "moving away lets the short mask go"
  images.load(r, drawing, shown, near, maxHeldBytes = 80)
  doAssert 0 in images and images[0].colour.halvings == 2 and
    images[0].alpha.halvings == 2 and
    images[0].colour.bytes.len + images[0].alpha.bytes.len == 56 and
    images[0] == fresh[0],
    "coming back holds 2 halvings and 56 bytes, the same planes as a fresh load"
  images.load(r, drawing, shown, near, maxHeldBytes = 20)
  tight.load(r, drawing, shown, near, maxHeldBytes = 20)
  doAssert images[0] == tight[0], "a tighter limit coarsens to the fresh copy"
  images.load(r, drawing, shown, near, maxHeldBytes = 80)
  doAssert images[0] == fresh[0], "raising the limit restores the fresh planes"
