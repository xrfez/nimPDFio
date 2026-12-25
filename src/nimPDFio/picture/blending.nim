## Mixes rows of pixels into the layer that is painted on, by the blend modes of PDF. Areas,
## lines, letters, images and whole groups all end here when their mode is not the normal one.
##
## For a premultiplied pixel `s` of opacity `a`, painted at a level over a backdrop `b` of
## opacity `ab`:
##
##     mixed = s * (1 - ab) + a * ab * blend(b / ab, s / a)
##     layer = level * mixed + (1 - level * a) * layer
##
## The backdrop is the layer over what lies behind it. The layer never holds what lies
## behind, so nothing has to be taken out of a group when it is finished.
##
## `a * ab * blend` is worked out in whole numbers from 0 to 255 * 255, and divided in
## float32 where a mode asks for it: once, a number that float32 holds, or nearly, by another.
## No product is added to unrounded, as the C compiler may round that in two ways, and the
## tiles of a picture would then differ from the whole.
import std/math
import ../draw/list

when defined(gcc) or defined(clang):
  # Without these the compiler keeps a division or a root in a loop from being packed, for
  # the sake of `errno` and of traps, which nothing here asks for. No result depends on them.
  {.localPassC: "-fno-math-errno -fno-trapping-math".}

type Mixer* = object
  ## How the next item is mixed into the current layer, and work space for a row.
  mode*: BlendMode
  behind*: seq[byte]
    ## What shows behind the current layer, a pixel for each of its own. Empty when nothing
    ## that is painted on it blends with that, or when nothing is there.
  backdrop: seq[uint32]
  colour: uint32
  plain: seq[uint32] ## Pixels of `colour`, as many as were asked for so far.
  mixed*: int ## Pixels mixed since the start, to bound the work.

const
  Opaque* = 65280'u32
    ## A level that hides what lies below. With one of 255 steps, groups in one another would
    ## drift from their colours. 255 * 255 times this still fits 32 bits.
  ByteLevel* = Opaque div 255 ## The level of an opacity of 1/255.
  Whole = 255 * Opaque
  (RedAt, GreenAt, BlueAt, AlphaAt) =
    when cpuEndian == littleEndian:
      (0, 8, 16, 24)
    else:
      (24, 16, 8, 0)

# These run without checks: `mix` compares the lengths before each loop. The steps of the
# loops are templates, as the C compiler packs no loop with a call or a test for an exception.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

template row*(bytes: untyped, first, count: int): openArray[uint32] =
  ## `count` pixels of a layer from the one with the index `first` on, each as one number.
  toOpenArray(cast[ptr UncheckedArray[uint32]](addr bytes[0]), first, first + count - 1)

template part(pixel: uint32, at: int): int32 =
  cast[int32]((pixel shr at) and 255)

func setBackdrop*(backdrop: var openArray[uint32], layer, behind: openArray[uint32]) =
  ## Sets a row to what shows of a layer and, through it, of what lies behind it.
  doAssert backdrop.len == layer.len and layer.len == behind.len
  for x in 0 ..< backdrop.len:
    let
      (above, below) = (layer[x], behind[x])
      rest = 255 - above.part(AlphaAt)
    template shown(at: int): uint32 =
      cast[uint32](above.part(at) + (rest * below.part(at) + 127) div 255) shl at

    backdrop[x] = shown(0) or shown(8) or shown(16) or shown(24)

template quotient(a, b: float32): int32 =
  ## Rounded. Both are whole numbers of which `b` is above 0.
  int32(a / b + 0.5'f32)

template hardLight(s, b, a, ab: int32): int32 =
  if 2 * s <= a:
    2 * s * b
  else:
    a * ab - 2 * (ab - b) * (a - s)

template softLight(s, b, a, ab: int32): int32 =
  let
    whole = max(ab, 1).float32
    darker = quotient(float32((a - 2 * s) * b * (ab - b)), whole)
    # The backdrop made lighter by the curve of the standard, which has two parts, in 1/256.
    dark = float32(((16 * b - 12 * ab) * b + 4 * ab * ab) * b)
    curve =
      if 4 * b <= ab:
        quotient(256 * dark, whole * whole)
      else:
        int32(256 * sqrt(float32(b * ab)) + 0.5'f32)
  if 2 * s <= a:
    a * b - darker
  else:
    a * b + ashr((2 * s - a) * (curve - 256 * b) + 128, 8)

template colorDodge(s, b, a, ab: int32): int32 =
  let lighter = quotient(float32(a * a * b), max(a - s, 1).float32)
  if b == 0:
    0'i32
  elif s == a:
    a * ab
  else:
    min(a * ab, lighter)

template colorBurn(s, b, a, ab: int32): int32 =
  let darker = quotient(float32(a * a * (ab - b)), max(s, 1).float32)
  if b == ab:
    a * ab
  elif s == 0:
    0'i32
  else:
    a * ab - min(a * ab, darker)

template blended(mode: static BlendMode, s, b, a, ab: int32): int32 =
  ## A colour of the source with one of the backdrop, times both opacities.
  when mode == bmNormal:
    s * ab
  elif mode == bmMultiply:
    s * b
  elif mode == bmScreen:
    s * ab + b * a - s * b
  elif mode == bmOverlay:
    hardLight(b, s, ab, a)
  elif mode == bmDarken:
    min(s * ab, b * a)
  elif mode == bmLighten:
    max(s * ab, b * a)
  elif mode == bmColorDodge:
    colorDodge(s, b, a, ab)
  elif mode == bmColorBurn:
    colorBurn(s, b, a, ab)
  elif mode == bmHardLight:
    hardLight(s, b, a, ab)
  elif mode == bmSoftLight:
    softLight(s, b, a, ab)
  elif mode == bmDifference:
    abs(s * ab - b * a)
  else:
    static:
      doAssert mode == bmExclusion
    s * ab + b * a - 2 * s * b

type Colour = tuple[red, green, blue: int32]

template each(c: Colour, change: untyped): Colour =
  ## Every part of a colour, which `change` calls `it`.
  block:
    template changed(part: int32): int32 =
      block:
        let it {.inject.} = part
        change

    (red: changed(c.red), green: changed(c.green), blue: changed(c.blue))

template light(c: Colour): int32 =
  ## A hundred times the luminosity.
  30 * c.red + 59 * c.green + 11 * c.blue

template least(c: Colour): int32 =
  min(min(c.red, c.green), c.blue)

template most(c: Colour): int32 =
  max(max(c.red, c.green), c.blue)

template withRange(c: Colour, range: int32): Colour =
  ## A hundred times a colour whose parts are spread over `range`, from 0 on. One without a
  ## hue becomes black.
  let
    low = c.least
    old = max(c.most - low, 1).float32
  c.each(quotient(float32(100 * (it - low) * range), old))

template withLight(c: Colour, now, light, top: int32): Colour =
  ## Gives a colour the luminosity `light` instead of `now`. What then lies outside of 0 to
  ## `top` is brought in by drawing all parts towards that luminosity. All but the outcome
  ## is a hundred times as large.
  let
    moved = c.each(it + (light - now))
    (low, high) = (moved.least, moved.most)
    # A range within 0 to `top` cannot leave it on both sides.
    room =
      if low < 0:
        light
      elif high > top:
        top - light
      else:
        1'i32
    reach =
      if low < 0:
        light - low
      elif high > top:
        high - light
      else:
        1'i32
  moved.each:
    let drawn = light + int32((it - light).float32 * room.float32 / reach.float32)
    (drawn + 50) div 100 # Off by 2 at most before this, so never outside again.

template blended(mode: static BlendMode, s, b: Colour, a, ab: int32): Colour =
  ## The same for the modes that take a colour as one.
  let
    source = s.each(it * ab)
    backdrop = b.each(it * a)
    top = 100 * a * ab
  when mode == bmHue:
    let c = s.withRange((b.most - b.least) * a)
    c.withLight((c.light + 50) div 100, backdrop.light, top)
  elif mode == bmSaturation:
    let c = b.withRange((s.most - s.least) * ab)
    c.withLight((c.light + 50) div 100, backdrop.light, top)
  elif mode == bmColor:
    source.each(100 * it).withLight(source.light, backdrop.light, top)
  else:
    static:
      doAssert mode == bmLuminosity
    backdrop.each(100 * it).withLight(backdrop.light, source.light, top)

func mixRow(
    layer: var openArray[uint32],
    backdrop, source, levels: openArray[uint32],
    mode: static BlendMode,
) =
  for x in 0 ..< layer.len:
    let
      (pixel, under, below, level) = (source[x], backdrop[x], layer[x], levels[x])
      a = pixel.part(AlphaAt)
      ab = under.part(AlphaAt)
      s: Colour = (pixel.part(RedAt), pixel.part(GreenAt), pixel.part(BlueAt))
      b: Colour = (under.part(RedAt), under.part(GreenAt), under.part(BlueAt))
      rest = Whole - cast[uint32](a) * level
    template settled(mixed: int32, at: int): uint32 =
      let sum = level * cast[uint32](mixed) + rest * cast[uint32](below.part(at))
      ((sum + Whole div 2) div Whole) shl at

    when mode in {bmHue, bmSaturation, bmColor, bmLuminosity}:
      let c = blended(mode, s, b, a, ab)
    else:
      let c: Colour = (
        blended(mode, s.red, b.red, a, ab),
        blended(mode, s.green, b.green, a, ab),
        blended(mode, s.blue, b.blue, a, ab),
      )
    layer[x] =
      settled(s.red * (255 - ab) + c.red, RedAt) or
      settled(s.green * (255 - ab) + c.green, GreenAt) or
      settled(s.blue * (255 - ab) + c.blue, BlueAt) or settled(255 * a, AlphaAt)

func mixRow(
    layer: var openArray[uint32],
    backdrop, source, levels: openArray[uint32],
    mode: BlendMode,
) =
  template by(known: static BlendMode) =
    layer.mixRow(backdrop, source, levels, known)

  case mode
  of bmNormal:
    by bmNormal
  of bmMultiply:
    by bmMultiply
  of bmScreen:
    by bmScreen
  of bmOverlay:
    by bmOverlay
  of bmDarken:
    by bmDarken
  of bmLighten:
    by bmLighten
  of bmColorDodge:
    by bmColorDodge
  of bmColorBurn:
    by bmColorBurn
  of bmHardLight:
    by bmHardLight
  of bmSoftLight:
    by bmSoftLight
  of bmDifference:
    by bmDifference
  of bmExclusion:
    by bmExclusion
  of bmHue:
    by bmHue
  of bmSaturation:
    by bmSaturation
  of bmColor:
    by bmColor
  of bmLuminosity:
    by bmLuminosity

proc mix*(
    m: var Mixer,
    layer: var openArray[byte],
    first: int,
    source: openArray[byte],
    levels: openArray[uint32],
) =
  ## Mix a row of premultiplied pixels into the current layer, from its pixel `first` on. Each
  ## counts as much as its level, up to `Opaque`, says. No colour may exceed its opacity.
  let
    count = levels.len
    isOverOthers = m.behind.len > 0
  doAssert source.len == 4 * count and first >= 0 and 4 * (first + count) <= layer.len
  doAssert not isOverOthers or m.behind.len == layer.len
  if count > 0:
    if m.backdrop.len < count:
      m.backdrop.setLen(count)
    if isOverOthers:
      m.backdrop.toOpenArray(0, count - 1).setBackdrop(
        layer.row(first, count), m.behind.row(first, count)
      )
    else:
      copyMem(addr m.backdrop[0], addr layer[4 * first], 4 * count)
    layer.row(first, count).mixRow(
      m.backdrop.toOpenArray(0, count - 1), source.row(0, count), levels, m.mode
    )
    m.mixed += count

proc mix*(
    m: var Mixer,
    layer: var openArray[byte],
    first: int,
    rgb: array[3, byte],
    levels: openArray[uint32],
) =
  ## The same for a row of one opaque colour.
  let
    count = levels.len
    colour =
      (rgb[0].uint32 shl RedAt) or (rgb[1].uint32 shl GreenAt) or
      (rgb[2].uint32 shl BlueAt) or (255'u32 shl AlphaAt)
  if colour != m.colour:
    m.colour = colour
    m.plain.setLen(0)
  while m.plain.len < count:
    m.plain.add(colour)
  if count > 0:
    let source = cast[ptr UncheckedArray[byte]](addr m.plain[0])
    m.mix(layer, first, source.toOpenArray(0, 4 * count - 1), levels)

{.pop.}
