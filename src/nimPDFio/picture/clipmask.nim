## Works out what the clips of a drawing list let through, and keeps it while a picture
## is drawn.
## Rectangles that are upright in the picture only bound the pixels that can show. Any
## other clip becomes a mask of one byte a pixel: the coverage a fill of it would have.
import std/algorithm
import ../[geometry, limits], ../draw/list
import ./[blending, coverage, imagerows, layers, softmask]
from ../paint/planes import ReducedImage

type
  Mask = object # What a chain of clips lets through.
    id: ClipId ## The innermost link of the chain.
    area: PixelBox ## No other pixel shows.
    bytes: seq[byte] ## One for each pixel of `area`, by rows.
    used: int ## When it was last selected.

  Reach = enum # How the selected clip cuts an item.
    rcUnknown ## It has a link that cannot be painted.
    rcArea ## To whole pixels.
    rcBox ## To a rectangle at an angle.
    rcMask
    rcSoft

  Clips* = object
    ## The clip selected for the next items, and masks kept for later ones.
    selected: ClipId
    reach: Reach
    area: PixelBox ## For rcArea.
    box: Box ## For rcBox.
    current: int ## Index of the mask for rcMask.
    soft: Mask ## Last soft mask times its hard clip, kept across other clip selections.
    shape: seq[byte] ## Its hard clip alone, empty when it cuts to whole pixels.
    outlineSoft: seq[byte] ## Soft opacity alone when the hard clip cuts the outline.
    kept: seq[Mask]
    room, taken: int ## The most bytes to keep, and those kept now.
    clock: int
    products: int ## Soft mask products made for this part of the picture.

const
  Around* = 2.0 ## Pixels to leave around an item's bounds, for hairlines and rounding.
  Within = -0.001
    ## An edge of an upright rectangle that reaches less far into a pixel leaves it out.
  MaxKept = 64 ## Few enough to look through for each change of the clip.
  BytesPerPixel = 4 ## Of masks to keep for each pixel of the picture. One can need one.

func initClips*(c: Coverage): Clips =
  ## Prepare for the picture that `c` works on.
  Clips(
    selected: ClipId(-1),
    soft: Mask(id: ClipId(-1)),
    room: BytesPerPixel * c.pixels.width * c.pixels.height,
  )

func find(s: Clips, id: ClipId): int =
  result = -1
  for i in 0 ..< s.kept.len: # An iterator over both would copy the masks.
    if s.kept[i].id == id:
      return i

func reachOf(c: Coverage, list: DrawList, id: ClipId): Reach =
  # A chain without paths is one rectangle on the page: the box of its innermost link,
  # which the list has cut to the others.
  result = if c.turned: rcBox else: rcArea
  var at = id
  while true:
    let link = list.clips[at.int]
    case link.kind
    of ckRect:
      discard
    of ckPath:
      if link.data notin 0 ..< list.pathCount.int32:
        return rcUnknown
      result = rcMask
    of ckText, ckMask:
      return rcUnknown
    if at == WholePage:
      break
    at = link.parent

func areaOf(c: Coverage, link: ClipLink): PixelBox =
  # The pixels that a link can show.
  if link.kind == ckRect and not c.turned:
    c.under(link.box, Within)
  else:
    c.under(link.box, Around)

func areaOf(c: Coverage, list: DrawList, id: ClipId): PixelBox =
  # The pixels that a whole chain can show.
  result = c.areaOf(list.clips[id.int])
  var at = id
  while at != WholePage:
    at = list.clips[at.int].parent
    result = result.intersection(c.areaOf(list.clips[at.int]))

proc makeRoom(s: var Clips, bytes: int) =
  # One mask takes a quarter of the room at most, so the one used last always stays.
  while s.kept.len >= MaxKept or s.taken + bytes > s.room:
    var oldest = 0
    for i in 1 ..< s.kept.len:
      if s.kept[i].used < s.kept[oldest].used:
        oldest = i
    s.taken -= s.kept[oldest].bytes.len
    s.kept.del(oldest)

proc copyPart(mask: var Mask, outer: Mask) =
  # Start from what an enclosing clip shows.
  let
    area = mask.area
    width = area.width
  for y in area.top ..< area.bottom:
    let
      to = (y - area.top) * width
      source = (y - outer.area.top) * outer.area.width + area.left - outer.area.left
    for x in 0 ..< width:
      mask.bytes[to + x] = outer.bytes[source + x]

proc cutBy(mask: var Mask, c: var Coverage, list: DrawList, link: ClipLink) =
  # Keep the smaller coverage in each pixel. The area has taken care of an upright
  # rectangle.
  if link.kind == ckPath:
    let path = PathId(link.data)
    c.begin(mask.area)
    c.fill(list.verbs(path), list.points(path))
    c.lower(link.evenOdd, mask.bytes)
  elif c.turned:
    c.begin(mask.area, link.box)
    c.everywhere()
    c.lower(false, mask.bytes)

proc addMask(s: var Clips, c: var Coverage, list: DrawList, id: ClipId) =
  # Work out the mask of a chain, from the nearest enclosing clip that is kept.
  var
    links = @[id]
    outer = -1
  while links[^1] != WholePage and outer < 0:
    let parent = list.clips[links[^1].int].parent
    outer = s.find(parent)
    if outer < 0:
      links.add(parent)
    else:
      s.kept[outer].used = s.clock
  var mask = Mask(id: id, area: c.areaOf(list, id))
  let size = mask.area.width * mask.area.height
  s.makeRoom(size)
  mask.bytes = newSeq[byte](size)
  if outer >= 0:
    # Making room can have moved it.
    outer = s.find(list.clips[links[^1].int].parent)
    mask.copyPart(s.kept[outer])
  else:
    mask.bytes.fill(255)
  for at in links:
    mask.cutBy(c, list, list.clips[at.int])
    c.stop.checkStop()
  s.taken += size
  s.kept.add(mask)

proc select*(s: var Clips, c: var Coverage, list: DrawList, id: ClipId): bool =
  ## Make a clip the one that `begin` and `paint` cut to. False when it has a link of
  ## text or a soft mask, or a path that the list lacks. Uses the work space `c` between
  ## items. Every call has to pass the same list.
  if id != s.selected:
    s.selected = id
    s.reach = c.reachOf(list, id)
    case s.reach
    of rcUnknown, rcSoft:
      discard
    of rcArea:
      s.area = c.areaOf(list, id)
    of rcBox:
      s.box = list.clips[id.int].box
    of rcMask:
      inc s.clock
      s.current = s.find(id)
      if s.current < 0:
        s.addMask(c, list, id)
        s.current = s.kept.high
      s.kept[s.current].used = s.clock
  result = s.reach != rcUnknown

func extent*(s: Clips, c: Coverage, bounds: Box): PixelBox =
  ## The pixels of the target in which an item can show through the selected clip, when all
  ## of it lies within `bounds`, in page coordinates, and a pixel around.
  # The clip's own area is that of the whole picture, as it is kept for other targets.
  result = c.under(bounds, Around).intersection(c.target.cut)
  case s.reach
  of rcUnknown:
    result = PixelBox()
  of rcArea:
    result = result.intersection(s.area)
  of rcBox:
    discard
  of rcMask:
    result = result.intersection(s.kept[s.current].area)
  of rcSoft:
    result = result.intersection(s.soft.area)

func cutsWholePixels*(s: Clips, list: DrawList): bool =
  ## Whether an extent says all about what the selected clip lets through. So it does for the
  ## page alone, at whose edges every item is cut by itself.
  s.reach == rcArea or (s.reach == rcBox and s.box == list.clips[WholePage.int].box)

proc begin*(s: Clips, c: var Coverage, bounds: Box) =
  ## Start an item under the selected clip. All of it has to lie within `bounds`, in page
  ## coordinates, and a pixel around; what does not may be lost.
  let area = s.extent(c, bounds)
  # Large areas can take most of a polling interval in a single sweep.
  if area.width * area.height >= 256:
    c.stop.checkStop()
  if s.reach == rcBox or (s.reach == rcSoft and s.outlineSoft.len > 0):
    c.begin(area, s.box)
  else:
    c.begin(area)

proc paint*(
    s: Clips,
    c: var Coverage,
    evenOdd: bool,
    rgb: array[3, byte],
    alpha: float64,
    rgba: var openArray[byte],
    mixer: var Mixer,
) =
  ## Composite the item begun last through the selected clip, as `paint` of `Coverage`.
  if s.reach == rcSoft:
    if s.outlineSoft.len > 0:
      c.paint(
        evenOdd, rgb, alpha, rgba, mixer, s.outlineSoft, s.soft.area, softMask = true
      )
    else:
      c.paint(
        evenOdd, rgb, alpha, rgba, mixer, s.soft.bytes, s.soft.area, s.shape, true
      )
  elif s.reach == rcMask:
    c.paint(
      evenOdd, rgb, alpha, rgba, mixer, s.kept[s.current].bytes, s.kept[s.current].area
    )
  else:
    c.paint(evenOdd, rgb, alpha, rgba, mixer)

proc maskAt(s: var Clips, c: var Coverage, list: DrawList): int =
  # The mask of a selected clip that cuts pixels. A clip at an angle cuts outlines as they
  # are drawn, so it gets a mask only here, for what has no outline.
  result =
    if s.reach == rcMask:
      s.current
    else:
      s.find(s.selected)
  if result < 0:
    inc s.clock
    s.addMask(c, list, s.selected)
    result = s.kept.high
    s.kept[result].used = s.clock

proc selectMade*(s: var Clips, list: DrawList, id: ClipId): bool =
  ## Select the last soft mask product if the mask, parent clip and box match.
  ## A new link after `Q` can describe the same product. Use the same list as in `selectSoft`.
  result = false
  if s.soft.id.int >= 0:
    let link = list.clips[id.int]
    result = list.clips[s.soft.id.int] == link
    if result:
      s.box = list.clips[link.parent.int].box # A clip selected in between can change it.
      s.reach = rcSoft
      s.selected = id

proc selectSoft*(
    s: var Clips,
    c: var Coverage,
    list: DrawList,
    id: ClipId,
    plane: SoftPlane,
    tile: PixelBox,
): bool =
  ## Select the product of a soft mask and the preceding hard clip, and keep it for
  ## `selectMade`.
  let link = list.clips[id.int]
  result = s.select(c, list, link.parent)
  if result:
    inc s.products
    let hard =
      if s.reach == rcArea:
        -1
      else:
        s.maskAt(c, list)
    let clip =
      if hard < 0:
        s.area
      else:
        s.kept[hard].area
    let area = tile.intersection(clip).intersection(c.areaOf(link))
    # Even a small mark can need the product over a whole tile.
    if area.width * area.height >= 256:
      c.stop.checkStop()
    s.soft.area = area
    s.soft.bytes.setLen(area.width * area.height)
    s.shape.setLen(if hard < 0: 0 else: s.soft.bytes.len)
    let painted = area.intersection(plane.area)
    s.soft.bytes.fill(plane.outside)
    for y in painted.top ..< painted.bottom:
      let
        first = (y - area.top) * area.width + painted.left - area.left
        source =
          (y - plane.area.top) * plane.area.width + painted.left - plane.area.left
      for x in 0 ..< painted.width:
        s.soft.bytes[first + x] = plane.values[source + x]
    s.outlineSoft.setLen(if s.reach == rcBox: s.soft.bytes.len else: 0)
    if hard >= 0:
      let outer = s.kept[hard].area
      if s.outlineSoft.len > 0:
        s.outlineSoft = s.soft.bytes
      for y in area.top ..< area.bottom:
        let
          first = (y - area.top) * area.width
          at = (y - outer.top) * outer.width + area.left - outer.left
        for x in 0 ..< area.width:
          let clip = s.kept[hard].bytes[at + x]
          s.shape[first + x] = clip
          s.soft.bytes[first + x] =
            byte((clip.uint32 * s.soft.bytes[first + x] + 127) div 255)
    s.reach = rcSoft
    s.selected = id
    s.soft.id = id

proc lay*(
    s: var Clips, c: var Coverage, list: DrawList, layers: var Layers, opacity: float64
) =
  ## Lay the layer opened last over the one below through the selected clip, as
  ## `layers.mixer` says.
  if s.reach == rcSoft:
    layers.lay(c, opacity, s.soft.bytes, s.soft.area, s.shape, softMask = true)
  elif s.cutsWholePixels(list):
    layers.lay(c, opacity)
  else:
    let at = s.maskAt(c, list)
    layers.lay(c, opacity, s.kept[at].bytes, s.kept[at].area)

proc paint*(
    s: var Clips,
    c: var Coverage,
    list: DrawList,
    painter: var ImagePainter,
    image: ReducedImage,
    lay: ImageLay,
    alpha: float64,
    rgba: var openArray[byte],
    mixer: var Mixer,
) =
  ## Composite an upright image through the selected clip, as `mixer` says. It needs no
  ## `begin`.
  let target = c.target.area
  case s.reach
  of rcUnknown:
    discard
  of rcArea:
    let area = s.area.intersection(c.target.cut)
    painter.paint(image, lay, alpha, rgba, mixer, target, area)
    c.target.touch(lay.pixels.intersection(area))
  of rcSoft:
    let area = s.soft.area.intersection(c.target.cut)
    painter.paint(
      image,
      lay,
      alpha,
      rgba,
      mixer,
      target,
      area,
      s.soft.bytes,
      s.soft.area,
      s.shape,
      softMask = true,
    )
    c.target.touch(lay.pixels.intersection(area))
  of rcBox, rcMask:
    let
      at = s.maskAt(c, list)
      masked = s.kept[at].area
      area = masked.intersection(c.target.cut)
    painter.paint(
      image, lay, alpha, rgba, mixer, target, area, s.kept[at].bytes, masked
    )
    c.target.touch(lay.pixels.intersection(area))
