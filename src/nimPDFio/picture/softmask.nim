## Computes and caches the soft-mask samples of a tile.
import ../draw/list
from ./coverage import PixelBox, width, height

type
  SoftPlane* = object ## Samples in `area`, with one level everywhere outside it.
    area*: PixelBox
    outside*: byte
    values*: seq[byte]

  Entry = object
    index: int32
    plane: SoftPlane
    used: int

  SoftMasks* = object
    ## The masks painted for this tile, least recently used first to go.
    tile*: PixelBox
    kept: seq[Entry]
    active: seq[int32]
    clock, taken: int

const
  MaxKept = 64
  CacheBytes = 16 * 1024 * 1024

func initSoftMasks*(tile: PixelBox): SoftMasks =
  ## Start with no saved masks.
  SoftMasks(tile: tile)

func canPaint*(s: SoftMasks, index: int32, depth: int): bool =
  ## Stop cycles and bound recursion in a hand-built list.
  s.active.len < max(64, depth) and index notin s.active

proc begin*(s: var SoftMasks, index: int32) =
  ## Remember which mask is being painted.
  s.active.add(index)

proc find*(s: var SoftMasks, index: int32): int =
  ## The cached entry, or -1. A hit keeps the entry for later.
  result = -1
  for i in 0 ..< s.kept.len:
    if s.kept[i].index == index:
      inc s.clock
      s.kept[i].used = s.clock
      return i

proc keep*(s: var SoftMasks, index: int32, plane: sink SoftPlane): int =
  ## Keep the completed mask, evicting the oldest entries when full.
  discard s.active.pop()
  inc s.clock
  let size = plane.values.len
  while s.kept.len >= MaxKept or (s.kept.len > 0 and s.taken + size > CacheBytes):
    var oldest = 0
    for i in 1 ..< s.kept.len:
      if s.kept[i].used < s.kept[oldest].used:
        oldest = i
    s.taken -= s.kept[oldest].plane.values.len
    s.kept.del(oldest)
  result = s.kept.len
  s.taken += size
  s.kept.add Entry(index: index, plane: plane, used: s.clock)

func plane*(s: SoftMasks, at: int): lent SoftPlane =
  ## Borrow the samples of a cached mask.
  s.kept[at].plane

func transferred(mask: Mask, value: byte): byte {.inline.} =
  if mask.transfer.len == 256:
    mask.transfer[value]
  else:
    value

func coverage*(mask: Mask, area: PixelBox, rgba: openArray[byte]): SoftPlane =
  ## Convert premultiplied colour over the mask's backdrop, then apply its transfer.
  result = SoftPlane(
    area: area,
    outside: mask.transferred(if mask.luminosity: mask.backdrop else: 0),
    values: newSeq[byte](area.width * area.height),
  )
  for i in 0 ..< result.values.len:
    let at = 4 * i
    let alpha = rgba[at + 3]
    var level = alpha
    if mask.luminosity:
      let light = 30'u32 * rgba[at] + 59'u32 * rgba[at + 1] + 11'u32 * rgba[at + 2]
      let rest = uint32(255 - alpha) * mask.backdrop
      level = byte((255 * light + 100 * rest + 12750) div 25500)
    result.values[i] = mask.transferred(level)
