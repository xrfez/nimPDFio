## Reads the images that a view of a page shows, and holds them for the pictures of it.
import std/[math, options, tables]
import ../[geometry, limits, reader]
import ../draw/[list, readimage]
from ../objects import PdfError
from ./curves import Vec, linear

export planes

type
  PictureView* = object
    ## The page-to-pixel transform and the output dimensions in pixels.
    toPixels*: Matrix ## The origin is at the top left and y increases downwards.
    width*, height*: int

  Loaded = object ## What came of reading one source.
    source: DrawImage ## What it was read from, to tell it from that of another list.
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
    ## An image is asked for by the index of its source in the `sources` of the list that
    ## `load` was last given. The index means nothing in another list.
    ##
    ## It holds no `ref`, so it may pass between threads. Any number of them may draw from one
    ## that no thread is changing: keep `load` apart from them with a lock.
    sources: Table[int, Loaded] ## By the index in the list.
    count: ImageCount ## One for the page, however often a view changes.

func contains*(images: PageImages, index: int): bool =
  ## Whether the image of the source at `index` was read.
  result = false
  images.sources.withValue(index, loaded):
    result = loaded.isRead

func `[]`*(images: PageImages, index: int): lent ReducedImage =
  ## Borrows the image of the source at `index`. Its `faults` say what was worked around,
  ## such as a mask that is not used. Raises `KeyError` when none was read, also for an
  ## index that the list does not have.
  if index notin images:
    raise newException(KeyError, "image " & $index & " was not read")
  result = images.sources[index].image

func refusal*(images: PageImages, index: int): string =
  ## Why `load` could not read the image of the source at `index`, in the words of the
  ## error. Empty when nothing was refused. When only a finer copy was refused, the coarser
  ## one is still held, and is the finest that this image is read as from then on.
  result = ""
  images.sources.withValue(index, loaded):
    result = loaded.refusal

func isHeldFor*(images: PageImages, list: DrawList, index: int32): bool =
  ## Whether the image held at `index` was read for the source that this list has there.
  result = false
  images.sources.withValue(index.int, loaded):
    result = loaded.isRead and loaded.source == list.sources[index]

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

proc forgetStrangers(images: var PageImages, list: DrawList) =
  ## Lets go of what was held for a source that this list does not have at the same place.
  var strangers: seq[int] = @[]
  for index, loaded in images.sources.mpairs:
    if index >= list.sources.len or loaded.source != list.sources[index]:
      strangers.add index
  for index in strangers:
    images.sources.del(index)

proc read(
    images: var PageImages,
    r: var PdfReader,
    list: DrawList,
    index: int32,
    sides: PictureSides,
) =
  ## Brings the one copy of a source to the size that a view asks for. A finer copy is read
  ## from the file. A coarser one is made of the copy that is held, without the file, and is
  ## byte for byte what reading would give. Nothing that was refused is asked for again.
  let source = list.sources[index]
  var loaded = Loaded(source: source)
  discard images.sources.pop(index.int, loaded)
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
  images.sources[index.int] = move(loaded)

proc needed(
    list: DrawList, shown: openArray[bool], view: PictureView, stop: PdfStop
): OrderedTable[int32, PictureSides] =
  ## The sources that a view shows, in the order of the page, and the longest sides that any
  ## of its places gives each.
  result = initOrderedTable[int32, PictureSides]()
  for item in list.pick(shown, view.pageUnder(list, shown), stop):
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
    stop: PdfStop = nil,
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
  ##
  ## What is held for a source that `list` does not have at the same place, with the same
  ## object number and size, is let go and read anew when it shows. So the list of the same
  ## page, built again, finds its images held. The lists of two files can name alike what
  ## is not alike: never use one `PageImages` for both.
  ##
  ## A view without pixels reads nothing. Raises `ValueError` for a transform without an
  ## inverse, and when rule values are missing.
  ## Asks `stop` on this thread. When it returns true, raises `PdfStoppedError`.
  ## One image runs to completion. Images already loaded can be used or loaded again.
  stop.checkStop()
  images.forgetStrangers(list)
  if view.width > 0 and view.height > 0:
    for index, sides in list.needed(shown, view, stop):
      stop.checkStop()
      images.read(r, list, index, sides)
    stop.checkStop()
