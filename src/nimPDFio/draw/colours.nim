## Keeps the colour that a page's content sets for areas or for lines, and turns it into
## what the screen shows.

import ../[limits, objects, reader]
import ./[list, resources, scan, spaces]
from ../paint/color import
  DeviceCmyk, DeviceGray, DeviceRgb, MaxColorants, Rgb, TintBudget, componentCount,
  initialValue, toRgb

const Unset = -1'i32

type
  SpaceChoice* = enum ## What the numbers of a colour are.
    scGrey
    scRgb
    scCmyk
    scRead ## Those of a space that was read from the file.
    scPattern ## None: a pattern paints.

  Colour* = object ## The colour that fills or strokes, as the content set it.
    choice: SpaceChoice
    space: Space ## Counts for `scRead` alone.
    tint: float64 = NaN
      ## The single number that gave `rgb` in the space in force, or NaN. Files set the
      ## same spot colour again and again, and its function takes longer than the rest.
    rgb*: array[3, uint8]
    paint*: int32 = Unset ## Index in the list once something was painted with it.

  Components = array[MaxColorants, float64]

func patterned*(colour: Colour): bool {.inline.} =
  ## Whether a pattern paints, so that `rgb` does not count.
  colour.choice == scPattern

func toByte(component: float64): uint8 {.inline.} =
  ## Half up. An image cuts the same number to 1/65536 first, so the two can differ
  ## by one.
  uint8(component * 255 + 0.5)

func componentCount(colour: Colour): int =
  case colour.choice
  of scGrey: 1
  of scRgb: 3
  of scCmyk: 4
  of scRead: colour.space.value.componentCount
  of scPattern: 0

proc convert(
    colour: var Colour, components: openArray[float64], tints: TintBudget
): bool =
  ## Takes the colour of the space in force with these components. False when the function
  ## of a spot colour has no value for them: `toRgb` says what is shown then.
  var shown = Rgb()
  result =
    case colour.choice
    of scGrey:
      DeviceGray.toRgb(components, shown)
    of scRgb:
      DeviceRgb.toRgb(components, shown)
    of scCmyk:
      DeviceCmyk.toRgb(components, shown)
    of scRead:
      colour.space.value.toRgb(components, shown, tints)
    of scPattern:
      true
  let rgb = [shown.red.toByte, shown.green.toByte, shown.blue.toByte]
  if rgb != colour.rgb:
    colour.rgb = rgb
    colour.paint = Unset

proc show(colour: var Colour, components: openArray[float64], tints: TintBudget): bool =
  ## Like `convert`, but a tint that is in force already is not converted again, and does
  ## not count in `tints` either.
  result = components[0] == colour.tint
  if not result:
    result = colour.convert(components, tints)
    # A tint without a value is told each time.
    colour.tint =
      if result and components.len == 1:
        components[0]
      else:
        NaN

proc showNumbers(
    colour: var Colour, s: ContentScanner, count: int, tints: TintBudget
): bool =
  ## Takes the last `count` numbers before the operator as a colour, like `show`.
  var components {.noinit.}: Components
  for i in 0 ..< count:
    components[i] = s.number(count - i)
  result = colour.show(components.toOpenArray(0, count - 1), tints)

proc showInitial(colour: var Colour, tints: TintBudget): bool =
  ## Takes the colour that the space of the file starts with, like `show`.
  let count = colour.componentCount
  var components: Components
  for i in 0 ..< count:
    components[i] = colour.space.value.initialValue(i)
  result = colour.show(components.toOpenArray(0, count - 1), tints)

proc setDevice*(colour: var Colour, space: SpaceChoice, s: ContentScanner, count: int) =
  ## Sets a device space and the last `count` numbers as a colour in it. A page can put a
  ## space of its own in its place, such as /DefaultRGB. That is not looked at here.
  colour.choice = space
  colour.tint = NaN
  discard colour.showNumbers(s, count, nil) # Only a function can fail, or counts.

proc selectSpace*(
    colour: var Colour,
    r: var PdfReader,
    res: var Resources,
    s: ContentScanner,
    name: var string,
    counts: var array[DrawFeature, int],
): bool =
  ## Carries out `cs` and `CS`, which set the colour that the space starts with. A space
  ## that cannot be used leaves space and colour as they were. `counts` tells of that, and
  ## of a space that is not shown just as the file means it. False without a name.
  ##
  ## Raises `PdfLimitError` like `readSpace` and `toRgb`, and `PdfStoppedError`.
  result = s.readName(1, name)
  if result:
    var sound = false
    try:
      let space = res.readSpace(r, toPdf(PdfName(name)))
      colour.choice = scRead
      colour.space = space
      colour.tint = NaN
      # Marks in inks that are all called None should not show, but are painted.
      sound = colour.showInitial(res.tints) and not space.adjusted and space.paints
    except PdfLimitError:
      raise
    except PdfStoppedError:
      raise
    except PdfUnsupportedError as error:
      # The space below a pattern, which gives the colour of an uncoloured one, is not read.
      if error.feature == "Pattern":
        colour.choice = scPattern
        sound = true
    except PdfError:
      discard
    if not sound:
      inc counts[dfColourSpace]

proc setColour*(
    colour: var Colour,
    s: ContentScanner,
    tints: TintBudget,
    name: var string,
    counts: var array[DrawFeature, int],
): bool =
  ## Carries out `sc` and `scn`, whose operands depend on the colour space. False when they
  ## are too few or of another kind, which leaves the colour as it was, and when others
  ## stand before those that count. `counts` tells of a spot colour whose function has no value.
  ##
  ## Raises `PdfLimitError` like `toRgb`, and `PdfStoppedError`.
  if colour.patterned:
    # The numbers before the name are its tint and no surplus.
    result = s.readName(1, name)
  else:
    let needed = colour.componentCount
    result = s.numbers >= needed
    if result:
      if not colour.showNumbers(s, needed, tints):
        inc counts[dfColourSpace]
      result = s.count == needed
