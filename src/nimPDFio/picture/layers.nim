## The layers that a picture is painted on. The lowest one is the picture itself. Each group
## that needs one gets another, no larger than its part of the picture, which is laid over
## the one below with the opacity and the clip of the group.
from std/algorithm import fill
from ../draw/list import BlendMode
import ./[blending, coverage]

type
  Layer = object
    target: Target ## As it was when the layer above this one was opened.
    rgba: seq[byte]
      ## Premultiplied pixels, by rows, and room beyond them. All zero until it is opened.
    behind, shape: seq[byte]
      ## Those of the mixer, while another layer lies above this one, else empty room. All of
      ## that for the shape is zero.
    knocksOut, hasShape: bool ## As the mixer had them when the layer above was opened.

  Layers* = object ## Construct with `initLayers`.
    stack: seq[Layer] ## The first `count` are open. The others keep their room.
    count: int
    mixer*: Mixer
      ## For the current layer. Its mode, and what it says of the opacity, count for `lay`, too.
    levels, shapes: seq[uint32] ## Of a row of a layer, for the mixer.
    opened*: int ## Layers opened over the picture since the start, to bound the work.
    laid*: int ## Pixels laid over others since the start.

proc add(s: var Layers, area: PixelBox) =
  let size = 4 * area.width * area.height
  if s.count == s.stack.len:
    s.stack.add Layer()
  if s.stack[s.count].rgba.len < size:
    s.stack[s.count].rgba = newSeq[byte](size)
  inc s.count

func initLayers*(c: Coverage): Layers =
  ## Prepare the picture that `c` works on, which is transparent.
  result = Layers()
  result.add(c.pixels)

template pixels*(s: Layers, c: Coverage): openArray[byte] =
  ## The premultiplied bytes of the layer opened last, for the target of `c`.
  toOpenArray(
    s.stack[s.count - 1].rgba, 0, 4 * c.target.area.width * c.target.area.height - 1
  )

# These run without checks: the lengths are compared before each loop, and `lay` has found
# the layers to hold the rows. A pixel is one number of 32 bits, as the C compiler packs a
# loop over those and none over groups of four bytes.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

template over(pixel, backdrop, level: uint32): uint32 =
  # A premultiplied pixel over another one, each byte rounded once. None of them exceeds
  # the opacity, so that the sums fit. As a routine, it would put a test for an exception
  # into the loop, which the C compiler then does not pack.
  const
    Whole = 255 * Opaque
    AlphaAt = if cpuEndian == littleEndian: 24 else: 0
  let
    (source, below) = (pixel, backdrop)
    strength = 255 * level
    rest = Whole - ((source shr AlphaAt) and 255) * level
  template mixed(at: int): uint32 =
    let sum = strength * ((source shr at) and 255) + rest * ((below shr at) and 255)
    ((sum + Whole div 2) div Whole) shl at

  mixed(0) or mixed(8) or mixed(16) or mixed(24)

func layRow(below: var openArray[uint32], pixels: openArray[uint32], level: uint32) =
  ## Lay a row of pixels over that of the layer below.
  doAssert below.len == pixels.len
  for x in 0 ..< pixels.len:
    below[x] = pixels[x].over(below[x], level)

func layRow(
    below: var openArray[uint32],
    pixels: openArray[uint32],
    mask: openArray[byte],
    level: uint32,
) =
  ## The same through a clip, which has a byte for each pixel.
  doAssert below.len == pixels.len and pixels.len == mask.len
  for x in 0 ..< mask.len:
    let through = (level * mask[x] + 127) div 255
    below[x] = pixels[x].over(below[x], through)

func setLevels(levels: var openArray[uint32], mask: openArray[byte], level: uint32) =
  ## Find the levels that the same clip leaves, for the mixer.
  for x in 0 ..< mask.len:
    levels[x] = (level * mask[x] + 127) div 255

func setShapes(
    shapes: var openArray[uint32], shape: openArray[byte], levels: openArray[uint32]
) =
  ## Find how far the pixels of a layer reach, each as far as its level says.
  doAssert shapes.len == shape.len and shape.len == levels.len
  for x in 0 ..< shapes.len:
    shapes[x] = shape[x] * levels[x]

{.pop.}

func start(area: PixelBox, x, y: int): int {.inline.} =
  ## The index of a pixel in `area`.
  (y - area.top) * area.width + x - area.left

proc lookBehind(s: var Layers, area, around: PixelBox) =
  # Keep for the layer opened last what shows of the one below, which holds `around`, and
  # behind that. A layer that knocks out does not show itself: each thing on it lies over
  # what is behind that layer alone.
  let
    below = s.count - 2
    width = area.width
    size = 4 * width * area.height
  doAssert area.intersection(around) == area
  if s.mixer.behind.capacity < size:
    s.mixer.behind = newSeq[byte](size)
  else:
    s.mixer.behind.setLen(size)
  for y in area.top ..< area.bottom:
    let
      at = area.start(area.left, y)
      source = around.start(area.left, y)
    if s.stack[below].knocksOut:
      copyMem(
        addr s.mixer.behind[4 * at], addr s.stack[below].behind[4 * source], 4 * width
      )
    elif s.stack[below].behind.len > 0:
      s.mixer.behind.row(at, width).setBackdrop(
        s.stack[below].rgba.row(source, width), s.stack[below].behind.row(source, width)
      )
    else:
      copyMem(
        addr s.mixer.behind[4 * at], addr s.stack[below].rgba[4 * source], 4 * width
      )

proc keepShape(s: var Layers, area: PixelBox) =
  # Keep the shape of the layer opened last, which is empty.
  let size = area.width * area.height
  if s.mixer.shape.len < size:
    s.mixer.shape = newSeq[byte](size)

proc open*(
    s: var Layers,
    c: var Coverage,
    area: PixelBox,
    seesBehind = false,
    knocksOut = false,
    independent = false,
) =
  ## Make a transparent layer the target of `c`. `area` has to lie in the part of the
  ## current one that takes paint. What blends on the layer does so with what shows behind
  ## it when `seesBehind` is set, else with the layer alone. With `knocksOut`, what is
  ## painted on it replaces what was before, and blends with what shows behind it alone.
  let
    around = c.target.area
    needsShape = not independent and s.mixer.keepsShapes
    below = s.count - 1
  s.stack[below].target = c.target
  s.stack[below].behind = move(s.mixer.behind)
  s.stack[below].shape = move(s.mixer.shape)
  s.stack[below].knocksOut = s.mixer.knocksOut
  s.stack[below].hasShape = s.mixer.hasShape
  c.target = Target(area: area, cut: area)
  s.add(area)
  s.mixer.behind = move(s.stack[s.count - 1].behind)
  s.mixer.behind.setLen(0)
  s.mixer.shape = move(s.stack[s.count - 1].shape)
  s.mixer.knocksOut = knocksOut
  s.mixer.hasShape = needsShape
  if needsShape:
    s.keepShape(area)
  let hasBehind = not s.stack[below].knocksOut or s.stack[below].behind.len > 0
  if seesBehind and hasBehind and area != PixelBox():
    s.lookBehind(area, around)
  inc s.opened

proc layRows(
    s: var Layers,
    shown, above, below: PixelBox,
    level: uint32,
    mask: openArray[byte],
    masked: PixelBox,
) =
  # Lay the rows that were painted on over those of the layer below, in the normal mode.
  let
    top = s.count
    width = shown.width
  for y in shown.top ..< shown.bottom:
    let
      at = below.start(shown.left, y)
      source = above.start(shown.left, y)
    if mask.len > 0:
      let first = masked.start(shown.left, y)
      s.stack[top - 1].rgba.row(at, width).layRow(
        s.stack[top].rgba.row(source, width),
        mask.toOpenArray(first, first + width - 1),
        level,
      )
    else:
      s.stack[top - 1].rgba.row(at, width).layRow(
        s.stack[top].rgba.row(source, width), level
      )

proc mixRows(
    s: var Layers,
    shown, above, below: PixelBox,
    level: uint32,
    mask: openArray[byte],
    masked: PixelBox,
    shapeMask: openArray[byte],
    softMask: bool,
) =
  # The same as the mixer says.
  let
    top = s.count
    width = shown.width
    keepsShapes = s.mixer.keepsShapes
    # The opacity of the group counts for its shape only when the mixer says so.
    reach = if s.mixer.alphaIsShape: level else: Opaque
  s.levels.setLen(width)
  s.shapes.setLen(if keepsShapes: width else: 0)
  for y in shown.top ..< shown.bottom:
    let source = above.start(shown.left, y)
    template setLevels(plane: openArray[byte], most: uint32) =
      if plane.len > 0:
        let first = masked.start(shown.left, y)
        s.levels.setLevels(plane.toOpenArray(first, first + width - 1), most)
      else:
        s.levels.fill(most)

    if keepsShapes:
      if softMask and not s.mixer.alphaIsShape:
        setLevels(shapeMask, reach)
      else:
        setLevels(mask, reach)
      s.shapes.setShapes(
        s.stack[top].shape.toOpenArray(source, source + width - 1), s.levels
      )
    setLevels(mask, level)
    s.mixer.mix(
      s.stack[top - 1].rgba.toOpenArray(0, 4 * below.width * below.height - 1),
      below.start(shown.left, y),
      s.stack[top].rgba.toOpenArray(4 * source, 4 * (source + width) - 1),
      s.levels,
      s.shapes,
    )

proc lay*(
    s: var Layers,
    c: var Coverage,
    opacity: float64,
    mask: openArray[byte] = [],
    masked = PixelBox(),
    shapeMask: openArray[byte] = [],
    softMask = false,
    discardPixels = false,
) =
  ## Lay the layer opened last over the one below, which is the target of `c` again, as the
  ## mixer says. A mask has a byte for each pixel of `masked`, in which all that
  ## was painted on lies. Only the rows and columns that were painted on cost time.
  let
    top = s.count - 1
    done = c.target
    shown = done.touched
    width = shown.width
    level = uint32(clamp(opacity, 0, 1) * Opaque.float64 + 0.5)
  doAssert top > 0 and shown.intersection(done.area) == shown
  doAssert mask.len == 0 or
    (mask.len == masked.width * masked.height and shown.intersection(masked) == shown)
  dec s.count
  c.target = s.stack[top - 1].target
  doAssert discardPixels or done.area.intersection(c.target.area) == done.area
  let hadShape = s.mixer.hasShape
  s.stack[top].behind = move(s.mixer.behind)
  s.stack[top].shape = move(s.mixer.shape)
  s.mixer.behind = move(s.stack[top - 1].behind)
  s.mixer.shape = move(s.stack[top - 1].shape)
  s.mixer.knocksOut = s.stack[top - 1].knocksOut
  s.mixer.hasShape = s.stack[top - 1].hasShape
  if not discardPixels:
    if s.mixer.mode == bmNormal and not s.mixer.keepsShapes:
      s.layRows(shown, done.area, c.target.area, level, mask, masked)
    else:
      s.mixRows(
        shown, done.area, c.target.area, level, mask, masked, shapeMask, softMask
      )
    c.target.touch(shown)
    s.laid += width * shown.height
  # The next one to use the room finds it transparent.
  for y in shown.top ..< shown.bottom:
    let at = done.area.start(shown.left, y)
    zeroMem(addr s.stack[top].rgba[4 * at], 4 * width)
    if hadShape:
      zeroMem(addr s.stack[top].shape[at], width)

func room*(s: Layers): int =
  ## The bytes that the layers over the picture take, open or not.
  result = s.mixer.behind.capacity + s.mixer.shape.len
  for i in 1 ..< s.stack.len:
    result += s.stack[i].rgba.len + s.stack[i].behind.capacity + s.stack[i].shape.len

proc take*(s: var Layers): seq[byte] =
  ## Take the picture, once every other layer has been laid down.
  doAssert s.count == 1
  result = move(s.stack[0].rgba)
