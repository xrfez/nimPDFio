## Lists the images of the pages of a file, each with the places where a page paints it.

import std/[math, sets]
import ./[geometry, limits, objects, reader]
import ./doc/[layers, pages]
import ./draw/[interpret, list]
from ./draw/pieces import bounded

type
  ImageUse* = object ## One time that a page paints an image.
    quad*: Quad
      ## The corners on the page, in order: bottom left, bottom right, top right and top
      ## left. The top left corner of the image is the fourth, `quad[3]`, not the first,
      ## however the page turns or mirrors it. Those of a text have the same order. A
      ## corner too far out for a `float32` lies at the end of its range.
    width*, height*: float
      ## The lengths of its bottom and its left side in points of 1/72 inch, with the
      ## `userUnit` of the page counted in.
    shown*: bool ## False in a layer that the file switches off at first.

  PdfImage* = object ## An image of a file, and where one page paints it.
    id*: PdfRef ## Its object, the same on every page that paints it.
    width*, height*: int ## In pixels, as its dictionary says, 0 where that is unusable.
    isStencil*: bool ## It has no colours, and says where the colour in force is painted.
    repeated*: bool
      ## An earlier page of the same loop had it. Only `pageImages` sets it.
    uses*: seq[ImageUse] ## In the order of painting, at least one.

  ImageNoteKind* = enum ## What a list of images lacks. `$` gives words for a user.
    inInline =
      "images that stand in the content itself or have an impossible size, not listed"
    inPattern = "things painted with a pattern, which may hold images"
    inSkipped =
      "forms and streams of content that cannot be unpacked, which may hold images"

  ImageNote* = object ## One kind of note and how often it holds.
    kind*: ImageNoteKind
    count*: int

  ImageList* = object ## The images of one page. Nothing in it refers to the reader.
    page*: int = -1
      ## Counted from 0, as in `page(r, pages, i)`, or -1 where it is not known.
    images*: seq[PdfImage]
      ## Each once, in the order in which the page first paints them.
    notes*: seq[ImageNote] ## Each kind at most once, in the order of `ImageNoteKind`.
    failed*: string
      ## Why the page could not be read, empty when it could. Only `pageImages` sets it.

func useOf(m: Matrix, userUnit: float, shown: bool): ImageUse =
  ## The unit square, which every image fills, as `m` lays it on the page.
  func corner(x, y: float): Point =
    Point(
      x: bounded(m[0] * x + m[2] * y + m[4]), y: bounded(m[1] * x + m[3] * y + m[5])
    )

  ImageUse(
    quad: [corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)],
    width: hypot(m[0], m[1]) * userUnit,
    height: hypot(m[2], m[3]) * userUnit,
    shown: shown,
  )

proc imagesOf(
    l: DrawList, layers: PdfLayers, userUnit: float, patterned: var int, stop: PdfStop
): seq[PdfImage] =
  ## Adds to `patterned` the stencils that a pattern paints, which `drawList` has no note
  ## for.
  let shown = l.shown(layers.states)
  var places = newSeq[int](l.sources.len) # In the result, from 1. 0 for none yet.
  result = @[]
  for i, item in l.items:
    stop.checkStop(i)
    if item.kind == dkImage:
      let
        placed = l.images[item.data]
        source = l.sources[placed.image]
      if source.isStencil and item.paint < 0:
        inc patterned
      if places[placed.image] == 0:
        result.add PdfImage(
          id: source.id,
          width: source.width,
          height: source.height,
          isStencil: source.isStencil,
        )
        places[placed.image] = result.len
      result[places[placed.image] - 1].uses.add useOf(
        placed.m, userUnit, shown[item.vis.int]
      )

func notesOf(notes: openArray[DrawNote], patterned: int): seq[ImageNote] =
  var counts: array[ImageNoteKind, int] =
    [inInline: 0, inPattern: patterned, inSkipped: 0]
  for note in notes:
    case note.feature
    of dfImage:
      counts[inInline] += note.count
    of dfPattern:
      counts[inPattern] += note.count
    of dfContent:
      counts[inSkipped] += note.count
    else:
      discard
  result = @[]
  for kind, count in counts:
    if count > 0:
      result.add ImageNote(kind: kind, count: count)

proc listed(
    r: var PdfReader, page: PdfPage, layers: PdfLayers, stop: PdfStop
): ImageList =
  let drawing = r.drawList(page, layers, stop = stop)
  var patterned = 0
  result =
    ImageList(images: drawing.list.imagesOf(layers, page.userUnit, patterned, stop))
  result.notes = drawing.notes.notesOf(patterned)

proc images*(r: var PdfReader, page: PdfPage, stop: PdfStop = nil): ImageList =
  ## The images that a page paints, each once, with every place where it paints it: in its
  ## content, in its forms, and in the annotations that show on the screen. An image in a
  ## layer that is switched off is there too, with `shown` false, and so is one that a clip
  ## or the edge of the page cuts away. No image is unpacked. `page` must come from the
  ## same reader.
  ##
  ## `notes` counts what may hold images that are not listed. `inSkipped` counts each
  ## stream of content and each form that cannot be unpacked, the look of an annotation
  ## among them, which may hold images or not. It counts nothing that hides no image: an
  ## annotation without a look for its state, or with one that has no place on the page, a
  ## form that draws itself, whose images are listed, and a damaged operator, as a `Do` of
  ## a wrong `/Subtype` is. `drawList` of `nimPDFio/draw/interpret` tells of those. A
  ## stream whose data is cut or damaged is used as far as it unpacks, and `notes` of the
  ## reader says so.
  ##
  ## No note tells of these: an image that the page names and does not paint, an image
  ## object whose matrix has no inverse, as when it has no width on the page (one in the
  ## content itself counts as `inInline` even then), the soft mask of an image, an image
  ## object that the content of a soft mask paints, and what is in the letters of a Type 3
  ## font. The masks and letters shape what the page shows and are no pictures on it.
  ##
  ## `page` of the result is found by the page's `id`: of a page that is listed twice it is
  ## the first, and it is -1 for one that has no object of its own.
  ##
  ## Looks through all pages of the file for its layers each time. `pageImages` does so
  ## once.
  ##
  ## Every error is a `PdfError`: `PdfLimitError` when the page passes a limit, and
  ## `PdfStoppedError` when `stop` returns true.
  result = r.listed(page, r.layers, stop)
  result.page = r.readPages.find(page.id)

proc readImages(
    r: var PdfReader, pages: PdfPages, i: int, layers: PdfLayers, stop: PdfStop
): ImageList =
  try:
    result = r.listed(r.page(pages, i), layers, stop)
  except PdfLimitError:
    raise
  except PdfStoppedError:
    raise # Not joined with the one above: `Exception` would be inferred then.
  except PdfError as error:
    result = ImageList(failed: error.msg)
  result.page = i

iterator pageImages*(r: var PdfReader, stop: PdfStop = nil): ImageList =
  ## The images of each page in turn, as `images` gives them, holding the list of one page
  ## at a time. An image that an earlier page of the same loop had comes again with
  ## `repeated`: a loop that passes over those meets each image of the file once.
  ##
  ## A page that cannot be read comes without images and says why in `failed`, and the next
  ## one follows. A passed limit and a `stop` that returns true end the loop with
  ## `PdfLimitError` and `PdfStoppedError`. `stop` is not asked while the pages and layers
  ## of the file are listed, before the first page.
  let
    pages = r.readPages
    layers = r.layers
  var seen = initHashSet[PdfRef]()
  for i in 0 ..< pages.pageCount:
    var page = r.readImages(pages, i, layers, stop)
    for image in page.images.mitems:
      image.repeated = seen.containsOrIncl(image.id)
    yield page
