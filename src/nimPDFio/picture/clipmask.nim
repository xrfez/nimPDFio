## Works out what the clips of a drawing list let through, and keeps it while a picture
## is drawn.
## Rectangles that are upright in the picture only bound the pixels that can show. Any
## other clip becomes a mask of one byte a pixel: the coverage a fill of it would have.
import std/algorithm
import ../geometry, ../draw/list
import ./[coverage, imagerows]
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

  Clips* = object
    ## The clip selected for the next items, and masks kept for later ones.
    selected: ClipId
    reach: Reach
    area: PixelBox ## For rcArea.
    box: Box ## For rcBox.
    current: int ## Index of the mask for rcMask.
    kept: seq[Mask]
    room, taken: int ## The most bytes to keep, and those kept now.
    clock: int

const
  Around = 2.0 ## Pixels to leave around an item's bounds, for hairlines and rounding.
  Within = -0.001
    ## An edge of an upright rectangle that reaches less far into a pixel leaves it out.
  MaxKept = 64 ## Few enough to look through for each change of the clip.
  BytesPerPixel = 4 ## Of masks to keep for each pixel of the picture. One can need one.

func initClips*(c: Coverage): Clips =
  ## Prepare for the picture that `c` works on.
  Clips(selected: ClipId(-1), room: BytesPerPixel * c.pixels.width * c.pixels.height)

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
    of rcUnknown:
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

proc begin*(s: Clips, c: var Coverage, bounds: Box) =
  ## Start an item under the selected clip. All of it has to lie within `bounds`, in page
  ## coordinates, and a pixel around; what does not may be lost.
  let area = c.under(bounds, Around)
  case s.reach
  of rcUnknown:
    c.begin(PixelBox())
  of rcArea:
    c.begin(area.intersection(s.area))
  of rcBox:
    c.begin(area, s.box)
  of rcMask:
    c.begin(area.intersection(s.kept[s.current].area))

proc paint*(
    s: Clips,
    c: var Coverage,
    evenOdd: bool,
    rgb: array[3, byte],
    alpha: float64,
    rgba: var openArray[byte],
) =
  ## Composite the item begun last through the selected clip, as `paint` of `Coverage`.
  if s.reach == rcMask:
    c.paint(evenOdd, rgb, alpha, rgba, s.kept[s.current].bytes, s.kept[s.current].area)
  else:
    c.paint(evenOdd, rgb, alpha, rgba)

proc paint*(
    s: var Clips,
    c: var Coverage,
    list: DrawList,
    painter: var ImagePainter,
    image: ReducedImage,
    lay: ImageLay,
    alpha: float64,
    rgba: var openArray[byte],
) =
  ## Composite an upright image through the selected clip. It needs no `begin`.
  let width = c.pixels.width
  case s.reach
  of rcUnknown:
    discard
  of rcArea:
    painter.paint(image, lay, alpha, rgba, width, s.area)
  of rcBox, rcMask:
    # A clip at an angle cuts outlines as they are drawn. An image needs its mask.
    var at =
      if s.reach == rcMask:
        s.current
      else:
        s.find(s.selected)
    if at < 0:
      inc s.clock
      s.addMask(c, list, s.selected)
      at = s.kept.high
      s.kept[at].used = s.clock
    let area = s.kept[at].area
    painter.paint(image, lay, alpha, rgba, width, area, s.kept[at].bytes, area)
