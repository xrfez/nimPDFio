## One `PageImages`, or one `ImageCount`, given the pages of two readers. Without the reader
## in what `load` compares, twoFiles and the last two loads of twoBooks paint the second
## file with the image or the letters of the first. Without it in what `readImage` compares
## for `/JBIG2Globals`, twoBooks decodes the second file with the letters of the first. If
## `load` started over for every call, onePage would decode the letters twice and read its
## image again. openedTwice: a file opened again shows the same, held as the new reader's;
## that it is read again is what twoFiles shows, as no reader is told from one of its bytes.
## Removed alone, each fails this file: `forgetOtherReader`, and `openPdf` giving no mark,
## paint the second file with the image of the first; `readImage` without `startFor` decodes
## the second file with the letters of the first and keeps the count of its images, as
## twoCounts shows; `startFor` starting anew each time decodes the letters of one file again.
import std/[assertions, importutils, strutils]
import nimPDFio/[geometry, objects, reader]
import nimPDFio/draw/[build, list, readimage]
import nimPDFio/picture/picture
import nimPDFio/picture/pageimages {.all.}
import ./timagejbig2text
from ./fuzz/fdocpages import fileOf
from ./fuzz/freadimage import streamObject
from ./timagejbig2generic import info
from ./timagejbig2symbols import dictionary, letters, segment

const
  Side = 16
  Width = 60
  Height = 40
  Upright = Layout(corner: 1)
  Line = [(0, 1, 2), (1, 7, 2), (2, 17, 2), (3, 27, 2), (4, 29, 16), (0, 3, 30)]
  Sizes = [(5, 7), (9, 7), (8, 7), (1, 12), (30, 12), (17, 40)] ## Of the letters.
  Scan =
    "/ColorSpace/DeviceGray/BitsPerComponent 1/Filter/JBIG2Decode" &
    "/DecodeParms<</JBIG2Globals 4 0 R>>"

func pageOf(source: DrawImage): DrawList =
  var builder = initDrawBuilder(Box(x0: 0, y0: 0, x1: 1e6, y1: 1e6))
  let
    (w, h) = (source.width.float64, source.height.float64)
    place = ImagePlace(image: builder.addSource(source), m: [w, 0, 0, h, 0, 0])
  builder.addItem(
    DrawItem(
      kind: dkImage,
      box: Box(x0: 0, y0: 0, x1: w.float32, y1: h.float32),
      alpha: 1,
      data: builder.addImage(place),
    )
  )
  result = builder.finish()

func viewOf(source: DrawImage): PictureView =
  PictureView(
    toPixels: [1.0, 0, 0, -1, 0, source.height.float64],
    width: source.width,
    height: source.height,
  )

proc shownBy(images: var PageImages, r: var PdfReader, page: DrawList): seq[byte] =
  let view = page.sources[0].viewOf
  images.load(r, page, page.shown([]), view)
  result = page.picture(images, page.shown([]), view, view.width * view.height).rgba

func plain(fill: char, side = Side): string =
  fileOf(
    [
      "<</Type/Catalog>>",
      streamObject(
        "/ColorSpace/DeviceGray/BitsPerComponent 8", fill.repeat(side * side)
      ),
    ]
  )

proc book(seed: int): string =
  ## Two pages, objects 2 and 3, that write a line with the letters of object 4.
  let
    shapes = letters(seed, Sizes)
    text = segment(
      6,
      2,
      Upright.textHeader(Width, Height, Line.len) & Upright.encodeText(shapes, Line),
      @[1],
    )
    page = streamObject(Scan, info(Width, Height) & text)
  fileOf(["<</Type/Catalog>>", page, page, streamObject("", dictionary(1, shapes))])

func scanAt(num: int): DrawImage =
  DrawImage(id: PdfRef(num: int32(num)), width: Width, height: Height)

block twoFiles:
  let
    (dark, light) = (plain('\x20'), plain('\xE0'))
    page = pageOf(DrawImage(id: PdfRef(num: 2), width: Side, height: Side))
  doAssert dark.len == light.len, "the files differ in their samples alone"
  var
    first = openPdf(dark)
    second = openPdf(light)
    images, alone: PageImages
  let
    darkShown = images.shownBy(first, page)
    lightShown = images.shownBy(second, page)
  doAssert darkShown != alone.shownBy(second, page), "the test needs two pictures"
  doAssert lightShown == alone.shownBy(second, page),
    "the second file is painted with the image of the first"
  doAssert images.shownBy(first, page) == darkShown,
    "and the first with that of the second"

block twoBooks:
  var
    first = openPdf(book(1))
    second = openPdf(book(2))
  # The count alone, as `readImage` is given it.
  var count, fresh: ImageCount
  let
    one = first.readImage(scanAt(2), 0, count)
    other = second.readImage(scanAt(2), 0, count)
    wanted = second.readImage(scanAt(2), 0, fresh)
  doAssert one.colour.bytes != wanted.colour.bytes, "the test needs two pictures"
  doAssert other.colour.bytes == wanted.colour.bytes,
    "readImage decodes the second file with the letters of the first"
  # Another image number, so that `load` lets go of the image and only the letters stay.
  var images, alone: PageImages
  let (pageTwo, pageThree) = (pageOf(scanAt(2)), pageOf(scanAt(3)))
  discard images.shownBy(first, pageTwo)
  doAssert images.shownBy(second, pageThree) == alone.shownBy(second, pageThree),
    "load paints the second file with the letters of the first"
  # The same image number: image and letters.
  discard images.shownBy(first, pageTwo)
  alone = PageImages()
  doAssert images.shownBy(second, pageTwo) == alone.shownBy(second, pageTwo),
    "load paints the second file with the page of the first"

block twoCounts:
  # The same image number in both files, the second image the smaller.
  var
    first = openPdf(plain('\x20'))
    second = openPdf(plain('\x20', Side div 2))
    count, fresh: ImageCount
  func imageAt(side: int): DrawImage =
    DrawImage(id: PdfRef(num: 2), width: int32(side), height: int32(side))

  discard first.readImage(imageAt(Side), 0, count)
  discard second.readImage(imageAt(Side div 2), 0, count)
  discard second.readImage(imageAt(Side div 2), 0, fresh)
  doAssert count.bytes == fresh.bytes,
    "the count of the first file stays: " & $count.bytes & " bytes"

block openedTwice:
  privateAccess(PageImages)
  let
    file = book(1)
    page = pageOf(scanAt(2))
  var
    first = openPdf(file)
    second = openPdf(file)
    images, alone: PageImages
  let shown = images.shownBy(first, page)
  doAssert images.shownBy(second, page) == shown, "another picture"
  doAssert images.opening == second.opening, "held as that of the first reader"

block onePage:
  # Two pages of one reader: the letters are decoded once.
  privateAccess(PageImages)
  var
    r = openPdf(book(1))
    images, alone: PageImages
  let (pageTwo, pageThree) = (pageOf(scanAt(2)), pageOf(scanAt(3)))
  discard images.shownBy(r, pageTwo)
  let
    letters = images.count.globalsBytes
    before = images.count.bytes
  doAssert letters > 0
  let shown = images.shownBy(r, pageThree)
  # What a page counts: its rows, and a byte for every 8 pixels of it and of the letters put
  # on it.
  var pixels = Width * Height
  for (number, _, _) in Line:
    pixels += Sizes[number][0] * Sizes[number][1]
  doAssert images.count.bytes - before == (Width + 7) div 8 * Height + (pixels + 7) div 8,
    "the letters were decoded again"
  doAssert images.count.globalsBytes == letters, "the letters are not held"
  doAssert shown == alone.shownBy(r, pageThree), "another picture"
  # The same page again reads nothing: a reader without the image that passes for `r`.
  privateAccess(PdfReader)
  var empty = openPdf(fileOf(["<</Type/Catalog>>"]))
  empty.opening = r.opening
  doAssert images.shownBy(empty, pageThree) == shown,
    "the same view read the image again"

block firstReader:
  # A default holder has opening 0, which no reader has. The first reader must not be
  # skipped, or the picture and the letters are lost.
  let page = pageOf(DrawImage(id: PdfRef(num: 2), width: Side, height: Side))
  var
    r = openPdf(plain('\x40'))
    images, alone: PageImages
  doAssert images.shownBy(r, page) == alone.shownBy(r, page),
    "a default list lost the first"
  var
    reader = openPdf(book(3))
    count, fresh: ImageCount
  doAssert reader.readImage(scanAt(2), 0, count).colour.bytes ==
    reader.readImage(scanAt(2), 0, fresh).colour.bytes,
    "a default count lost the letters of the first"

block moved:
  # A move keeps the number, also onto another thread. The reader cannot be copied, so the
  # thread is given its address.
  var r = openPdf(plain('\x20'))
  let mark = r.opening
  doAssert mark != 0
  var gone = move(r)
  doAssert gone.opening == mark
  doAssert r.opening == 0
  when compileOption("threads"):
    type Seen = object
      reader: ptr PdfReader
      mark: uint64

    proc look(job: ptr Seen) {.thread.} =
      job.mark = job.reader[].opening

    var
      job = Seen(reader: addr gone)
      worker: Thread[ptr Seen]
    createThread(worker, look, addr job)
    joinThread(worker)
    doAssert job.mark == mark
