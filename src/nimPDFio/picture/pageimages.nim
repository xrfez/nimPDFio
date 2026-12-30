## Reads the images that a view of a page shows, and holds them for the pictures of it.
import std/[algorithm, math, options, sets, tables]
import ../[geometry, limits, reader]
import ../draw/[list, readimage]
from ../objects import PdfError
from ../doc/pages import PdfPage, toPixels
from ./curves import Vec, linear
from ./imagerows import mainPlane
from ./stroke import ThinLines

export planes, ThinLines

type
  PictureView* = object
    ## The page-to-pixel transform and the output dimensions in pixels.
    toPixels*: Matrix ## The origin is at the top left and y increases downwards.
    width*, height*: int
    thinLines*: ThinLines ## How strongly `picture` paints lines less than a pixel wide.

  PictureTile* = object
    ## A part of a picture, in pixels from the top left corner of the whole.
    left*, top*, width*, height*: int

  ImageView = object
    sides: PictureSides
    extra: int ## Halvings beyond what each plane needs for these sides.

  Loaded = object ## What came of reading one source.
    source: DrawImage ## What it was read from, to tell it from that of another list.
    image: ReducedImage
    isRead, coarser, sizeMatches: bool
    lastShown: uint64
    sizedFor: ImageView ## The view used to size the held planes.
    refusal: string ## Why it could not be read, or not finer.
    finest: ImageView ## After a finer copy was refused: the sides of the one held then.

  PageImages* = object
    ## The images read for one page, at most one copy of each source. The default value
    ## holds none.
    ##
    ## An image is asked for by the index of its source in the `sources` of the list that
    ## `load` was last given. The index means nothing in another list.
    ##
    ## It holds no `ref`, so it may pass between threads. Any number of them may draw from one
    ## that no thread is changing: keep `load` apart from them with a lock.
    sources: Table[int, Loaded] ## By the index in the list.
    opening: uint64
      ## The reader the sources were loaded for. 0 is a default, which no reader has.
    count: ImageCount
      ## One for the page, however often a view changes. It holds the dictionaries that JBIG2
      ## images share.
    heldBytes: int64
    visit: uint64
    looked: int ## Copies looked at to make room: the cost that tests bound.

  ShownImages = OrderedTable[int32, PictureSides]

  HeldBudget = object
    limit: int64
    estimated: int
      ## Includes dictionary dimensions of sources that have never been read.
    confirmed: int ## Uses the layouts revealed by reads.
    listed: bool
    isSpent: bool ## Making room again would free nothing.
    outside: seq[tuple[visit: uint64, index: int]]

func initPictureView*(
    page: PdfPage, scale = 1.0, tile = none(PictureTile), thinLines = tlVisible
): PictureView =
  ## Returns the view of a page as a viewer shows it, `scale` pixels a point, through
  ## `page.toPixels`. Its width and height are those of the turned crop box, rounded up to
  ## whole pixels; what is less than a millionth of a pixel over does not count. With a
  ## `tile` the view is that part of the whole, which may be smaller than the page and may
  ## reach beyond it. Call `load` once each time the window changes, with its view, itself a
  ## tile, then paint that window's tiles from the same images: not the whole page, and not
  ## each tile. `thinLines` says how strongly `picture` paints lines less than a pixel wide.
  ## Raises `ValueError` as `toPixels` does, and when a side of the whole has more than
  ## `int32.high` pixels.
  let
    m = page.toPixels(scale)
    across = page.cropBox.right - page.cropBox.left
    up = page.cropBox.top - page.cropBox.bottom
    width = abs(m[0] * across + m[2] * up)
    height = abs(m[1] * across + m[3] * up)
  if not (width <= int32.high.float64 and height <= int32.high.float64):
    raise newException(ValueError, "picture dimensions exceed the pixel or byte limit")
  # The products are rounded, and that must not add a column or a row.
  result = PictureView(
    toPixels: m,
    width: int(ceil(width - 1e-6)),
    height: int(ceil(height - 1e-6)),
    thinLines: thinLines,
  )
  if tile.isSome:
    let part = tile.get
    result.toPixels[4] -= part.left.float64
    result.toPixels[5] -= part.top.float64
    result.width = part.width
    result.height = part.height

func contains*(images: PageImages, index: int): bool =
  ## Whether the image of the source at `index` is held.
  result = false
  images.sources.withValue(index, loaded):
    result = loaded.isRead

func `[]`*(images: PageImages, index: int): lent ReducedImage =
  ## Borrows the image of the source at `index`. Its `faults` say what was worked around,
  ## such as a mask that is not used. Raises `KeyError` when none was read, also for an
  ## index that the list does not have or whose image was evicted.
  if index notin images:
    raise newException(KeyError, "image " & $index & " was not read")
  result = images.sources[index].image

func refusal*(images: PageImages, index: int): string =
  ## Why `load` could not read the image of the source at `index`, in the words of the
  ## error. Empty when nothing was refused. After a finer copy is refused, later reads
  ## are capped at the quality already held.
  result = ""
  images.sources.withValue(index, loaded):
    result = loaded.refusal

func isCoarser*(images: PageImages, index: int): bool =
  ## Whether the image at `index` is held with extra halvings from the memory limit.
  ## Returns false for an image that is absent or refused entirely.
  result = false
  images.sources.withValue(index, loaded):
    result = loaded.isRead and loaded.coarser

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

func isPaintable*(list: DrawList, item: DrawItem): bool =
  ## Whether an image item names an image of the list, and for a stencil the one colour to
  ## paint it with. `picture` paints none with a pattern yet, so `load` need not read it.
  result = item.data in 0 ..< list.images.len.int32
  if result and list.sources[list.images[item.data].image].isStencil:
    result = item.paint in 0 ..< list.paints.len.int32
    if result:
      result = list.paints[item.paint].kind == pkColour

func sidesOf(place, toPixels: Matrix): PictureSides =
  ## How many pixels long the sides of an image are.
  func length(x, y: float64): float64 =
    let side = toPixels.linear(Vec(x: x, y: y))
    hypot(side.x, side.y)

  PictureSides(across: length(place[0], place[1]), down: length(place[2], place[3]))

func depth(plane: Plane, view: ImageView): int =
  usableHalvings(
    plane.fullWidth, plane.fullHeight, plane.halvingsFor(view.sides) + view.extra
  )

func needsFiner(plane: Plane, view: ImageView, held: int): bool =
  plane.channels > 0 and plane.depth(view) < held

func needsFiner(image: ReducedImage, view, ceiling: ImageView): bool =
  result = image.mainPlane.depth(view) < image.mainPlane.depth(ceiling)
  if image.alpha.channels > 0:
    result = result or image.alpha.depth(view) < image.alpha.depth(ceiling)

func heldBytes(image: ReducedImage): int64 {.inline.} =
  image.colour.bytes.len.int64 + image.alpha.bytes.len.int64

func predictedBytes(width, rows, channels, halvings: int): uint64 =
  result =
    cellsOf(width, halvings).uint64 * cellsOf(rows, halvings).uint64 * channels.uint64

func predictedBytes(plane: Plane, view: ImageView, rows: int): uint64 =
  result = 0
  if plane.channels > 0:
    result = predictedBytes(plane.fullWidth, rows, plane.channels, plane.depth(view))

func predictedBytes(loaded: Loaded, view: ImageView): uint64 =
  if loaded.image.mainPlane.channels > 0:
    let asked =
      if loaded.refusal.len > 0 and loaded.image.needsFiner(view, loaded.finest):
        loaded.finest
      else:
        view
    if loaded.isRead and loaded.sizeMatches and asked == loaded.sizedFor:
      result = loaded.image.heldBytes.uint64
    else:
      let maskRows =
        if loaded.image.alpha.fullWidth == loaded.image.mainPlane.fullWidth and
            loaded.image.alpha.fullHeight == loaded.image.mainPlane.fullHeight:
          loaded.image.rows
        else:
          # Not fullHeight: it counts rows the stream never had, and a later load would
          # stay coarser than a first one.
          loaded.image.maskRows
      result =
        loaded.image.colour.predictedBytes(asked, loaded.image.rows) +
        loaded.image.alpha.predictedBytes(asked, maskRows)

func estimatedBytes(source: DrawImage, view: ImageView): uint64 =
  # A new source has its dictionary size. The read may reveal another size or a mask.
  let (width, height) = (source.width.int, source.height.int)
  let times = view.sides.halvingsFor(width, height) + view.extra
  let channels = if source.isStencil: 1 else: 3
  predictedBytes(max(0, width), max(0, height), channels, min(times, MaxHalvings))

func fits(
    images: PageImages,
    list: DrawList,
    wanted: ShownImages,
    extra: int,
    limit: int64,
    estimate: bool,
): bool =
  var remaining = limit.uint64
  for index, sides in wanted:
    let view = ImageView(sides: sides, extra: extra)
    var bytes = 0'u64
    images.sources.withValue(index.int, loaded):
      if loaded.image.mainPlane.channels > 0:
        bytes = loaded.predictedBytes(view)
    do:
      if estimate:
        bytes = list.sources[index].estimatedBytes(view)
    if bytes > remaining:
      return false
    remaining -= bytes
  result = true

func extraFor(
    images: PageImages,
    list: DrawList,
    wanted: ShownImages,
    limit: int64,
    estimate: bool,
    start = 0,
): int =
  result = start
  while result < MaxHalvings and not images.fits(list, wanted, result, limit, estimate):
    inc result

proc forgetOtherReader(images: var PageImages, r: PdfReader) =
  ## Lets go of what was held for another reader, whose numbers mean nothing here. A default
  ## has 0, which no opened reader has.
  if images.opening != r.opening:
    images = PageImages(opening: r.opening)

proc forgetStrangers(images: var PageImages, list: DrawList) =
  ## Lets go of what was held for a source that this list does not have at the same place.
  var strangers: seq[int] = @[]
  for index, loaded in images.sources.mpairs:
    if index >= list.sources.len or loaded.source != list.sources[index]:
      images.heldBytes -= loaded.image.heldBytes
      strangers.add index
  for index in strangers:
    images.sources.del(index)

proc halve(image: var ReducedImage, view: ImageView) =
  if image.colour.channels == 0:
    let alpha = image.alpha.depth(view)
    while image.alpha.halvings < alpha:
      image.alpha.halve(image.rows)
  elif view.extra == 0:
    image.halve(view.sides)
  else:
    let colour = image.colour.depth(view)
    if image.isByAlpha:
      while image.colour.halvings < colour:
        image.colour.halve(image.rows, image.alpha.bytes)
        image.alpha.halve(image.rows)
    else:
      while image.colour.halvings < colour:
        image.colour.halve(image.rows)
      if image.alpha.channels > 0:
        let alpha = image.alpha.depth(view)
        while image.alpha.halvings < alpha:
          # fullHeight, not maskRows: rows the stream lacks are opaque.
          image.alpha.halve(image.alpha.fullHeight)

proc read(
    loaded: var Loaded,
    r: var PdfReader,
    sides: PictureSides,
    estimated, confirmed: int,
    count: var ImageCount,
    heldBytes: var int64,
    visit: uint64,
) =
  ## Keeps the best usable copy after a finer read fails.
  let
    before = loaded.image.heldBytes
    # A speculative estimate must not discard detail from a copy already held.
    extra = if loaded.image.mainPlane.channels > 0: confirmed else: estimated
    asked = ImageView(sides: sides, extra: extra)
  let view =
    if loaded.refusal.len > 0 and loaded.image.mainPlane.channels > 0 and
        loaded.image.needsFiner(asked, loaded.finest): loaded.finest else: asked
  if loaded.refusal.len == 0 or loaded.image.mainPlane.channels > 0:
    if not loaded.isRead or not loaded.sizeMatches or loaded.sizedFor != view:
      if not loaded.isRead or
          loaded.image.colour.needsFiner(view, loaded.image.colour.halvings) or
          loaded.image.alpha.needsFiner(view, loaded.image.alpha.halvings):
        try:
          loaded.image = r.readImage(loaded.source, view.sides, count, view.extra)
          loaded.sizedFor = view
          loaded.sizeMatches = true
          loaded.isRead = true
        except PdfError as error:
          loaded.refusal = error.msg
          if loaded.isRead:
            loaded.finest = loaded.sizedFor
          else:
            loaded.image = ReducedImage()
      else:
        loaded.image.halve(view)
        loaded.sizedFor = view
        loaded.sizeMatches = true
    loaded.coarser = asked.extra > 0

  heldBytes += loaded.image.heldBytes - before
  loaded.lastShown = visit

proc shrinkShown(images: var PageImages, wanted: ShownImages, extra: int) =
  for index, sides in wanted:
    inc images.looked
    images.sources.withValue(index.int, loaded):
      if loaded.isRead:
        let view = ImageView(sides: sides, extra: extra)
        let before = loaded.image.heldBytes
        loaded.image.halve(view)
        images.heldBytes += loaded.image.heldBytes - before
        loaded.coarser = extra > 0
        # A pending image can already be coarser than this view. Keep its former sizing
        # until read has checked whether it needs to be sharpened.
        loaded.sizeMatches = not (
          loaded.image.colour.needsFiner(view, loaded.image.colour.halvings) or
          loaded.image.alpha.needsFiner(view, loaded.image.alpha.halvings)
        )
        if loaded.sizeMatches:
          loaded.sizedFor = view

proc evict(
    budget: var HeldBudget, images: var PageImages, wanted: ShownImages, all: bool
) =
  if not budget.listed:
    for index, loaded in images.sources.mpairs:
      if loaded.isRead and index.int32 notin wanted:
        budget.outside.add (loaded.lastShown, index)
    budget.outside.sort(order = Descending)
    budget.listed = true
  while budget.outside.len > 0 and (all or images.heldBytes > budget.limit):
    let (_, index) = budget.outside.pop()
    images.sources.withValue(index, loaded):
      images.heldBytes -= loaded.image.heldBytes
      # Keep the layout for planning a later visit, and the outcome of any refusal.
      loaded.image.colour.bytes = @[]
      loaded.image.alpha.bytes = @[]
      loaded.isRead = false

proc makeRoom(
    budget: var HeldBudget, images: var PageImages, list: DrawList, wanted: ShownImages
) =
  images.shrinkShown(wanted, budget.confirmed)
  if images.heldBytes > budget.limit:
    budget.evict(images, wanted, all = false)
  if images.heldBytes > budget.limit:
    # An actual layout, such as a differently sized mask, cost more than planned.
    budget.confirmed = images.extraFor(
      list, wanted, budget.limit, estimate = false, start = budget.confirmed
    )
    budget.estimated = max(budget.estimated, budget.confirmed)
    images.shrinkShown(wanted, budget.confirmed)
  # Still over: nothing is left outside the window, every copy shown is at its most
  # halvings, and each later read asks for one as small.
  budget.isSpent = images.heldBytes > budget.limit

proc needed(
    list: DrawList, shown: openArray[bool], view: PictureView, stop: PdfStop
): ShownImages =
  ## The sources that a view shows, in the order of the page, and the longest sides that any
  ## of its places gives each.
  let rect = view.pageUnder(list, shown)
  var
    needed = initOrderedTable[int32, PictureSides]()
    seen: HashSet[int32]
    pending: seq[Part] = @[]
  template record(item: DrawItem) =
    if list.masks.len > 0:
      let link = list.clips[item.clip.int]
      if link.kind == ckMask and link.data in 0 ..< list.masks.len.int32:
        if not seen.containsOrIncl(link.data):
          pending.add(list.masks[link.data].content)
    if item.kind == dkImage and list.isPaintable(item):
      let
        place = list.images[item.data]
        sides = place.m.sidesOf(view.toPixels)
        largest = needed.getOrDefault(place.image)
      needed[place.image] = PictureSides(
        across: max(sides.across, largest.across), down: max(sides.down, largest.down)
      )

  for item in list.pick(shown, rect, stop):
    record(item)
  var i = 0
  while i < pending.len:
    let part = pending[i]
    inc i
    for item in list.pick(part, shown, rect, stop):
      record(item)
  result = move(needed)

proc load*(
    images: var PageImages,
    r: var PdfReader,
    list: DrawList,
    shown: openArray[bool],
    view: PictureView,
    maxHeldBytes = 256 * 1024 * 1024,
    stop: PdfStop = nil,
) =
  ## Sizes the images of a page for the whole window before calling `picture` for any tile.
  ## Each visible image and its mask are halved until 2 to 4 cells lie under a pixel of the
  ## largest place that shows them. A coarser copy is made in place. A missing or finer copy
  ## is read from the file. Use one `PageImages` for each page of a reader. Given another
  ## reader, what was held is let go of and read anew, as its numbers mean nothing there.
  ##
  ## Images in the visible contents of soft masks are included.
  ##
  ## `maxHeldBytes` counts the bytes of the colour and mask planes held between reads.
  ## Offscreen images go in order of least recently shown, measured in calls to `load`.
  ## If the visible images alone cost too much, each takes the same fewest extra halvings
  ## that fit. `isCoarser` reports this. With a nonpositive limit, or if even the smallest
  ## copies exceed it, they are still held at the most halvings possible.
  ##
  ## The symbol dictionaries that JBIG2 images name under `/JBIG2Globals` are decoded once for
  ## the images that follow one another with the same ones. The last are held for the next
  ## `load` of the same reader, also one with the list of another page of the same file, as
  ## long as the images leave room for them under `maxHeldBytes`. No image is held coarser
  ## for their sake.
  ##
  ## The workspace for reading one image is outside this limit. The read can hold the
  ## packed data, one unpacked image and mask (each up to `maxDecodedStreamBytes`), and the
  ## cells being built. A predictor can hold two copies of unpacked data, and a JPEG can
  ## take half as much again. Rereading an evicted image uses the same `maxImageBytes` page
  ## count as any read. Bytes already counted for that image do not add to it again.
  ##
  ## A refusal is remembered at the source index, and `refusal` gives the reason. A stencil
  ## holds one channel, and none is read for a place that a pattern fills. Sources that
  ## differ at their index in another list are dropped, so a
  ## rebuilt list of the same page still finds its images.
  ##
  ## An empty view reads nothing. Raises `ValueError` for a view without an inverse or
  ## missing visibility rules. Asks `stop` on this thread and raises `PdfStoppedError` if it
  ## returns true. The scan of visible soft-mask contents also checks `stop`.
  ## One image read runs to completion. Completed images remain usable.
  stop.checkStop()
  images.forgetOtherReader(r)
  images.forgetStrangers(list)
  inc images.visit
  let
    wanted =
      if view.width > 0 and view.height > 0:
        list.needed(shown, view, stop)
      else:
        ShownImages()
    limit = max(0, maxHeldBytes).int64
  defer:
    if images.heldBytes + images.count.globalsBytes > limit:
      images.count.dropGlobals()
  var budget = HeldBudget(
    limit: limit, estimated: images.extraFor(list, wanted, limit, estimate = true)
  )
  if budget.estimated > 0:
    budget.confirmed = images.extraFor(list, wanted, limit, estimate = false)
  if images.heldBytes > limit:
    budget.makeRoom(images, list, wanted)

  template loadShown() =
    for index, sides in wanted:
      stop.checkStop()
      images.sources.mgetOrPut(index.int, Loaded(source: list.sources[index])).read(
        r, sides, budget.estimated, budget.confirmed, images.count, images.heldBytes,
        images.visit,
      )
      if images.heldBytes > limit and not budget.isSpent:
        budget.makeRoom(images, list, wanted)

  loadShown()
  let exact = images.extraFor(list, wanted, limit, estimate = false)
  if exact != budget.estimated or exact != budget.confirmed:
    budget.estimated = exact
    budget.confirmed = exact
    loadShown()
  if exact > 0:
    budget.evict(images, wanted, all = true)
  if view.width > 0 and view.height > 0:
    stop.checkStop()

proc load*(
    images: var PageImages,
    r: var PdfReader,
    list: DrawList,
    shown: openArray[bool],
    view: PictureView,
    cancel: PdfStop,
) =
  ## Loads a view with the default held-memory limit and a positional stop callback.
  images.load(r, list, shown, view, stop = cancel)
