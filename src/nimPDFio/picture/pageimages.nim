## Reads the images that a view of a page shows, and holds them for the pictures of it.
import std/[math, options, tables]
import ../[geometry, reader]
import ../draw/[list, readimage]
from ../objects import PdfError, PdfRef
from ./curves import Vec, linear

export planes

type
  PictureView* = object
    ## The page-to-pixel transform and the output dimensions in pixels.
    toPixels*: Matrix ## The origin is at the top left and y increases downwards.
    width*, height*: int

  Loaded = object ## What came of reading one source.
    image: ReducedImage
    isRead: bool
    halvings: int ## As it was asked for. The image can have fewer.
    refusal: string ## Why it could not be read, or not finer.

  PageImages* = object
    ## The images read for one page. The default value holds none.
    ##
    ## It holds no `ref`, so it may pass between threads. Any number of them may draw from one
    ## that no thread is changing: keep `load` apart from them with a lock.
    sources: Table[PdfRef, Loaded]
    count: ImageCount ## One for the page, however often a view changes.

func contains*(images: PageImages, id: PdfRef): bool =
  ## Whether the image that a source names by its `id` was read.
  result = false
  images.sources.withValue(id, loaded):
    result = loaded.isRead

func `[]`*(images: PageImages, id: PdfRef): lent ReducedImage =
  ## Borrows an image that was read. Its `faults` say what was worked around, such as a mask
  ## that is not used. Raises `KeyError` for any other.
  if id notin images:
    raise newException(KeyError, "image " & $id.num & " was not read")
  result = images.sources[id].image

func refusal*(images: PageImages, id: PdfRef): string =
  ## Why `load` could not read an image, in the words of the error. Empty when nothing was
  ## refused. When only a finer copy was refused, the coarser one is still held.
  result = ""
  images.sources.withValue(id, loaded):
    result = loaded.refusal

func pageUnder*(view: PictureView, list: DrawList, shown: openArray[bool]): Box =
  ## The part of the page under a view that is not empty, and a pixel around it. Raises
  ## `ValueError` for a transform without an inverse, and when rule values are missing.
  let inv = view.toPixels.inverse()
  if inv.isNone or shown.len < list.rules.len:
    raise newException(
      ValueError, "picture needs an invertible view and all visibility rules"
    )
  let
    x = view.width.float64 + 1
    y = view.height.float64 + 1
  result = box(
    [
      inv.get.apply(-1, -1),
      inv.get.apply(x, -1),
      inv.get.apply(-1, y),
      inv.get.apply(x, y),
    ]
  )

func hasColours*(list: DrawList, item: DrawItem): bool =
  ## Whether an image item names an image of the list that is no stencil. `picture` paints no
  ## other yet, so `load` need not read it.
  result = item.data in 0 ..< list.images.len.int32
  if result:
    result = not list.sources[list.images[item.data].image].isStencil

func halvingsFor(width, height: int, place, toPixels: Matrix): int =
  ## How often an image can be halved and still have 2 cells or more under each pixel of the
  ## picture, both ways.
  func length(x, y: float64): float64 =
    let side = toPixels.linear(Vec(x: x, y: y))
    hypot(side.x, side.y)

  var cells = min(
    width.float64 / length(place[0], place[1]),
    height.float64 / length(place[2], place[3]),
  )
  result = 0
  while result < MaxHalvings and cells >= 4:
    cells = cells / 2
    inc result

proc read(images: var PageImages, r: var PdfReader, source: DrawImage, halvings: int) =
  ## Reads a source unless a copy as fine as this is held, or it was refused before.
  var loaded = Loaded()
  discard images.sources.pop(source.id, loaded)
  if loaded.refusal == "" and (not loaded.isRead or loaded.halvings > halvings):
    try:
      loaded.image = r.readImage(source, halvings, images.count)
      loaded.isRead = true
      loaded.halvings = halvings
    except PdfError as error:
      loaded.refusal = error.msg
  images.sources[source.id] = move(loaded)

func needed(
    images: PageImages, list: DrawList, shown: openArray[bool], view: PictureView
): OrderedTable[int32, int] =
  ## The sources that a view shows, in the order of the page, and how often each can be
  ## halved for the largest of its places.
  result = initOrderedTable[int32, int]()
  for item in list.pick(shown, view.pageUnder(list, shown)):
    if item.kind == dkImage and list.hasColours(item):
      let
        place = list.images[item.data]
        source = list.sources[place.image]
      var (width, height) = (source.width.int, source.height.int)
      if source.id in images:
        width = images[source.id].colour.fullWidth
        height = images[source.id].colour.fullHeight
      let halvings = halvingsFor(width, height, place.m, view.toPixels)
      result[place.image] = min(halvings, result.getOrDefault(place.image, MaxHalvings))

proc load*(
    images: var PageImages,
    r: var PdfReader,
    list: DrawList,
    shown: openArray[bool],
    view: PictureView,
) =
  ## Reads the images of a page that a view shows and that are not held yet, or not as fine as
  ## the view needs. Call it before `picture`, with the reader that the list came from. Use
  ## one `PageImages` for each page, whose images count together towards `maxImageBytes`.
  ##
  ## Each source is read once, halved until 2 to 4 of its cells lie under a pixel where it is
  ## shown largest. So a view of a whole map holds little of it, and tiles of one view take
  ## one call for the view that holds them all. What is held stays until `images` goes.
  ## Stencils are not read, because `picture` does not paint them yet.
  ##
  ## An image that cannot be read is left out, and `refusal` says why. It is not tried again.
  ## Raises `ValueError` like `picture` for a view that cannot be drawn.
  if view.width > 0 and view.height > 0:
    # A JPEG can have another size than its dictionary says. The second round knows it, and
    # reads again what was halved too often.
    for round in 1 .. 2:
      for index, halvings in images.needed(list, shown, view):
        images.read(r, list.sources[index], halvings)
