## Checks PNG files given to a document, and makes such files for the tests with an
## encoder that shares nothing with the library but the packing.
##
## The input is taken twice. First as a PNG file, whose checksums are put right so
## that damage gets past them. Then as a description: a byte each for the colour type,
## the depth, the interlacing, width, height and the lengths of palette and tRNS,
## then those two and the filtered rows, which are packed here.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, strutils]
import nimPDFio
import nimDeflate/deflate

const
  PngSignature* = "\x89PNG\r\n\x1A\n"
  FuzzPixelBytes = 1 shl 14

type PngSource* = object ## A picture to encode, and what its header will say.
  width*, height*: int
  colorType*, depth*: int
  interlaced*: bool
  samples*: seq[int] ## Row by row, from 0 to the most `depth` bits can hold.
  palette*, transparency*: string ## The data of PLTE and tRNS.

func be32*(value: int64): string =
  ## Four bytes, the highest first.
  result = ""
  for shift in countdown(24, 0, 8):
    result.add char((value shr shift) and 255)

func checksum(bytes: string): int64 =
  var crc = 0xFFFFFFFF'i64
  for c in bytes:
    crc = crc xor int64(ord(c))
    for _ in 1 .. 8:
      if (crc and 1) == 1:
        crc = (crc shr 1) xor 0xEDB88320'i64
      else:
        crc = crc shr 1
  result = crc xor 0xFFFFFFFF'i64

func chunk*(name, data: string): string =
  ## A chunk with its length and checksum.
  be32(data.len) & name & data & be32(checksum(name & data))

func header*(width, height: int64, depth, colorType: int, interlace = 0): string =
  ## The signature and the IHDR chunk.
  PngSignature &
    chunk(
      "IHDR",
      be32(width) & be32(height) & char(depth) & char(colorType) & "\0\0" &
        char(interlace),
    )

func channelCount*(colorType: int): int =
  ## The samples of a pixel.
  case colorType
  of 2: 3
  of 4: 2
  of 6: 4
  else: 1

func packBits(samples: openArray[int], depth: int): string =
  ## The bytes of one row of samples, the last one filled up with zeros.
  result = ""
  var bits = 0
  var count = 0
  for sample in samples:
    for i in countdown(depth - 1, 0):
      bits = 2 * bits + ((sample shr i) and 1)
      inc count
      if count == 8:
        result.add char(bits)
        bits = 0
        count = 0
  if count > 0:
    result.add char(bits shl (8 - count))

func filtered(row, above: string, filter, step: int): string =
  ## A row behind the byte that names its filter.
  result = $char(filter)
  for i in 0 ..< row.len:
    let
      a =
        if i >= step:
          ord(row[i - step])
        else:
          0
      b = ord(above[i])
      c =
        if i >= step:
          ord(above[i - step])
        else:
          0
      p = a + b - c
      nearest =
        if abs(p - a) <= abs(p - b) and abs(p - a) <= abs(p - c):
          a
        elif abs(p - b) <= abs(p - c):
          b
        else:
          c
      guess = [0, a, b, (a + b) div 2, nearest][filter]
    result.add char((ord(row[i]) - guess) and 255)

func filteredRows*(s: PngSource): string =
  ## All rows as they are packed, with the five filters by turns.
  result = ""
  let channels = channelCount(s.colorType)
  let step = max(1, channels * s.depth div 8)
  # The pass that a pixel of each 8 x 8 square belongs to, as the standard draws it.
  const Order = [
    "16462646", "77777777", "56565656", "77777777", "36463646", "77777777", "56565656",
    "77777777",
  ]
  for pass in 1 .. (if s.interlaced: 7 else: 1):
    var above = ""
    var filter = 0
    for y in 0 ..< s.height:
      var row: seq[int] = @[]
      for x in 0 ..< s.width:
        if not s.interlaced or Order[y mod 8][x mod 8] == char(ord('0') + pass):
          let at = channels * (y * s.width + x)
          row.add s.samples[at ..< at + channels]
      if row.len > 0:
        let bytes = packBits(row, s.depth)
        if above.len == 0:
          above = newString(bytes.len)
        result.add filtered(bytes, above, filter, step)
        above = bytes
        filter = (filter + 1) mod 5

func text*(bytes: openArray[byte]): string =
  ## The same bytes as a string.
  result = newString(bytes.len)
  for i, b in bytes:
    result[i] = char(b)

func packed*(rows: string): string =
  ## A zlib stream of `rows`.
  text(deflate(rows.toOpenArrayByte(0, rows.high)))

func colorChunks*(s: PngSource): string =
  ## The chunks of palette and transparency, where there are such.
  result = ""
  if s.palette.len > 0:
    result.add chunk("PLTE", s.palette)
  if s.transparency.len > 0:
    result.add chunk("tRNS", s.transparency)

func encode*(s: PngSource, pieces = 1): string =
  ## The PNG file, its packed rows cut into this many IDAT chunks.
  result = header(s.width, s.height, s.depth, s.colorType, ord(s.interlaced))
  result.add colorChunks(s)
  let data = packed(filteredRows(s))
  for i in 0 ..< pieces:
    result.add chunk(
      "IDAT", data[i * data.len div pieces ..< (i + 1) * data.len div pieces]
    )
  result.add chunk("IEND", "")

func scaled(value, depth: int): char =
  char(int(value / (1 shl depth - 1) * 255 + 0.5))

func pixels*(s: PngSource): tuple[pixels, alpha: string] =
  ## What the picture shows, with 8 bits a channel.
  result = ("", "")
  let channels = channelCount(s.colorType)
  for at in countup(0, s.samples.high, channels):
    let values = s.samples[at ..< at + channels]
    if s.colorType == 3:
      let entry = values[0]
      result.pixels.add s.palette[3 * entry .. 3 * entry + 2]
      if s.transparency.len > 0:
        result.alpha.add(
          if entry < s.transparency.len:
            s.transparency[entry]
          else:
            '\xFF'
        )
    else:
      let colors =
        if s.colorType < 4:
          channels
        else:
          channels - 1
      for value in values[0 ..< colors]:
        result.pixels.add scaled(value, s.depth)
      if s.colorType >= 4:
        result.alpha.add scaled(values[^1], s.depth)
      elif s.transparency.len > 0:
        var key = ""
        for value in values:
          key.add char(value shr 8) & char(value and 255)
        result.alpha.add(if key == s.transparency: '\0' else: '\xFF')

func source*(
    colorType, depth, width, height: int, interlaced = false, transparent = false
): PngSource =
  ## A picture whose samples rise evenly over the whole range of the depth. The
  ## palette has as many colours as the depth allows, and 200 at most.
  result = PngSource(
    width: width,
    height: height,
    colorType: colorType,
    depth: depth,
    interlaced: interlaced,
  )
  let channels = channelCount(colorType)
  let entries = min(1 shl depth, 200)
  let most =
    if colorType == 3:
      entries - 1
    else:
      1 shl depth - 1
  let count = width * height * channels
  for i in 0 ..< count:
    # Channels differ, so that none can stand for another.
    let ramp = (i * most * 3 div max(1, count - 1) + (i mod channels) * 71)
    result.samples.add ramp mod (most + 1)
  if colorType == 3:
    for i in 0 ..< entries:
      result.palette.add char(255 - i * 255 div max(1, entries - 1))
      result.palette.add char(i * 97 mod 256)
      result.palette.add char(i * 255 div max(1, entries - 1))
  if transparent:
    if colorType == 3: # Fewer than the colours: the rest are opaque.
      for i in 0 ..< max(1, entries div 2):
        result.transparency.add char(i * 200 div entries)
    else: # The colour of the pixel in the middle.
      let middle = channels * (height div 2 * width + width div 2)
      for i in 0 ..< channels:
        let value = result.samples[middle + i]
        result.transparency.add char(value shr 8)
        result.transparency.add char(value and 255)

func pngKinds*(): seq[tuple[name: string, source: PngSource]] =
  ## A small picture of every colour type and depth: plain, with a tRNS chunk where
  ## that is allowed, and interlaced.
  result = @[]
  for (colorType, name, depths) in [
    (0, "grey", @[1, 2, 4, 8, 16]),
    (2, "rgb", @[8, 16]),
    (3, "palette", @[1, 2, 4, 8]),
    (4, "grey+alpha", @[8, 16]),
    (6, "rgb+alpha", @[8, 16]),
  ]:
    for depth in depths:
      for interlaced in [false, true]:
        for transparent in [false, true]:
          if not (transparent and colorType >= 4):
            let title =
              name & " " & $depth & (if transparent: " tRNS" else: "") &
              (if interlaced: " interlaced" else: "")
            result.add (
              title, source(colorType, depth, 21, 13, interlaced, transparent)
            )

func pngSeeds*(): seq[string] =
  ## A corpus with every kind of PNG file.
  result = @[]
  for i, kind in pngKinds():
    result.add encode(kind.source, 1 + i mod 3)

func repaired(bytes: string): string =
  ## The file with the checksum of every chunk put right.
  result = bytes
  var at = PngSignature.len
  while at + 12 <= result.len:
    var len = 0
    for i in at .. at + 3:
      len = 256 * len + ord(result[i])
    if len > result.len - at - 12:
      break
    let sum = be32(checksum(result[at + 4 ..< at + 8 + len]))
    for i, c in sum:
      result[at + 8 + len + i] = c
    at += 12 + len

func described(bytes: string): string =
  ## The file that `bytes` describe.
  let
    paletteEnd = min(bytes.len, 7 + ord(bytes[5]))
    alphaEnd = min(bytes.len, paletteEnd + ord(bytes[6]))
    s = PngSource(
      palette: bytes[7 ..< paletteEnd], transparency: bytes[paletteEnd ..< alphaEnd]
    )
  header(ord(bytes[3]), ord(bytes[4]), ord(bytes[1]), ord(bytes[0]), ord(bytes[2])) &
    colorChunks(s) & chunk("IDAT", packed(bytes[alphaEnd .. ^1])) & chunk("IEND", "")

proc accepts*(png: string): bool {.raises: [].} =
  ## Whether a document takes the file. One that it refuses must leave no trace.
  result = false
  try:
    # Writing an object raises again what it caught, which the compiler takes for any
    # exception at all.
    {.cast(raises: [CatchableError]).}:
      var doc = initPdfDocument()
      discard doc.take()
      try:
        discard doc.addPng(png, FuzzPixelBytes)
        result = true
      except PdfValueError as e:
        doAssert e.msg.startsWith("PDF image from PNG bytes: "), e.msg
      doAssert (doc.take().len > 0) == result, "a refused picture was written"
  except CatchableError as e:
    doAssert false, "another error: " & e.msg

proc checkPng*(bytes: string) {.raises: [].} =
  ## A document must take the file or refuse it.
  discard accepts(bytes)
  discard accepts(repaired(bytes))
  if bytes.len >= 7:
    discard accepts(described(bytes))

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in pngSeeds():
      writeFile(corpus / ("png-" & $i), seed)
    for i, (name, s) in pngKinds():
      let head = [
        s.colorType,
        s.depth,
        ord(s.interlaced),
        s.width,
        s.height,
        min(s.palette.len, 255),
        s.transparency.len,
      ]
      var described = ""
      for value in head:
        described.add char(value)
      described.add s.palette[0 ..< head[5]] & s.transparency & filteredRows(s)
      writeFile(corpus / ("described-" & $i), described)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      checkPng(text(data.toOpenArray(0, int(len) - 1)))
      result = 0
