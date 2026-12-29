## Checks colour spaces and their colours in red, green and blue. Before the module existed,
## importing it failed.
##
## `oddInput` is the table of what files get wrong. Each cell was drawn as a one-page PDF by
## Poppler 22.12 (`pdftoppm`) and MuPDF 1.21 (`mutool draw`, built without ICC, so that it takes
## CalGray and CalRGB for device colours and is no witness for them). A note beside a cell gives
## what they drew, P for Poppler and M for MuPDF, where they differ from each other or from us.
##
## Guards, each removed alone, and the block that then failed: the clip of numbers `questions`,
## of NaN, the ends of a table, the clamp and the word on the highest index `oddDevice` and
## `oddIndexed`; a gamma above 0 and usable: `oddCalGray`; the light, the shares and the receptors
## of a white, its Y, and a usable matrix: `oddCalRgb`; a white below 0, the ends and the order of
## a range: `oddLab`; the refused bases and the empty table: `oddIndexed`; the clip of a tint, the
## refused colorants and depth, the word on counts: `oddTint`; catching a failed function, its
## outputs set back, the failure told, counted and noted for a table, the first pixel without a
## neighbour: `failingTint`; the clamp of mixed inks: `fourInks`; NaN on the curve of a screen:
## `encodedForScreens`; comparing whole neighbours and rounding inks: `pixelsAreColors`; the
## counts of numbers, samples and pixels: `wrongLengths`; that a limit is no failed function:
## `limitInATint`; the room for a call, what a long one counts, and that no budget is needed:
## `countedTints`.

import std/[assertions, math, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser]
import nimPDFio/paint/[cie, cmyk, color, functions]
import ./fuzz/fpaintcolor

const
  D65 = [0.9505, 1.0, 1.089]
  D50 = [0.9642, 1.0, 0.8249]
  ScreenGamma = [2.2, 2.2, 2.2]
  ScreenMatrix =
    [0.4124, 0.2126, 0.0193, 0.3576, 0.7152, 0.1192, 0.1805, 0.0722, 0.9505]
  Primaries = [0xff'u8, 0, 0, 0, 0xff, 0, 0, 0, 0xff]
  Spread = "{dup 1 exch sub exch 0.5 mul 0}" # Red falls and green rises with the tint.

proc noObjects(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
  toPdf()

proc calculator(program: string, outputs = 3, domain = "0 1"): PdfFunction =
  let dict =
    "<</FunctionType 4/Domain[" & domain & "]/Range[" & repeat("0 1 ", outputs) & "]>>"
  var pos = 0
  let parsed = parseObject(dict.toOpenArrayByte(0, dict.high), pos)
  result = parseFunction(toPdf(parsed.dictVal, program), noObjects)

proc spot(tint: PdfFunction, alternate = DeviceRgb): ColorSpace =
  initTintSpace(@["Spot"], alternate, tint)

proc screen(s: ColorSpace, components: openArray[float64]): array[3, int] =
  ## The colour in steps of 255.
  var color = Rgb()
  discard s.toRgb(components, color)
  result = [
    int(color.red * 255 + 0.5),
    int(color.green * 255 + 0.5),
    int(color.blue * 255 + 0.5),
  ]

proc pixels(s: ColorSpace, samples: openArray[byte]): seq[byte] =
  result = newSeq[byte](samples.len div s.componentCount * 3)
  discard s.toRgb8(samples, result)

template refused(part: string, body: untyped) =
  ## The body raises a syntax error whose message holds `part`.
  block:
    var message = "no error"
    try:
      body
    except PdfSyntaxError as error:
      message = error.msg
      doAssert error.offset == -1, "an offset into no file"
    doAssert part in message, "expected '" & part & "': " & message

template limited(expected: string, body: untyped) =
  block:
    var got = "no error"
    try:
      body
    except PdfLimitError as error:
      got = error.limit
    doAssert got == expected, "limit " & got

proc drawn(
    cell: string,
    s: ColorSpace,
    components: openArray[float64],
    expected: array[3, int],
    mends: set[ColorMend] = {},
) =
  let got = s.screen(components)
  doAssert got == expected, cell & ": " & $got & " instead of " & $expected
  doAssert s.mends == mends, cell & ": told " & $s.mends

block questions:
  let lab = initLab(D50, -20.0 .. 30.0, 5.0 .. 90.0)
  let indexed = initIndexed(DeviceRgb, 2, Primaries)
  let two =
    initTintSpace(@["Gold", "None"], DeviceGray, calculator("{add}", 1, "0 1 0 1"))
  let spaces = {
    csGray: DeviceGray,
    csRgb: DeviceRgb,
    csCmyk: DeviceCmyk,
    csCalGray: initCalGray(D65),
    csCalRgb: initCalRgb(D65),
    csLab: lab,
    csIndexed: indexed,
    csTint: two,
  }
  for (kind, space) in spaces:
    doAssert space.kind == kind
    doAssert space.mends == {}
  doAssert spaces.mapIt(it[1].componentCount) == @[1, 3, 4, 1, 3, 3, 1, 2]
  doAssert ColorSpace().kind == csGray, "a page starts with DeviceGray"

  doAssert DeviceCmyk.componentRange(3) == 0.0 .. 1.0
  doAssert [0, 1, 2].mapIt(lab.componentRange(it)) ==
    @[0.0 .. 100.0, -20.0 .. 30.0, 5.0 .. 90.0]
  doAssert indexed.componentRange(0) == 0.0 .. 2.0

  # Black in CMYK is black ink alone, a tint starts at full ink, and 0 is brought into a range.
  doAssert [0, 1, 2, 3].mapIt(DeviceCmyk.initialValue(it)) == @[0.0, 0, 0, 1]
  doAssert [0, 1].mapIt(two.initialValue(it)) == @[1.0, 1]
  doAssert [0, 1, 2].mapIt(lab.initialValue(it)) == @[0.0, 0, 5]
  doAssert indexed.initialValue(0) == 0 and DeviceRgb.initialValue(1) == 0

block colorantNames:
  # /None beside another colorant, and /All beside another, are names like any other.
  proc named(names: varargs[string]): ColorSpace =
    let domain = repeat("0 1 ", names.len)
    initTintSpace(
      @names, DeviceGray, calculator("{" & "pop ".repeat(names.len) & "0}", 1, domain)
    )

  doAssert named("Gold").colorantUse == cuNamed
  doAssert named("All").colorantUse == cuAll
  doAssert named("None").colorantUse == cuNone
  doAssert named("None", "None").colorantUse == cuNone
  doAssert named("None", "Gold").colorantUse == cuNamed
  doAssert named("All", "Gold").colorantUse == cuNamed
  doAssert DeviceCmyk.colorantUse == cuNamed
  doAssert named("None", "Gold").colorants == @["None", "Gold"]
  doAssert DeviceCmyk.colorants.len == 0

block oddDevice:
  # Without the clip to 0 to 1 all fail, without its line on NaN the last three.
  drawn("grey below", DeviceGray, [-0.5], [0, 0, 0])
  drawn("grey above", DeviceGray, [1.5], [255, 255, 255])
  drawn("RGB outside", DeviceRgb, [2.0, -1, 0.5], [255, 0, 128])
  drawn("CMYK outside", DeviceCmyk, [2.0, -1, 0, 0], [0, 173, 239])
    # P 0 84 255, M 0 255 255
  drawn("infinite", DeviceRgb, [Inf, NegInf, 1], [255, 0, 255])
  drawn("NaN grey", DeviceGray, [NaN], [0, 0, 0])
  drawn("NaN in RGB", DeviceRgb, [1.0, NaN, 0], [255, 0, 0])
  drawn("NaN in CMYK", DeviceCmyk, [1.0, NaN, NaN, 0], [0, 173, 239])

block oddCalGray:
  # Poppler does not adapt the white: it draws a grey as 140 125 123.
  drawn("grey", initCalGray(D65, 2.2), [0.5], [128, 128, 128])
  drawn("no gamma", initCalGray(D65), [0.5], [188, 188, 188]) # P 204 183 180
  drawn("above", initCalGray(D65, 2.2), [1.5], [255, 255, 255])
  drawn("below", initCalGray(D65, 2.2), [-0.5], [0, 0, 0])
  drawn("NaN", initCalGray(D65, 2.2), [NaN], [0, 0, 0])
  for white in [
    [0.0, 0, 0], # P black
    [0.95, 0, 1.09], # No light at all, yet coloured.
    [95.0, 100, 109], # P 9 7 7
  ]:
    drawn(
      "white " & $white, initCalGray(white, 2.2), [0.5], [128, 128, 128], {cmWhitePoint}
    )
  for gamma in [0.0, -1, NaN, Inf]: # P white for the first two
    drawn("gamma " & $gamma, initCalGray(D65, gamma), [0.5], [188, 188, 188], {cmGamma})

block oddCalRgb:
  proc space(
      white: array[3, float64], gamma = ScreenGamma, matrix = ScreenMatrix
  ): ColorSpace =
    initCalRgb(white, gamma, matrix)

  const Color = [0.8, 0.5, 0.2]
  drawn("colour", space(D65), Color, [205, 128, 47])
  drawn("outside", space(D65), [2.0, 0.5, -1], [255, 128, 0]) # P black
  drawn("NaN", space(D65), [NaN, 0.5, NaN], space(D65).screen([0.0, 0.5, 0]))
  drawn("no matrix", initCalRgb(D65), Color, [255, 115, 109])
  # A white other than that of the screen is shown as white all the same.
  const PaperMatrix =
    [0.4361, 0.2225, 0.0139, 0.3851, 0.7169, 0.0971, 0.1431, 0.0606, 0.7141]
  drawn(
    "paper white", space(D50, [1.0, 1, 1], PaperMatrix), [1.0, 1, 1], [255, 255, 255]
  )
  # The colours of a white with another Y are taken by the shares of its X, Y and Z.
  drawn(
    "white in percent",
    space([95.05, 100, 108.9]),
    Color,
    [205, 128, 47],
    {cmWhitePoint},
  ) # P 18 7 1
  drawn(
    "half a white", space([0.47525, 0.5, 0.5445]), Color, [205, 128, 47], {cmWhitePoint}
  ) # P 255 176 68
  for white in [
    [0.0, 0, 0], # P black
    [-0.1, 1, 1], # Fails without the check of X and Z.
    [2.0, 1, -0.001],
    [5.0, 1, 1], # Fails without the check of the receptors.
    [Inf, 1, 1],
    [1.0, 1, Inf],
    [NaN, 1, 1],
    [1.0, NaN, 1],
    [1.0, Inf, 1],
  ]:
    drawn("white " & $white, space(white), Color, [205, 128, 47], {cmWhitePoint})
  drawn("gamma 0", space(D65, [2.2, 0, 2.2]), Color, [205, 188, 47], {cmGamma})
  for value in [NaN, Inf, 1e39]:
    var matrix = ScreenMatrix
    matrix[4] = value
    drawn(
      "matrix with " & $value,
      space(D65, matrix = matrix),
      [0.0, 0, 0],
      [0, 0, 0],
      {cmMatrix},
    )
    doAssert space(D65, [1.0, 1, 1], matrix).screen(Color) == [255, 115, 109]

block oddLab:
  # MuPDF knows no white point: it draws the first as 149 94 61.
  const Color = [50.0, 20, 30]
  drawn("colour", initLab(D50), Color, [161, 105, 69])
  drawn("screen white", initLab(D65), Color, [164, 105, 69])
  drawn("white", initLab(D50), [100.0, 0, 0], [255, 255, 255])
  drawn("L above", initLab(D50), [150.0, 20, 30], [255, 240, 197])
    # P white, M 255 235 190
  drawn("L below", initLab(D50), [-5.0, 0, 0], [0, 0, 0])
  drawn("NaN", initLab(D50), [50.0, NaN, NaN], initLab(D50).screen([50.0, 0, 0]))
  drawn("infinite", initLab(D50), [50.0, Inf, 0], [255, 0, 255])
  # Both programs take a and b as they are, past their range.
  let narrow = initLab(D50, -10.0 .. 10.0, -10.0 .. 10.0)
  drawn("a above", narrow, [50.0, 60, 30], [212, 61, 73])
  drawn("white 0", initLab([0.0, 0, 0]), Color, [164, 105, 69], {cmWhitePoint}) # P black
  # No light is negative, though its shares are those of a white.
  drawn(
    "white below 0",
    initLab([-0.9642, -1, -0.8249]),
    Color,
    [164, 105, 69],
    {cmWhitePoint},
  )
  drawn(
    "white in percent",
    initLab([96.42, 100, 82.49]),
    Color,
    [161, 105, 69],
    {cmWhitePoint},
  )
  for range in [100.0 .. -100.0, NaN .. 5.0, 5.0 .. NaN, NegInf .. 5.0, 5.0 .. Inf]:
    for space in [initLab(D50, bRange = range), initLab(D50, aRange = range)]:
      drawn("range " & $range, space, Color, [161, 105, 69], {cmRange})
      doAssert [1, 2].mapIt(space.componentRange(it)) ==
        @[-100.0 .. 100.0, -100.0 .. 100.0]

block oddIndexed:
  let primaries = initIndexed(DeviceRgb, 2, Primaries)
  drawn("index", primaries, [1.0], [0, 255, 0])
  drawn("index above", primaries, [7.0], [0, 0, 255]) # P black, in an image as here
  drawn("index below", primaries, [-1.0], [255, 0, 0])
  drawn("index of 0.6", primaries, [0.6], [0, 255, 0]) # M the first
  drawn("index of 1.4", primaries, [1.4], [0, 255, 0])
  drawn("infinite index", primaries, [Inf], [0, 0, 255])
  drawn("NaN index", primaries, [NaN], [255, 0, 0])
  doAssert primaries.pixels([1'u8, 2, 3, 255, 0]) ==
    @[0'u8, 255, 0, 0, 0, 255, 0, 0, 255, 0, 0, 255, 255, 0, 0]

  # Poppler refuses a short table, MuPDF fills it up.
  let short = initIndexed(DeviceRgb, 2, [0xff'u8, 0, 0, 0x80])
  drawn("half an entry", short, [1.0], [128, 0, 0], {cmTable})
  drawn("no entry", short, [2.0], [0, 0, 0], {cmTable})
  drawn("longer table", initIndexed(DeviceRgb, 1, Primaries), [2.0], [0, 255, 0])

  let high = initIndexed(DeviceRgb, 300, Primaries)
  drawn("highest index above", high, [1.0], [0, 255, 0], {cmHighestIndex, cmTable})
  doAssert high.componentRange(0) == 0.0 .. 255.0
  let low = initIndexed(DeviceRgb, -1, Primaries)
  drawn("highest index below", low, [2.0], [255, 0, 0], {cmHighestIndex})
  doAssert low.componentRange(0) == 0.0 .. 0.0
  discard initIndexed(DeviceRgb, int.high, Primaries)
  discard initIndexed(DeviceRgb, int.low, Primaries)

  refused("without a colour"):
    discard initIndexed(DeviceRgb, 2, []) # P refuses, M black
  refused("over another one"):
    discard initIndexed(primaries, 1, [1'u8, 2]) # P takes the red, M refuses

  # The bytes of a table spread over the range of each component.
  drawn(
    "over Lab",
    initIndexed(initLab(D50), 0, [0x80'u8, 0xa0, 0xc0]),
    [0.0],
    [172, 101, 28],
  )
  let grey = initIndexed(initCalGray([0.0, 0, 0]), 0, [0'u8])
  doAssert grey.mends == {cmWhitePoint}, "the mend of the base is not told"

block oddTint:
  drawn("tint", spot(calculator(Spread)), [0.5], [128, 64, 0])
  drawn("below", spot(calculator(Spread)), [-0.5], [255, 0, 0])
  drawn("above", spot(calculator(Spread)), [1.5], [0, 128, 0]) # P 0 191 0
  drawn("NaN", spot(calculator(Spread)), [NaN], [255, 0, 0])
  # A tint ends at 1 even if the function would take more. P 223 0 0.
  let wide = spot(calculator("{4 div 0.5 add 0 0}", domain = "-9 9"))
  drawn("above, wide domain", wide, [1.5], [191, 0, 0])

  # Poppler refuses too few outputs and too many inputs, MuPDF counts what lacks as 0.
  drawn(
    "2 of 3 outputs",
    spot(calculator("{0.5}", 2)),
    [0.5],
    [128, 128, 0],
    {cmTintOutputs},
  )
  let four = spot(calculator("{0.5 0.25 1}", 4))
  drawn("4 of 3 outputs", four, [0.5], [128, 128, 64], {cmTintOutputs})
  let twoInputs = spot(calculator("{0.25}", 3, "0 1 0 1"))
  drawn("2 inputs for 1", twoInputs, [0.5], [128, 0, 64], {cmTintInputs})
  let oneInput = initTintSpace(@["A", "B"], DeviceRgb, calculator(Spread))
  drawn("1 input for 2", oneInput, [0.5, 0.25], [128, 64, 0], {cmTintInputs})

  # M refuses both of these.
  let halves = calculator("{pop 0.5 0.25}", 2)
  drawn(
    "over a tint",
    spot(halves, spot(calculator(Spread))),
    [0.5],
    [128, 64, 0],
    {cmTintOutputs},
  )
  let first = initIndexed(DeviceRgb, 2, Primaries)
  drawn("over Indexed", spot(calculator("{0 mul}", 1), first), [0.5], [255, 0, 0])
  # The mend of the alternate space is told.
  let broken = spot(calculator("{0 0}"), initLab([0.0, 0, 0]))
  doAssert broken.mends == {cmWhitePoint}

  refused("no colorant"):
    discard initTintSpace(@[], DeviceRgb, calculator(Spread))
  limited("maxColorants"):
    discard
      initTintSpace(newSeq[string](MaxColorants + 1), DeviceRgb, calculator(Spread))
  discard initTintSpace(newSeq[string](MaxColorants), DeviceRgb, calculator(Spread))
  var nested = DeviceGray
  for i in 1 .. MaxTintDepth:
    nested = spot(calculator("{}", 1), nested)
  drawn("nested as deep as can be", nested, [0.2], [51, 51, 51])
  limited("maxTintDepth"):
    discard spot(calculator("{}", 1), nested)

block failingTint:
  # Both programs draw black where the function fails, as for a function that gives zeros.
  let failing = spot(calculator("{0.5 gt {1 1 add copy 1} {1 0 1} ifelse}"))
  var color = Rgb(red: 0.5, green: 0.5, blue: 0.5)
  doAssert not failing.toRgb([1.0], color)
  doAssert color == Rgb()
  doAssert failing.toRgb([0.5], color)
  doAssert color == Rgb(red: 1, blue: 1)
  # The last output is there before the first turns out to be no number.
  doAssert not spot(calculator("{pop true 0 1}")).toRgb([1.0], color)
  doAssert color == Rgb()
  # Zeros of ink are white, not black, and a failure below another tint space is told.
  let inks = spot(calculator("{0.5 gt {1 1 add copy 1} {1 0 1} ifelse}"), DeviceCmyk)
  doAssert not inks.toRgb([1.0], color)
  doAssert color == Rgb(red: 1, green: 1, blue: 1)
  doAssert not spot(calculator("{}", 1), inks).toRgb([1.0], color)

  # Pixels that fail are counted, one by one, also where neighbours are of one colour.
  var pixels = newSeq[byte](12)
  doAssert failing.toRgb8([255'u8, 0, 255, 128], pixels) == 3
  doAssert pixels == @[0'u8, 0, 0, 255, 0, 255, 0, 0, 0, 0, 0, 0]
  let pair = initTintSpace(
    @["A", "B"],
    DeviceRgb,
    calculator("{add 0.5 gt {1 1 add copy 1} {1 0 1} ifelse}", 3, "0 1 0 1"),
  )
  doAssert pair.toRgb8([255'u8, 0, 255, 0, 0, 0, 255, 0], pixels) == 3
  doAssert pixels == @[0'u8, 0, 0, 0, 0, 0, 255, 0, 255, 0, 0, 0]
  doAssert initIndexed(failing, 1, [0'u8, 255]).mends == {cmTableTint}
  doAssert initIndexed(failing, 1, [0'u8, 1]).mends == {}

block limitInATint:
  # A limit is no missing value: it is raised by its name from every way to a colour, also
  # from below another tint space.
  let
    heavy = spot(
      calculator("{" & "7 ".repeat(97) & "97 1 roll ".repeat(1100) & "}"), DeviceRgb
    )
    full = spot(calculator("{" & "dup ".repeat(100) & "}"))
  var
    color = Rgb()
    pixels = newSeq[byte](3)
  for (space, limit) in [
    (heavy, "maxCalculatorWork"),
    (spot(calculator("{}", 1), heavy), "maxCalculatorWork"),
    (full, "maxCalculatorStack"),
  ]:
    limited(limit):
      discard space.toRgb([0.5], color)
    limited(limit):
      discard space.toRgb8([128'u8], pixels)
    limited(limit):
      discard initIndexed(space, 0, [128'u8])

block countedTints:
  proc taken(run: proc(tints: TintBudget)): int =
    ## What a conversion counts. It passes a limit of that, and none that is one less.
    let free = TintBudget(most: int.high)
    run(free)
    result = free.used
    run(TintBudget(most: result))
    if result > 0:
      limited("maxTintEvaluations"):
        run(TintBudget(most: result - 1))

  let
    light = spot(calculator(Spread))
    pair = initTintSpace(@["A", "B"], DeviceRgb, calculator("{0}", domain = "0 1 0 1"))
    # 100 steps and three values turned: one call and three times 32 of them.
    long = spot(calculator("{dup dup " & "pop dup ".repeat(47) & "1 mul 3 1 roll}"))
    palette = initIndexed(light, 255, newSeq[byte](256))
  proc single(space: ColorSpace, components: seq[float64]): int =
    taken(
      proc(tints: TintBudget) =
        var color = Rgb()
        discard space.toRgb(components, color, tints)
    )

  proc row(space: ColorSpace, samples: seq[byte]): int =
    taken(
      proc(tints: TintBudget) =
        var pixels = newSeq[byte](samples.len div space.componentCount * 3)
        discard space.toRgb8(samples, pixels, tints)
    )

  doAssert light.single(@[0.5]) == 1
  doAssert long.single(@[0.5]) == 4
  # Each space that a colour goes through counts.
  doAssert spot(calculator("{}", 1), light).single(@[0.5]) == 2
  for space in [DeviceGray, DeviceRgb, DeviceCmyk, initLab(D50), palette]:
    let components = newSeq[float64](space.componentCount)
    doAssert space.single(components) == 0, $space.kind
    doAssert space.row(newSeq[byte](components.len)) == 0, $space.kind
  # A row of one ink calls for each tint once, one of two for each change.
  doAssert light.row(@[1'u8, 2, 1, 2, 1, 1]) == 2
  doAssert pair.row(@[1'u8, 2, 1, 2, 3, 4, 1, 2]) == 3
  doAssert taken(
    proc(tints: TintBudget) =
      discard initIndexed(light, 2, [1'u8, 1, 1], tints)
  ) == 3

block fourInks:
  # Colours drawn by Poppler: the sixteen corners, first cyan, then some between. The formula
  # is never more than 1 off. MuPDF, which subtracts the inks from white, is 41 off on average
  # and 115 at most.
  const Drawn = {
    [0.0, 0, 0, 0]: [255, 255, 255],
    [1.0, 0, 0, 0]: [0, 173, 239],
    [0.0, 1, 0, 0]: [236, 0, 140],
    [1.0, 1, 0, 0]: [46, 49, 146],
    [0.0, 0, 1, 0]: [255, 242, 0],
    [1.0, 0, 1, 0]: [0, 166, 80],
    [0.0, 1, 1, 0]: [237, 28, 36],
    [1.0, 1, 1, 0]: [54, 54, 57],
    [0.0, 0, 0, 1]: [35, 31, 32],
    [1.0, 0, 0, 1]: [0, 15, 36],
    [0.0, 1, 0, 1]: [36, 0, 0],
    [1.0, 1, 0, 1]: [0, 0, 2],
    [0.0, 0, 1, 1]: [28, 26, 0],
    [1.0, 0, 1, 1]: [0, 19, 0],
    [0.0, 1, 1, 1]: [34, 0, 0],
    [1.0, 1, 1, 1]: [0, 0, 0],
    [0.5, 0, 0, 0]: [128, 214, 247],
    [0.0, 0.5, 0, 0]: [245, 128, 197],
    [0.0, 0, 0.5, 0]: [255, 248, 128],
    [0.0, 0, 0, 0.5]: [145, 143, 143],
    [0.5, 0.5, 0.5, 0]: [135, 121, 119],
    [0.25, 0.5, 0.75, 0.1]: [174, 116, 65],
    [0.7, 0.2, 0.4, 0.3]: [61, 119, 114],
    [0.1, 0.9, 0.6, 0.2]: [182, 34, 66],
    [0.5, 0.5, 0.5, 0.5]: [76, 66, 64],
    [0.3, 0.3, 0.3, 0.8]: [55, 47, 45],
  }
  for i, (inks, expected) in Drawn:
    let got = DeviceCmyk.screen(inks)
    for channel in 0 .. 2:
      let off = abs(got[channel] - expected[channel])
      doAssert off <= (if i < 16: 0 else: 1), $inks & ": " & $got
  # No rounding error leaves 0 to 1.
  var random = initRand(7)
  for i in 1 .. 20_000:
    let inks = newSeqWith(4, [0.0, 1.0, random.rand(1.0)][random.rand(2)])
    var color = Rgb()
    discard DeviceCmyk.toRgb(inks, color)
    for value in [color.red, color.green, color.blue]:
      doAssert value in 0.0 .. 1.0, $inks & ": " & $color

block encodedForScreens:
  # The two ends of the curve meet, and what is no number is black, not white.
  doAssert screenEncoded(NaN) == 0 and screenEncoded(-1) == 0 and
    screenEncoded(NegInf) == 0
  doAssert screenEncoded(1) == 1 and screenEncoded(Inf) == 1
  doAssert abs(screenEncoded(0.0031308) - screenEncoded(0.0031309)) < 1e-5
  doAssert abs(screenEncoded(0.0031308) - 0.04045) < 1e-5

block pixelsAreColors:
  # Whole rows give the bytes that one colour at a time gives, in every space, over more pixels
  # than are worked on at once.
  var random = initRand(1)
  let pair =
    initTintSpace(@["A", "B"], DeviceCmyk, calculator("{2 copy mul 0}", 4, "0 1 0 1"))
  for space in [
    DeviceGray,
    DeviceRgb,
    DeviceCmyk,
    initCalGray(D65, 1.8),
    initCalRgb(D65, ScreenGamma, ScreenMatrix),
    initLab(D50, -20.0 .. 90.0),
    initIndexed(DeviceRgb, 2, Primaries),
    spot(calculator(Spread)),
    pair,
  ]:
    let size = space.componentCount
    var samples = newSeq[byte](1001 * size)
    for i, sample in samples.mpairs:
      # Runs of one colour, and neighbours that differ in one component.
      sample =
        if i >= size and random.rand(3) > 0:
          samples[i - size]
        else:
          byte(random.rand(255))
    let got = space.pixels(samples)
    var roundedOtherwise = 0
    for i in 0 .. 1000:
      var components = newSeq[float64](size)
      for j, value in components.mpairs:
        let sample = float64(samples[i * size + j])
        let range = space.componentRange(j)
        value =
          if space.kind == csIndexed:
            sample
          else:
            range.a + (range.b - range.a) * (sample / 255)
      let expected = space.screen(components)
      for channel in 0 .. 2:
        # The inks of many pixels are mixed in float32: a half may round the other way.
        let off = abs(int(got[i * 3 + channel]) - expected[channel])
        doAssert off <= (if space.kind == csCmyk: 1 else: 0),
          $space.kind & " pixel " & $i
        roundedOtherwise += off
    doAssert roundedOtherwise < 10, $roundedOtherwise & " channels are 1 off"

block wrongLengths:
  var color = Rgb()
  refused("takes 3 numbers, given 2"):
    discard DeviceRgb.toRgb([0.0, 0], color)
  refused("takes 1 numbers, given 0"):
    discard DeviceGray.toRgb([], color)
  refused("takes 4 numbers, given 5"):
    discard DeviceCmyk.toRgb([0.0, 0, 0, 0, 0], color)
  var pixels = newSeq[byte](6)
  for space in [DeviceGray, DeviceRgb, DeviceCmyk, initLab(D50)]:
    let size = space.componentCount
    refused("do not become 6"):
      discard space.toRgb8(newSeq[byte](size), pixels)
    refused("do not become 6"):
      discard space.toRgb8(newSeq[byte](size * 3), pixels)
    if size > 1:
      refused("do not become 6"):
        discard space.toRgb8(newSeq[byte](size * 2 + 1), pixels)
    doAssert space.toRgb8([], pixels.toOpenArray(0, -1)) == 0
  # The loop over the inks runs without checks, so that it makes sure itself.
  doAssertRaises(AssertionDefect):
    convertInks([0'u8, 0, 0, 0], pixels)
  doAssertRaises(AssertionDefect):
    convertInks([0'u8, 0, 0, 0, 0, 0, 0, 0, 0], pixels)

block noAllocation:
  let spaces = [
    DeviceGray,
    DeviceRgb,
    DeviceCmyk,
    initCalGray(D65, 1.8),
    initCalRgb(D65),
    initLab(D50),
    initIndexed(DeviceRgb, 2, Primaries),
    spot(calculator(Spread)),
    spot(calculator("{0}", 2)),
    spot(calculator("{}", 1), spot(calculator(Spread))),
  ]
  const Components = [0.1, 0.7, 0.3, 0.2]
  var color = Rgb()
  let start = getAllocStats()
  for space in spaces.items:
    discard space.toRgb(Components.toOpenArray(0, space.componentCount - 1), color)
  let converted = getAllocStats()
  doAssert converted == start, "a colour allocated memory"
  # The counter runs only with the define in this file's .nims.
  discard newSeq[int](spaces.len)
  doAssert getAllocStats() != converted, "allocations are not counted"

block fuzzTwin:
  for i, seed in colorSeeds():
    doAssert checkColors(seed.toOpenArrayByte(0, seed.high)), "seed " & $i
  var random = initRand(3)
  var made = 0
  for i in 1 .. 20_000:
    var data = newSeq[byte](random.rand(1 .. 120))
    for value in data.mitems:
      value = byte(random.rand(255))
    if checkColors(data):
      inc made
  doAssert made > 10_000, "most inputs make no space"
