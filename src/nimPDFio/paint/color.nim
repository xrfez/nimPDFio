## Colour spaces as plain values, and the way of a colour in any of them to red, green and blue.
##
## The spaces are those of ISO 32000, 8.6, but for ICCBased and Pattern. Nothing here reads a
## file: the constructors take the numbers found in one. What cannot be right but can be put
## right is, and `mends` tells what that was. A `PdfError` is raised when nothing of use is left.

import std/[math, sequtils]
import ../[limits, objects]
import ./[cie, cmyk, functions]

const
  MaxColorants* = MaxFunctionInputs ## Maximum colorants of a tint space.
  MaxTintDepth* = 8
    ## Maximum tint spaces in a row, each the alternate of the one before.
  MaxPaletteIndex = 255
  WorkPerEvaluation = 32
    # A step takes 5 to 25 ns and the shortest call 100 ns, so that whatever counts as one
    # takes less than a microsecond.
  EvaluationsPerAsk = 4096 # At most a few milliseconds.
  MaxNumber = 3.4e38 # Three such numbers can be multiplied within a float64.
  LabRange = -100.0 .. 100.0

type
  ColorSpaceKind* = enum
    csGray ## DeviceGray
    csRgb ## DeviceRGB
    csCmyk ## DeviceCMYK
    csCalGray
    csCalRgb
    csLab
    csIndexed
    csTint ## Separation and DeviceN

  ColorMend* = enum ## What was put right in a colour space.
    cmWhitePoint
      ## The white point was scaled to a Y of 1, or replaced by that of sRGB because no light
      ## has such a colour.
    cmGamma ## A gamma that is not a number above 0 was replaced by 1.
    cmMatrix ## A matrix without usable numbers was replaced by the identity.
    cmRange
      ## A range without usable numbers, or ending before it starts, was replaced by -100 to 100.
    cmHighestIndex ## The highest index was brought to 0 to 255.
    cmTable ## A table that ends early was filled up with zeros.
    cmTableTint
      ## The function of the tint space below had no value for a colour of the table: `toRgb`
      ## says what is shown then.
    cmTintInputs ## The function takes more or fewer numbers than there are colorants.
    cmTintOutputs
      ## The function gives more or fewer numbers than the alternate space takes.

  ColorantUse* = enum ## What a tint space prints with.
    cuNamed ## The colorants it names.
    cuAll ## /All: every ink of the device, as registration marks do.
    cuNone ## /None alone: nothing. A page shows no mark painted with it.

  Rgb* = object ## A colour of the screen (sRGB), each part 0 to 1.
    red*, green*, blue*: float64

  ColorSpace* = object
    ## A colour space. The default value is DeviceGray, with which a page starts.
    mended: set[ColorMend]
    case kind: ColorSpaceKind
    of csGray, csRgb, csCmyk:
      discard
    of csCalGray:
      grayGamma: float64
    of csCalRgb:
      gamma: Vector3
      screenFromLinear: Matrix3
    of csLab:
      ranges: array[2, Slice[float64]] # Of a and b.
      screenFromShares: Matrix3 # From XYZ as shares of the white point.
    of csIndexed:
      palette: seq[Rgb] # Never empty.
    of csTint:
      colorants: seq[string]
      alternate: seq[ColorSpace] # Exactly one: an object cannot hold its own type.
      tint: PdfFunction
      depth: int # Tint spaces from here on, itself included.

  TintBudget* = ref object
    ## Counts the calls of the functions of tint spaces, for all colours of a page. It is
    ## handed to each conversion and never kept in a space, which other pages use too.
    most*: int ## `maxTintEvaluations` of the page.
    used*: int
    stop*: PdfStop ## Asked every few milliseconds of such calls.
    clear: int # As long as `used` stays within this there is nothing to look at.

const
  DeviceGray* = ColorSpace(kind: csGray)
    ## One number from 0, black, to 1, white. Taken as a grey of the screen.
  DeviceRgb* = ColorSpace(kind: csRgb)
    ## Red, green and blue from 0 to 1. Taken as a colour of the screen (sRGB).
  DeviceCmyk* = ColorSpace(kind: csCmyk)
    ## Cyan, magenta, yellow and black ink from 0, none, to 1. Its first colour is black.

func colorError(message: string): ref PdfSyntaxError =
  result = newException(PdfSyntaxError, message)
  result.offset = -1

func clip(x: float64, to: Slice[float64]): float64 {.inline.} =
  # NaN counts as 0.
  let number = if x.isNaN: 0.0 else: x
  clamp(number, to.a, to.b)

func isUsable(x: float64): bool {.inline.} =
  # False for NaN, too.
  abs(x) <= MaxNumber

# Asking a space

func kind*(s: ColorSpace): ColorSpaceKind {.inline.} =
  ## Returns the kind of the space.
  s.kind

func mends*(s: ColorSpace): set[ColorMend] {.inline.} =
  ## Returns what was put right in the space, its base or its alternate space.
  s.mended

func componentCount*(s: ColorSpace): int =
  ## Returns how many numbers make a colour of the space.
  case s.kind
  of csGray, csCalGray, csIndexed: 1
  of csRgb, csCalRgb, csLab: 3
  of csCmyk: 4
  of csTint: s.colorants.len

func componentRange*(s: ColorSpace, i: Natural): Slice[float64] =
  ## Returns the lowest and the highest value of component `i`, counted from 0. The bytes of an
  ## image spread over it. In an Indexed space it ends at the highest index.
  assert i < s.componentCount
  result = 0.0 .. 1.0
  if s.kind == csIndexed:
    result = 0.0 .. float64(s.palette.high)
  elif s.kind == csLab:
    result =
      if i == 0:
        0.0 .. 100.0
      else:
        s.ranges[i - 1]

func initialValue*(s: ColorSpace, i: Natural): float64 =
  ## Returns the value of component `i`, counted from 0, in the colour that is current when the
  ## space has just been chosen.
  assert i < s.componentCount
  if s.kind == csTint or (s.kind == csCmyk and i == 3):
    result = 1.0
  else:
    result = clip(0.0, s.componentRange(i))

func colorantUse*(s: ColorSpace): ColorantUse =
  ## Returns what a tint space prints with. `cuNamed` for every other space.
  result = cuNamed
  if s.kind == csTint:
    if s.colorants.allIt(it == "None"):
      result = cuNone
    elif s.colorants == ["All"]:
      result = cuAll

func colorants*(s: ColorSpace): seq[string] =
  ## Returns the names of the colorants of a tint space, none for every other space.
  if s.kind == csTint:
    s.colorants
  else:
    @[]

# Making a space

func soundWhite(whitePoint: array[3, float64], mended: var set[ColorMend]): Vector3 =
  # A Y other than 1 is a white given in percent or the like: its colour is what counts.
  let y = whitePoint[1]
  result = [whitePoint[0] / y, 1.0, whitePoint[2] / y]
  if y != 1:
    mended.incl cmWhitePoint
  if not (y > 0 and result.isWhite):
    mended.incl cmWhitePoint
    result = ScreenWhite

func soundGamma(gamma: float64, mended: var set[ColorMend]): float64 =
  result = gamma
  if not (gamma > 0 and gamma.isUsable):
    mended.incl cmGamma
    result = 1

func initCalGray*(whitePoint: array[3, float64], gamma = 1.0): ColorSpace =
  ## Returns a CalGray space. Its white is shown as the white of the screen and its greys as
  ## greys, so that the white point changes no colour. It is checked all the same.
  var mended: set[ColorMend] = {}
  discard soundWhite(whitePoint, mended)
  let grayGamma = soundGamma(gamma, mended)
  result = ColorSpace(kind: csCalGray, mended: mended, grayGamma: grayGamma)

func initCalRgb*(
    whitePoint: array[3, float64],
    gamma = [1.0, 1.0, 1.0],
    matrix = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
): ColorSpace =
  ## Returns a CalRGB space. `matrix` is in the order of the file: the X, Y and Z of red, then
  ## those of green and of blue. The white point is shown as the white of the screen.
  var mended: set[ColorMend] = {}
  let white = soundWhite(whitePoint, mended)
  var gammas: Vector3 = gamma
  for value in gammas.mitems:
    value = soundGamma(value, mended)
  var xyzFromLinear = Identity3
  if matrix.allIt(it.isUsable):
    for i, value in matrix:
      xyzFromLinear[i mod 3][i div 3] = value
  else:
    mended.incl cmMatrix
  result = ColorSpace(
    kind: csCalRgb,
    mended: mended,
    gamma: gammas,
    screenFromLinear: screenFromXyz(white) * xyzFromLinear,
  )

func initLab*(
    whitePoint: array[3, float64], aRange = LabRange, bRange = LabRange
): ColorSpace =
  ## Returns a Lab space. The white point is shown as the white of the screen. The ranges say
  ## how the bytes of images and tables spread over a and b. A colour given in numbers may lie
  ## outside them.
  var mended: set[ColorMend] = {}
  let white = soundWhite(whitePoint, mended)
  var ranges = [aRange, bRange]
  for range in ranges.mitems:
    if not (range.a.isUsable and range.b.isUsable and range.a <= range.b):
      mended.incl cmRange
      range = LabRange
  result = ColorSpace(
    kind: csLab,
    mended: mended,
    ranges: ranges,
    screenFromShares: screenFromXyz(white) * diagonal(white),
  )

func initTintSpace*(
    colorants: sink seq[string], alternate: sink ColorSpace, tint: sink PdfFunction
): ColorSpace =
  ## Returns a Separation or DeviceN space of the colorants named. `tint` turns their tints into
  ## a colour of `alternate`. A number the function does not give, or takes too many, is 0.
  ##
  ## Raises `PdfSyntaxError` without a colorant and `PdfLimitError` past `MaxColorants` or
  ## `MaxTintDepth`.
  if colorants.len == 0:
    raise colorError("PDF colour space names no colorant")
  if colorants.len > MaxColorants:
    raise limitError("maxColorants")
  let depth =
    if alternate.kind == csTint:
      alternate.depth + 1
    else:
      1
  if depth > MaxTintDepth:
    raise limitError("maxTintDepth")
  var mended = alternate.mended
  if tint.inputCount != colorants.len:
    mended.incl cmTintInputs
  if tint.outputCount != alternate.componentCount:
    mended.incl cmTintOutputs
  result = ColorSpace(
    kind: csTint,
    mended: mended,
    colorants: colorants,
    alternate: @[alternate],
    tint: tint,
    depth: depth,
  )

# The functions of tint spaces

proc look(tints: TintBudget, used: int) {.noinline.} =
  # `used` with the next call passes the limit, or it is time to ask `stop`.
  if used > tints.most:
    raise limitError("maxTintEvaluations")
  if tints.clear > 0:
    tints.stop.checkStop()
  tints.clear = min(tints.most, used + EvaluationsPerAsk)

proc take*(tints: TintBudget, f: PdfFunction) {.inline.} =
  ## Counts a call of `f` that is about to be made: as one, and as one more for each 32 steps
  ## of its `work`. Without a budget, nil, nothing is counted.
  ##
  ## Raises `PdfLimitError` when that passes `maxTintEvaluations`, and `PdfStoppedError` when
  ## `stop` says so.
  if tints != nil:
    let used = tints.used + 1 + f.work div WorkPerEvaluation
    if used > tints.clear:
      tints.look(used)
    tints.used = used

# One colour

func calGrayToRgb(s: ColorSpace, gray: float64): Rgb =
  let value = screenEncoded(pow(clip(gray, 0.0 .. 1.0), s.grayGamma))
  result = Rgb(red: value, green: value, blue: value)

func toRgb(linear: Vector3): Rgb =
  Rgb(
    red: screenEncoded(linear[0]),
    green: screenEncoded(linear[1]),
    blue: screenEncoded(linear[2]),
  )

func calRgbToRgb(s: ColorSpace, components: openArray[float64]): Rgb =
  var linear: Vector3 = [0.0, 0.0, 0.0]
  for i, value in linear.mpairs:
    value = pow(clip(components[i], 0.0 .. 1.0), s.gamma[i])
  result = toRgb(s.screenFromLinear * linear)

func labToRgb(s: ColorSpace, components: openArray[float64]): Rgb =
  # Poppler and MuPDF both take a and b as they are, whatever the ranges.
  const Any = -MaxNumber .. MaxNumber
  let shares = xyzFromLab(
    clip(components[0], 0.0 .. 100.0),
    clip(components[1], Any),
    clip(components[2], Any),
  )
  result = toRgb(s.screenFromShares * shares)

func cmykToRgb(components: openArray[float64]): Rgb =
  const Tint = 0.0 .. 1.0
  let color = screenFromInks(
    clip(components[0], Tint),
    clip(components[1], Tint),
    clip(components[2], Tint),
    clip(components[3], Tint),
  )
  result = Rgb(red: color[0], green: color[1], blue: color[2])

proc toRgb*(
  s: ColorSpace, components: openArray[float64], color: var Rgb, tints: TintBudget = nil
): bool {.gcsafe, raises: [PdfError].}

proc tintToRgb(
    s: ColorSpace, components: openArray[float64], color: var Rgb, tints: TintBudget
): bool =
  var inputs: array[MaxFunctionInputs, float64]
  var outputs: array[MaxFunctionOutputs, float64]
  for i, value in components:
    inputs[i] = clip(value, 0.0 .. 1.0)
  result = true
  tints.take(s.tint)
  try:
    s.tint.eval(
      inputs.toOpenArray(0, s.tint.inputCount - 1),
      outputs.toOpenArray(0, s.tint.outputCount - 1),
    )
  except PdfLimitError:
    # A limit says nothing about the colour, so that none is made up.
    raise
  except PdfError:
    result = false
    reset outputs
  let last = s.alternate[0].componentCount - 1
  result = s.alternate[0].toRgb(outputs.toOpenArray(0, last), color, tints) and result

proc toRgb*(
    s: ColorSpace,
    components: openArray[float64],
    color: var Rgb,
    tints: TintBudget = nil,
): bool =
  ## Sets `color` to a colour of the space, given in `componentCount` numbers. A number outside
  ## its range counts as the nearest in it, and NaN as 0. An index is rounded. Allocates nothing
  ## but when it returns false.
  ##
  ## Returns false when the function of a tint space has no value for these tints. `color` is
  ## then that of a function which gives zeros.
  ##
  ## Raises `PdfSyntaxError` for a wrong number of components, and `PdfLimitError` when the
  ## function passes `MaxCalculatorWork` or `MaxCalculatorStack`. Each call of a function
  ## counts in `tints` before it is made, and raises like `take`.
  if components.len != s.componentCount:
    raise colorError(
      "PDF colour space takes " & $s.componentCount & " numbers, given " &
        $components.len
    )
  result = true
  case s.kind
  of csGray:
    let gray = clip(components[0], 0.0 .. 1.0)
    color = Rgb(red: gray, green: gray, blue: gray)
  of csRgb:
    color = Rgb(
      red: clip(components[0], 0.0 .. 1.0),
      green: clip(components[1], 0.0 .. 1.0),
      blue: clip(components[2], 0.0 .. 1.0),
    )
  of csCmyk:
    color = cmykToRgb(components)
  of csCalGray:
    color = s.calGrayToRgb(components[0])
  of csCalRgb:
    color = s.calRgbToRgb(components)
  of csLab:
    color = s.labToRgb(components)
  of csIndexed:
    color = s.palette[int(clip(components[0], s.componentRange(0)) + 0.5)]
  of csTint:
    result = s.tintToRgb(components, color, tints)

# Many colours

type
  Pixel = array[3, byte]
  Components = array[MaxColorants, float64]

func toPixel(color: Rgb): Pixel =
  [
    byte(color.red * 255 + 0.5),
    byte(color.green * 255 + 0.5),
    byte(color.blue * 255 + 0.5),
  ]

proc sampleToRgb(
    s: ColorSpace, sample: openArray[byte], color: var Rgb, tints: TintBudget
): bool =
  # The bytes of an image or a table, one a component.
  var components: Components
  for i, value in sample:
    if s.kind == csIndexed:
      components[i] = float64(value)
    else:
      let range = s.componentRange(i)
      components[i] = range.a + (range.b - range.a) * (float64(value) / 255)
  result = s.toRgb(components.toOpenArray(0, sample.high), color, tints)

proc initIndexed*(
    base: ColorSpace, highestIndex: int, table: openArray[byte], tints: TintBudget = nil
): ColorSpace =
  ## Returns an Indexed space, whose colours are those of `base` that `table` lists, one byte a
  ## component. The colours are converted here, once.
  ##
  ## Raises `PdfSyntaxError` for an empty table and for a base that is itself Indexed, and
  ## like `toRgb` for a colour of the table.
  if base.kind == csIndexed:
    raise colorError("Indexed PDF colour space over another one")
  if table.len == 0:
    raise colorError("Indexed PDF colour space without a colour")
  var mended = base.mended
  let highest = clamp(highestIndex, 0, MaxPaletteIndex)
  if highest != highestIndex:
    mended.incl cmHighestIndex
  let size = base.componentCount
  if table.len < (highest + 1) * size:
    mended.incl cmTable
  var palette = newSeq[Rgb](highest + 1)
  var entry: array[MaxColorants, byte]
  for i, color in palette.mpairs:
    for j in 0 ..< size:
      let at = i * size + j
      entry[j] =
        if at < table.len:
          table[at]
        else:
          0
    if not base.sampleToRgb(entry.toOpenArray(0, size - 1), color, tints):
      mended.incl cmTableTint
  result = ColorSpace(kind: csIndexed, mended: mended, palette: palette)

proc convertSingles(
    s: ColorSpace,
    samples: openArray[byte],
    pixels: var openArray[byte],
    tints: TintBudget,
): int =
  # One component has 256 colours at most: each is worked out when it is first met.
  result = 0
  var colors: array[256, Pixel]
  var known, failed: set[byte]
  for i, sample in samples:
    if sample notin known:
      var color = Rgb()
      if not s.sampleToRgb([sample], color, tints):
        failed.incl sample
      colors[sample] = color.toPixel
      known.incl sample
    if sample in failed:
      inc result
    let pixel = colors[sample]
    pixels[i * 3] = pixel[0]
    pixels[i * 3 + 1] = pixel[1]
    pixels[i * 3 + 2] = pixel[2]

proc convertGroups(
    s: ColorSpace,
    samples: openArray[byte],
    pixels: var openArray[byte],
    tints: TintBudget,
): int =
  # Neighbours are often of one colour, which is then not worked out again.
  result = 0
  let size = s.componentCount
  var pixel: Pixel = [0, 0, 0]
  var worked = true
  for i in 0 ..< samples.len div size:
    let at = i * size
    if i == 0 or not equalMem(addr samples[at], addr samples[at - size], size):
      var color = Rgb()
      worked = s.sampleToRgb(samples.toOpenArray(at, at + size - 1), color, tints)
      pixel = color.toPixel
    if not worked:
      inc result
    for channel, value in pixel:
      pixels[i * 3 + channel] = value

proc toRgb8*(
    s: ColorSpace,
    samples: openArray[byte],
    pixels: var openArray[byte],
    tints: TintBudget = nil,
): int =
  ## Converts whole rows of an image: `componentCount` bytes a pixel become 3 bytes of red,
  ## green and blue. A byte of 0 to 255 stands for the `componentRange`, in an Indexed space for
  ## the index itself. Give many rows in one call: each call works out
  ## its colours anew.
  ##
  ## Returns how many pixels the function of a tint space had no value for: see `toRgb`.
  ##
  ## Raises `PdfSyntaxError` when `samples` ends within a pixel or `pixels` is not of the length
  ## that takes them all, and like `toRgb` for a colour. The function of a space of one
  ## component is called once for each different byte, any other for each pixel unlike the one
  ## before it.
  let count = samples.len div s.componentCount
  if samples.len != count * s.componentCount or pixels.len != count * 3:
    raise colorError(
      "pixels of a PDF colour space: " & $samples.len & " bytes do not become " &
        $pixels.len
    )
  result = 0
  case s.kind
  of csRgb:
    if count > 0:
      copyMem(addr pixels[0], addr samples[0], samples.len)
  of csCmyk:
    convertInks(samples, pixels)
  of csGray, csCalGray, csIndexed:
    result = s.convertSingles(samples, pixels, tints)
  of csCalRgb, csLab, csTint:
    if s.componentCount == 1:
      result = s.convertSingles(samples, pixels, tints)
    else:
      result = s.convertGroups(samples, pixels, tints)
