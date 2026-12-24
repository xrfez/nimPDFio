## Checks the way from the samples of an image to pixels. Before the module existed, importing
## it failed.
##
## The blocks from `scenario` to `cutData` are the table of what files get wrong: the samples 00
## 55 AA FF in gray, drawn by Poppler and MuPDF. A note beside a case gives what they drew, P for
## Poppler and M for MuPDF, where they differ from each other or from us.
##
## Guards, each removed alone, and the block that then failed: the counts of numbers, finite
## ones, the word on both, the clip of shares, the cut to 1/65536: `decodeOfGray` and
## `decodeOfAnotherLength`; bytes that need no table: `scenario`; a range of no width:
## `kindsOfSpaces`; the clip and the rounding of an index: `indexed`; the word on failed colours:
## `coloursWithoutValue`; the cut, the clips, the order and the word on a key: `colorKeys`; the
## 0.5 and the finite number of a stencil: `stencils`; the rows that count, the word on them and
## what fills the others: `cutData`; every check of sizes, bits, components, limit and length:
## `refusals`; a band of at least one row: `wideRow`.

import std/[assertions, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser]
import nimPDFio/images/raw
import nimPDFio/paint/[color, functions, images]

const
  NoLimit = high(int)
  Four = "\x00\x55\xAA\xFF"
  Huge = 1 shl 31 # A side whose square no memory holds: refused before memory is taken.

proc picture(
    samples: string,
    width: int,
    height = 1,
    bits = 8,
    components = 1,
    rows = height,
    status = dsWhole,
): RawImage =
  RawImage(
    width: width,
    height: height,
    components: components,
    bitsPerComponent: bits,
    samples: samples,
    status: status,
    decodedRows: rows,
  )

proc hex(bytes: openArray[byte]): string =
  bytes.mapIt(it.toHex).join(" ")

proc check(
    image: DecodedImage, pixels: string, alpha = "", mends: set[ImageMend] = {}
) =
  doAssert image.pixels.hex == pixels, "pixels " & image.pixels.hex
  doAssert image.alpha.hex == alpha, "alpha " & image.alpha.hex
  doAssert image.mends == mends, "mends " & $image.mends

proc gray(decode, key: openArray[float64] = [], samples = Four): DecodedImage =
  samples.picture(samples.len).decodeImage(DeviceGray, decode, key, NoLimit)

proc stencil(
    decode: openArray[float64], samples = "\x50", width = 4, height = 1, rows = height
): DecodedImage =
  samples.picture(width, height, bits = 1, rows = rows).decodeStencil(decode, NoLimit)

let palette = initIndexed(DeviceGray, 2, [0x10'u8, 0x20, 0x30])
let ramp = initIndexed(DeviceGray, 3, [0'u8, 0x11, 0x22, 0x33])

proc grays(values: varargs[string]): string =
  ## The pixels of gray colours in red, green and blue.
  values.mapIt([it, it, it].join(" ")).join(" ")

block scenario:
  let image = gray([1.0, 0], [0.0, 0])
  image.check("FF AA 55 00", "00 FF FF FF")
  doAssert (image.width, image.height, int(image.channels)) == (4, 1, 1)

block decodeOfGray:
  gray().check("00 55 AA FF")
  gray([0.0, 1]).check("00 55 AA FF")
  gray([1.0, 0]).check("FF AA 55 00")
  gray([0.0, 0.5]).check("00 2A 55 80") # M 7F at the end
  gray([-1.0, 2]).check("00 00 FF FF")
  gray([0.5, 0.5]).check("80 80 80 80") # M 7F
  gray([-1e308, 1e308]).check("00 00 FF FF") # Their difference is no float64.

block decodeOfAnotherLength:
  gray([1.0, 0, 5, 5]).check("FF AA 55 00")
  gray([1.0, 0, NaN]).check("FF AA 55 00")
  gray([1.0]).check("00 55 AA FF", mends = {imDecode})
    # P nothing, M 0 for the missing one
  for number in [NaN, Inf, -Inf]:
    gray([1.0, number]).check("00 55 AA FF", mends = {imDecode})
    gray([number, 0.0]).check("00 55 AA FF", mends = {imDecode})
  let rgb = "\x00\x55\xAA".picture(1, components = 3)
  rgb.decodeImage(DeviceRgb, [1.0, 0, 1, 0, 1], [], NoLimit).check(
    "00 55 AA", mends = {imDecode}
  )

block numbersOfBits:
  # A row of 3 pixels ends within a byte, but for 8 and 16 bits; its other bits are set.
  proc drawn(samples: string, bits: int): DecodedImage =
    samples.picture(3, 2, bits).decodeImage(DeviceGray, [], [], NoLimit)

  "\x5F\xBF".drawn(1).check("00 FF 00 FF 00 FF")
  "\x1B\xE7".drawn(2).check("00 55 AA FF AA 55")
  "\x0F\x5F\xA1\x2F".drawn(4).check("00 FF 55 AA 11 22")
  "\x00\x55\xAA\xFF\x01\x02".drawn(8).check("00 55 AA FF 01 02")
  "\x00\x00\x55\x55\xFF\xFF\x80\x80\x00\xFF\x7F\x7F".drawn(16).check(
    "00 55 FF 80 01 7F"
  )
  # 0, 1 and 7; then 6, 5 and 4. P scales them wrongly, M draws nothing.
  "\x07\xFF\xD6\x7F".drawn(3).check("00 24 FF DB B6 92")
  # 000, 555 and FFF; then 800, 00F and 008. M draws nothing.
  "\x00\x05\x55\xFF\xFF\x80\x00\x0F\x00\x8F".drawn(12).check("00 55 FF 80 01 00")

block kindsOfSpaces:
  proc drawn(
      samples: string, space: ColorSpace, decode: openArray[float64] = []
  ): DecodedImage =
    result = samples.picture(1, components = samples.len).decodeImage(
        space, decode, [], NoLimit
      )
    doAssert int(result.channels) == (if space.kind == csGray: 1 else: 3)

  proc direct(space: ColorSpace, samples: openArray[byte]): string =
    var pixels = newSeq[byte](3)
    discard space.toRgb8(samples, pixels)
    result = pixels.hex

  "\x01\x02\x03".drawn(DeviceRgb).check("01 02 03")
  "\x01\x02\x03".drawn(DeviceRgb, [1.0, 0, 0, 1, 1, 0]).check("FE 02 FC")
  let d65 = [0.9505, 1.0, 1.089]
  let lab = initLab(d65)
  let calGray = initCalGray(d65)
  let calRgb = initCalRgb(d65)
  let program = "<</FunctionType 2/Domain[0 1]/N 1/C0[1 1 1]/C1[1 0 0]>>"
  var pos = 0
  let dict = parseObject(program.toOpenArrayByte(0, program.high), pos)
  proc noObjects(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
    toPdf()

  let tint = initTintSpace(@["Spot"], DeviceRgb, parseFunction(dict, noObjects))
  "\x10\x20\x30\x40".drawn(DeviceCmyk).check(
    DeviceCmyk.direct([0x10'u8, 0x20, 0x30, 0x40])
  )
  "\x10\x20\x30\x40".drawn(DeviceCmyk, [1.0, 0, 1, 0, 1, 0, 1, 0]).check(
    DeviceCmyk.direct([0xEF'u8, 0xDF, 0xCF, 0xBF])
  )
  "\x40".drawn(calGray).check(calGray.direct([0x40'u8]))
  "\x40".drawn(calGray, [1.0, 0]).check(calGray.direct([0xBF'u8]))
  "\x40\x50\x60".drawn(calRgb).check(calRgb.direct([0x40'u8, 0x50, 0x60]))
  "\x40".drawn(tint).check("FF BF BF")
  "\x40".drawn(tint, [1.0, 0]).check("FF 40 40")
  # The numbers of Lab spread over 0 to 100 and -100 to 100, and so does its /Decode.
  "\x80\xA0\xC0".drawn(lab).check(lab.direct([0x80'u8, 0xA0, 0xC0]))
  "\x80\xA0\xC0".drawn(lab, [0.0, 100, -100, 100, -100, 100]).check(
    lab.direct([0x80'u8, 0xA0, 0xC0])
  )
  "\x80\xA0\xC0".drawn(lab, [100.0, 0, 100, -100, 0, 0]).check(
    lab.direct([0x7F'u8, 0x5F, 0x80])
  )
  # A range of one number leaves nothing to spread over.
  let flat = initLab(d65, 0.0 .. 0.0, 0.0 .. 0.0)
  "\x80\xA0\xC0".drawn(flat).check(flat.direct([0x80'u8, 0, 0]))
  "\x80\xA0\xC0".drawn(flat, [0.0, 100, 5, 9, -9, -5]).check(
    flat.direct([0x80'u8, 0, 0])
  )

block coloursWithoutValue:
  let program = "{0.5 gt {1 1 add copy 1} {1 0 1} ifelse}"
  let dict = "<</FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]>>"
  var pos = 0
  let parsed = parseObject(dict.toOpenArrayByte(0, dict.high), pos)
  proc noObjects(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
    toPdf()

  let failing = initTintSpace(
    @["Spot"], DeviceRgb, parseFunction(toPdf(parsed.dictVal, program), noObjects)
  )
  "\xFF\x00".picture(2).decodeImage(failing, [], [], NoLimit).check(
    "00 00 00 FF 00 FF", mends = {imColors}
  )
  "\xFF\x00".picture(2).decodeImage(failing, [1.0, 0], [], NoLimit).check(
    "FF 00 FF 00 00 00", mends = {imColors}
  )
  "\x00\x00".picture(2).decodeImage(failing, [], [], NoLimit).check("FF 00 FF FF 00 FF")

block indexed:
  proc drawn(
      samples: string,
      bits: int,
      decode: openArray[float64] = [],
      key: openArray[float64] = [],
      space = ramp,
  ): DecodedImage =
    samples.picture(4, bits = bits).decodeImage(space, decode, key, NoLimit)

  # The samples are 0, 1, 2 and 3.
  const Bytes = "\x00\x01\x02\x03"
  "\x1B".drawn(2).check(grays("00", "11", "22", "33"))
  "\x1B".drawn(2, [0.0, 3]).check(grays("00", "11", "22", "33"))
  Bytes.drawn(8).check(grays("00", "11", "22", "33"))
  Bytes.drawn(8, [0.0, 255]).check(grays("00", "11", "22", "33"))
  "\x00\x00\x00\x01\x00\x02\x01\x01".drawn(16).check(grays("00", "11", "22", "33"))
  "\x1B".drawn(2, [3.0, 0]).check(grays("33", "22", "11", "00"))
  "\x1B".drawn(2, [0.0, 1]).check(grays("00", "00", "11", "11")) # M 0 0 0 1
  "\x1B".drawn(2, [-1e308, 1e308]).check(grays("00", "00", "33", "33"))
  "\x1B".drawn(2, space = palette).check(grays("10", "20", "30", "30"))
  "\x00\x01\x02\xFF".drawn(8, space = palette).check(grays("10", "20", "30", "30"))
  "\x1B".drawn(2, key = [1.0, 2]).check(grays("00", "11", "22", "33"), "FF 00 00 FF")
    # M no key

block stencils:
  # The samples are 0, 1, 0 and 1.
  for decode in [@[], @[0.0, 1], @[0.3, 0.7], @[0.6, 0.4], @[0.89], @[0.0]]:
    # M half tones for .3 .7 and .6 .4
    stencil(decode).check("", "FF 00 FF 00")
  for decode in [@[1.0, 0], @[1.0], @[1.0, 1], @[0.9, 0.1], @[1.0, NaN]]:
    stencil(decode).check("", "00 FF 00 FF") # M all painted for [1 1]
  stencil([NaN, 0]).check("", "FF 00 FF 00", {imDecode})
  stencil([Inf]).check("", "FF 00 FF 00", {imDecode})
  stencil([], "\x5F\xBF", 3, 2).check("", "FF 00 FF 00 FF 00")
  let image = stencil([])
  doAssert (image.width, image.height, int(image.channels)) == (4, 1, 0)

block colorKeys:
  const Plain = "00 55 AA FF"
  gray(key = [85.0, 170]).check(Plain, "FF 00 00 FF")
  gray(key = [170.0, 85]).check(Plain)
  gray(key = [85.0]).check(Plain, mends = {imColorKey})
  gray(key = []).check(Plain) # P leaves out 0
  gray(key = [85.0, 85, 0, 255]).check(Plain, "FF 00 FF FF")
  gray(key = [-5.0, 85]).check(Plain, "00 00 FF FF")
  gray(key = [170.0, 1e300]).check(Plain, "FF FF 00 00")
  gray(key = [256.0, 300]).check(Plain)
  gray(key = [-9.0, -1]).check(Plain)
  gray(key = [84.6, 85.4]).check(Plain, "FF 00 FF FF") # M no key
  gray(key = [170.9, 170.1]).check(Plain, "FF FF 00 FF")
  gray([1.0, 0], [0.0, 85]).check("FF AA 55 00", "00 00 FF FF")
  for number in [NaN, Inf, -Inf]:
    gray(key = [0.0, number]).check(Plain, mends = {imColorKey})
  "\x55\x55\x55\x56"
    .picture(2, bits = 16)
    .decodeImage(DeviceGray, [], [21845.0, 21845], NoLimit)
    .check("55 55", "00 FF") # P no key
  # Every component has to lie within its part of the key.
  let rgb = "\x01\x02\x03\x01\x02\x04\x00\x02\x03".picture(3, components = 3)
  rgb.decodeImage(DeviceRgb, [], [1.0, 1, 2, 2, 3, 3], NoLimit).check(
    "01 02 03 01 02 04 00 02 03", "00 FF FF"
  )
  rgb.decodeImage(DeviceRgb, [], [1.0, 1, 2, 2, 3], NoLimit).check(
    "01 02 03 01 02 04 00 02 03", mends = {imColorKey}
  )
  rgb.decodeImage(DeviceRgb, [], [1.0, 1, 2, 2, 4, 3], NoLimit).check(
    "01 02 03 01 02 04 00 02 03"
  )

block cutData:
  # M draws black below.
  proc drawn(
      rows: int, status: DecodeStatus, decode, key: openArray[float64] = []
  ): DecodedImage =
    "\x00\x55\x00\x55".picture(2, 2, rows = rows, status = status).decodeImage(
      DeviceGray, decode, key, NoLimit
    )

  drawn(1, dsCut).check("00 55 FF FF", mends = {imSamples})
  drawn(1, dsDamaged).check("00 55 FF FF", mends = {imSamples})
  drawn(1, dsWhole).check("00 55 FF FF", mends = {imSamples})
  drawn(1, dsCut, [1.0, 0]).check("FF AA FF FF", mends = {imSamples})
  drawn(1, dsCut, [], [0.0, 0]).check("00 55 FF FF", "00 FF FF FF", {imSamples})
  drawn(2, dsCut).check("00 55 00 55", mends = {imSamples})
  for rows in [0, -7]:
    drawn(rows, dsCut).check("FF FF FF FF", mends = {imSamples})
    drawn(rows, dsCut, [1.0, 0]).check("FF FF FF FF", mends = {imSamples})
  drawn(9, dsWhole).check("00 55 00 55")
  "\x00\x01".picture(1, 2, rows = 1).decodeImage(ramp, [], [], NoLimit).check(
    grays("00", "FF"), mends = {imSamples}
  )
  stencil([], "\x40\x00", 2, 2, 1).check("", "FF 00 00 00", {imSamples})
  stencil([1.0], "\x40\xFF", 2, 2, 1).check("", "00 FF 00 00", {imSamples})
  stencil([], "\x40\x00", 2, 2, 0).check("", "00 00 00 00", {imSamples})

template refused(part: string, body: untyped) =
  ## The body raises a value error whose message holds `part`.
  block:
    var message = "no error"
    try:
      discard body
    except PdfValueError as error:
      message = error.msg
    doAssert part in message, "expected '" & part & "': " & message

template limited(body: untyped) =
  block:
    var limit = "no error"
    try:
      discard body
    except PdfLimitError as error:
      limit = error.limit
    doAssert limit == "maxPixels", "limit " & limit

block refusals:
  proc drawn(raw: RawImage, space = DeviceGray, room = NoLimit): DecodedImage =
    raw.decodeImage(space, [], [], room)

  # A side of 2^31 shows that nothing is allocated before the refusal.
  for side in [0, -1, low(int)]:
    refused("size of"):
      "".picture(side, Huge).drawn
    refused("size of"):
      "".picture(Huge, side).drawn
    refused("size of"):
      "".picture(side, Huge, bits = 1).decodeStencil([], NoLimit)
  for bits in [low(int), -8, 0, 17, 32, high(int)]:
    refused("bits a component"):
      "".picture(Huge, Huge, bits).drawn
  for components in [low(int), 0, 2, 3, high(int)]:
    refused("components, not 1"):
      "".picture(Huge, Huge, components = components).drawn
    refused("components, not 1"):
      "".picture(Huge, Huge, bits = 1, components = components).decodeStencil(
        [], NoLimit
      )
  refused("components, not 4"):
    "".picture(Huge, Huge, components = 3).drawn(DeviceCmyk)
  for bits in [0, 2, 8]:
    refused("bits a pixel in a stencil"):
      "".picture(Huge, Huge, bits).decodeStencil([], NoLimit)

  # Samples of another length, one byte too few or too many, or a row too many.
  for samples in [
    "", "\x00\x00\x00", "\x00\x00\x00\x00\x00", "\x00\x00\x00\x00\x00\x00"
  ]:
    refused("bytes of samples"):
      samples.picture(2, 2).drawn
    refused("bytes of samples"):
      samples.picture(9, 2, bits = 1).decodeStencil([], NoLimit)
  refused("bytes of samples"):
    Four.picture(Huge, Huge).drawn
  refused("bytes of samples"):
    "".picture(high(int), 1, bits = 16).drawn
  refused("bytes of samples"):
    "".picture(1 shl 61, 1, components = 4).drawn(DeviceCmyk)
      # 2^66 bits, which wrap to 0

  limited:
    "".picture(Huge, Huge).drawn(room = NoLimit div 4)
  limited:
    "".picture(high(int), high(int)).drawn
  limited:
    "".picture(Huge, Huge, bits = 1).decodeStencil([], 1_000_000)
  limited:
    Four.picture(2, 2).drawn(room = 3)
  limited:
    Four.picture(4).drawn(room = 0)
  Four.picture(2, 2).drawn(room = 4).check("00 55 AA FF")

block manyRows:
  # Against a reader of one bit at a time, in pictures of more than one band of rows.
  proc sampleAt(raw: RawImage, x, y, component: int): int =
    result = 0
    let rowBits = (raw.width * raw.components * raw.bitsPerComponent + 7) div 8 * 8
    let start = y * rowBits + (x * raw.components + component) * raw.bitsPerComponent
    for at in start ..< start + raw.bitsPerComponent:
      result = result * 2 + (ord(raw.samples[at div 8]) shr (7 - at mod 8) and 1)

  var rng = initRand(4)
  for bits in 1 .. 16:
    for space in [DeviceGray, DeviceRgb]:
      let components = space.componentCount
      let width = 331
      let height = 900 div components
      let highest = (1 shl bits) - 1
      var samples = newString((width * components * bits + 7) div 8 * height)
      for c in samples.mitems:
        c = char(rng.rand(255))
      let raw = samples.picture(width, height, bits, components, rows = height - 1)
      # The upper half of the samples of every component is left out.
      let key = [float64(highest div 2 + 1), float64(highest)].cycle(components)
      let image = raw.decodeImage(space, [1.0, 0].cycle(components), key, NoLimit)
      doAssert image.mends == {imSamples}
      for y in 0 ..< height:
        for x in 0 ..< width:
          var isKeyed = y < height - 1
          for component in 0 ..< components:
            let sample = raw.sampleAt(x, y, component)
            isKeyed = isKeyed and sample > highest div 2
            let value =
              if y < height - 1:
                float64(highest - sample) * 255 / float64(highest)
              else:
                255.0
            let pixel = image.pixels[(y * width + x) * components + component]
            doAssert abs(float64(pixel) - value) < 0.505, $bits & " bits"
          doAssert image.alpha[y * width + x] == (if isKeyed: 0 else: 255)

block wideRow:
  # One row that is longer than a band.
  let image = "\x0F".repeat(150_000).picture(300_000, bits = 4).decodeImage(
      DeviceGray, [], [], NoLimit
    )
  doAssert image.pixels.len == 300_000
  for i, pixel in image.pixels:
    doAssert pixel == (if i mod 2 == 0: 0 else: 255)
