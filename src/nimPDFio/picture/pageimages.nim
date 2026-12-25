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
    sides: PictureSides ## The picture that the cells are sized for.
    refusal: string ## Why it could not be read, or not finer.
    finest: PictureSides
      ## After a finer copy was refused: the sides of the one held then.

  PageImages* = object
    ## The images read for one page: of each a single copy, as fine as the view needs that
    ## `load` was last given. The default value holds none.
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
  ## refused. When only a finer copy was refused, the coarser one is still held, and is the
  ## finest that this image is read as from then on.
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

func sidesOf(place, toPixels: Matrix): PictureSides =
  ## How many pixels long the sides of an image are.
  func length(x, y: float64): float64 =
    let side = toPixels.linear(Vec(x: x, y: y))
    hypot(side.x, side.y)

  PictureSides(across: length(place[0], place[1]), down: length(place[2], place[3]))

func needsFiner(image: ReducedImage, sides, held: PictureSides): bool =
  ## Whether a picture of these sides needs smaller cells than one of the sides `held`, of
  ## the image or of its soft mask.
  func isFiner(plane: Plane): bool =
    plane.bytes.len > 0 and plane.halvingsFor(sides) < plane.halvingsFor(held)

  image.colour.isFiner or image.alpha.isFiner

proc read(
    images: var PageImages, r: var PdfReader, source: DrawImage, sides: PictureSides
) =
  ## Brings the one copy of a source to the size that a view asks for. A finer copy is read
  ## from the file. A coarser one is made of the copy that is held, without the file, and is
  ## byte for byte what reading would give. Nothing that was refused is asked for again.
  var loaded = Loaded()
  discard images.sources.pop(source.id, loaded)
  if loaded.isRead:
    var asked = sides
    if loaded.refusal != "" and loaded.image.needsFiner(sides, loaded.finest):
      asked = loaded.finest
    if loaded.image.needsFiner(asked, loaded.sides):
      try:
        loaded.image = r.readImage(source, asked, images.count)
        loaded.sides = asked
      except PdfError as error:
        loaded.refusal = error.msg
        loaded.finest = loaded.sides
    else:
      loaded.image.halve(asked)
      loaded.sides = asked
  elif loaded.refusal == "":
    try:
      loaded.image = r.readImage(source, sides, images.count)
      loaded.sides = sides
      loaded.isRead = true
    except PdfError as error:
      loaded.refusal = error.msg
  images.sources[source.id] = move(loaded)

func needed(
    list: DrawList, shown: openArray[bool], view: PictureView
): OrderedTable[int32, PictureSides] =
  ## The sources that a view shows, in the order of the page, and the longest sides that any
  ## of its places gives each.
  result = initOrderedTable[int32, PictureSides]()
  for item in list.pick(shown, view.pageUnder(list, shown)):
    if item.kind == dkImage and list.hasColours(item):
      let
        place = list.images[item.data]
        sides = place.m.sidesOf(view.toPixels)
        largest = result.getOrDefault(place.image)
      result[place.image] = PictureSides(
        across: max(sides.across, largest.across), down: max(sides.down, largest.down)
      )

proc load*(
    images: var PageImages,
    r: var PdfReader,
    list: DrawList,
    shown: openArray[bool],
    view: PictureView,
) =
  ## Sizes the images of a page for a view. Call it before `picture`, with the reader that
  ## the list came from, and give it the whole window, not a tile of it. Use one `PageImages`
  ## for each page, whose images count together towards `maxImageBytes`.
  ##
  ## Of each source that the view shows one copy is held, halved until 2 to 4 of its cells
  ## lie under a pixel where the view shows it largest. Its soft mask is held with it: one of
  ## another size than the image is halved by its own. An image that is not held, or not as
  ## fine, is read from the file. One that is held finer than this view needs is halved where
  ## it is, without the file: the cells, and so the picture, are byte for byte those of a
  ## `PageImages` that saw only this view. So a view from farther away reads nothing and
  ## paints as fast as a first one, moving the view at one size reads only what comes into
  ## it, and every view from nearer reads again. Images that the view does not show stay as
  ## they are until `images` goes. Stencils are not read, because `picture` does not paint
  ## them yet.
  ##
  ## An image that cannot be read is left out, and `refusal` says why. It is not tried again.
  ## A view without pixels reads nothing. Raises `ValueError` for a transform without an
  ## inverse, and when rule values are missing.
  if view.width > 0 and view.height > 0:
    for index, sides in list.needed(shown, view):
      images.read(r, list.sources[index], sides)
