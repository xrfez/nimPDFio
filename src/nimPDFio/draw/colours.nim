## Keeps the colour that a page's content sets for areas or for lines.

import std/math
import ../reader
import ./[list, resources, scan]

const Unset = -1'i32

type Colour* = object ## The colour that fills or strokes, as the content set it.
  space: ColourSpace
  patterned*: bool ## Painted with a pattern, so `rgb` does not count.
  rgb*: array[3, uint8]
  paint*: int32 = Unset ## Index in the list once something was painted with it.

func toByte(component: float64): uint8 =
  uint8(round(clamp(component, 0.0, 1.0) * 255))

func rgbOf(space: ColourSpace, c: openArray[float64]): array[3, uint8] =
  ## The colour with the components `c`, which is black when no device space has as many.
  result = [0'u8, 0, 0]
  let device =
    if space == csOther or space == csUnknown:
      case c.len
      of 1: csGrey
      of 3: csRgb
      of 4: csCmyk
      else: csOther
    else:
      space
  case device
  of csGrey:
    result = [c[0].toByte, c[0].toByte, c[0].toByte]
  of csRgb:
    result = [c[0].toByte, c[1].toByte, c[2].toByte]
  of csCmyk:
    for i in 0 .. 2:
      result[i] = toByte(1 - min(1.0, clamp(c[i], 0.0, 1.0) + clamp(c[3], 0.0, 1.0)))
  else:
    discard

proc setComponents(colour: var Colour, s: ContentScanner, count: int) =
  ## Takes the last `count` numbers as a colour in the space that is in force.
  var components: array[4, float64]
  let used = min(count, components.len)
  for i in 0 ..< used:
    components[i] = s.number(count - i)
  let rgb =
    if count > components.len:
      [0'u8, 0, 0]
    else:
      rgbOf(colour.space, components.toOpenArray(0, used - 1))
  colour.patterned = false
  if rgb != colour.rgb:
    colour.rgb = rgb
    colour.paint = Unset

proc setDevice*(colour: var Colour, space: ColourSpace, s: ContentScanner, count: int) =
  ## Sets a device space and the last `count` numbers as a colour in it.
  colour.space = space
  colour.setComponents(s, count)

proc setSpace(colour: var Colour, space: ColourSpace) =
  ## Every space starts black here, a pattern space without a pattern.
  colour = Colour(space: space, patterned: space == csPattern)

proc selectSpace*(
    colour: var Colour,
    r: var PdfReader,
    res: var Resources,
    s: ContentScanner,
    name: var string,
    counts: var array[DrawFeature, int],
): bool =
  ## Carries out `cs` and `CS`. False when the name leads to no colour space.
  result = s.readName(1, name)
  if result:
    let space = res.colourSpace(r, name)
    colour.setSpace(space)
    if space == csOther:
      inc counts[dfColourSpace]
    result = space != csUnknown

proc setColour*(colour: var Colour, s: ContentScanner, name: var string): bool =
  ## Carries out `sc` and `scn`, whose operands depend on the colour space.
  result = true
  if s.readName(1, name):
    colour.patterned = true
  else:
    let needed =
      case colour.space
      of csGrey:
        1
      of csRgb:
        3
      of csCmyk:
        4
      else:
        max(1, s.numbers)
    result = colour.space != csPattern and s.numbers >= needed
    if result:
      colour.setComponents(s, min(needed, 64))
      # A pattern name and its tint are the operands, not a surplus.
      if s.count != needed:
        result = false
