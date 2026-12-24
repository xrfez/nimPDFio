## Takes PNG files apart. The packed rows of most can stand in a PDF as they are;
## those of the others are unpacked to pixels and alpha of 8 bits.

include ../buildmode

import std/strutils
from std/strbasics import add
import ../objects
import ../codecs/[decoded, predictor]
import nimDeflate/inflate

type
  PngColor* = enum ## What the samples of a pixel are.
    pcGrey
    pcRgb
    pcPalette ## One sample, the number of a palette entry.
    pcGreyAlpha
    pcRgba

  PngInfo* = object ## What the header of a PNG file says.
    width*, height*: int ## In pixels.
    bitDepth*: int ## Bits in a sample: 1, 2, 4, 8 or 16.
    color*: PngColor
    interlaced*: bool ## The rows are stored in the seven passes of Adam7.

  PngFile* = object ## A PNG file taken apart, its rows still packed.
    info*: PngInfo
    palette*: string ## Red, green and blue of each entry.
    transparency: string ## The data of the tRNS chunk.
    packed*: string ## The rows, each filtered, as one zlib stream.

  PngPixels* = object ## Pixels as `addImage` takes them.
    channels*: int ## 1 is grey, 3 RGB.
    pixels*: string ## One byte a channel.
    alpha*: string ## One byte a pixel, or empty when every pixel is opaque.

  Chunk = object
    name: string
    start, len: int ## Where its data is in the file.

  Pass = object
    ## A smaller picture made of some pixels of the whole one: every `dx`-th of
    ## every `dy`-th row, starting at (x, y).
    x, y, dx, dy, width, height: int

const
  Signature = "\x89PNG\r\n\x1A\n"
  HeaderLen = 13
  ChunkFrame = 12 ## The bytes of a chunk besides its data: length, name and checksum.
  FirstChunk = Signature.len + HeaderLen + ChunkFrame ## Where the one after IHDR is.
  ZlibFrame = 6 ## The bytes of a zlib stream before and after its blocks.
  MaxExpansion = 1032
    ## The most bytes one byte of Deflate data can give: 258 for every two bits.
  Adam7 = [
    Pass(x: 0, y: 0, dx: 8, dy: 8),
    Pass(x: 4, y: 0, dx: 8, dy: 8),
    Pass(x: 0, y: 4, dx: 4, dy: 8),
    Pass(x: 2, y: 0, dx: 4, dy: 4),
    Pass(x: 0, y: 2, dx: 2, dy: 4),
    Pass(x: 1, y: 0, dx: 2, dy: 2),
    Pass(x: 0, y: 1, dx: 1, dy: 2),
  ]

proc refuse(what: string) {.noinline, noreturn.} =
  raise newException(PdfValueError, "PDF image from PNG bytes: " & what)

func samples(color: PngColor): int =
  ## Samples in a pixel.
  case color
  of pcGrey, pcPalette: 1
  of pcGreyAlpha: 2
  of pcRgb: 3
  of pcRgba: 4

func number(bytes: openArray[byte], at: int): int64 =
  ## Four bytes, the highest first.
  for i in at .. at + 3:
    result = result shl 8 or int64(bytes[i])

func crc32(bytes: openArray[byte]): int64 =
  ## The checksum of a chunk. Goes bit by bit: only small chunks are checked.
  var crc = high(uint32)
  for b in bytes:
    crc = crc xor uint32(b)
    for _ in 1 .. 8:
      crc = (crc shr 1) xor (0xEDB88320'u32 and (0'u32 - (crc and 1)))
  result = int64(not crc)

proc chunkAt(bytes: openArray[byte], at: int): Chunk =
  let room = bytes.len - at - ChunkFrame
  if room < 0 or bytes.number(at) > room:
    refuse("the file ends too soon")
  result = Chunk(name: newString(4), start: at + 8, len: int(bytes.number(at)))
  for i, c in result.name.mpairs:
    c = char(bytes[at + 4 + i])

proc checkSum(bytes: openArray[byte], chunk: Chunk) =
  let stop = chunk.start + chunk.len
  if crc32(bytes.toOpenArray(chunk.start - 4, stop - 1)) != bytes.number(stop):
    refuse("the checksum of its " & chunk.name & " chunk does not match")

proc readColor(code, depth: byte): PngColor =
  ## The kind of picture, if it can have samples of `depth` bits.
  var depths: set[byte] = {}
  case code
  of 0:
    result = pcGrey
    depths = {1, 2, 4, 8, 16}
  of 2:
    result = pcRgb
    depths = {8, 16}
  of 3:
    result = pcPalette
    depths = {1, 2, 4, 8}
  of 4:
    result = pcGreyAlpha
    depths = {8, 16}
  of 6:
    result = pcRgba
    depths = {8, 16}
  else:
    refuse("unknown colour type " & $code)
  if depth notin depths:
    refuse("colour type " & $code & " with " & $depth & " bits a sample")

proc pngInfo*(bytes: openArray[byte]): PngInfo =
  ## Reads the header of a PNG file and nothing after it. Raises `PdfValueError`
  ## when the bytes do not start with one, or it is damaged.
  if bytes.len < Signature.len or
      bytes.toOpenArray(0, Signature.high) !=
      Signature.toOpenArrayByte(0, Signature.high):
    refuse("this is no PNG file")
  let header = bytes.chunkAt(Signature.len)
  if header.name != "IHDR" or header.len != HeaderLen:
    refuse("it does not start with a header")
  bytes.checkSum(header)
  let
    width = bytes.number(header.start)
    height = bytes.number(header.start + 4)
    depth = bytes[header.start + 8]
    interlace = bytes[header.start + 12]
  if width notin 1'i64 .. int64(high(int32)) or height notin 1'i64 .. int64(high(int32)):
    refuse("a size of " & $width & " x " & $height)
  let color = readColor(bytes[header.start + 9], depth)
  if bytes[header.start + 10] != 0 or bytes[header.start + 11] != 0:
    refuse("unknown compression or filter method")
  if interlace > 1:
    refuse("unknown interlace method " & $interlace)
  result = PngInfo(
    width: int(width),
    height: int(height),
    bitDepth: int(depth),
    color: color,
    interlaced: interlace == 1,
  )

iterator passes(info: PngInfo): Pass =
  ## The passes that hold pixels, in the order of the file. Without interlacing the
  ## whole picture is the only one.
  if info.interlaced:
    for pass in Adam7:
      if info.width > pass.x and info.height > pass.y:
        var filled = pass
        filled.width = (info.width - pass.x - 1) div pass.dx + 1
        filled.height = (info.height - pass.y - 1) div pass.dy + 1
        yield filled
  else:
    yield Pass(dx: 1, dy: 1, width: info.width, height: info.height)

func rowBytes(info: PngInfo, pass: Pass): int64 =
  ## The bytes of a row, without the one that names its filter.
  (int64(pass.width) * info.color.samples * info.bitDepth + 7) div 8

func unpackedSize(info: PngInfo, most: int64): int64 =
  ## The bytes of all rows with their filter bytes, or -1 if they are more than
  ## `most`. The size of a header can be too large for any integer, so each pass is
  ## compared by division before it is multiplied.
  var left = most
  for pass in info.passes:
    let stride = info.rowBytes(pass) + 1
    if stride > left div pass.height:
      return -1
    left -= stride * pass.height
  result = most - left

proc readPalette(png: var PngFile, bytes: openArray[byte], chunk: Chunk) =
  if png.info.color in {pcGrey, pcGreyAlpha}:
    refuse("a grey picture with a palette")
  if png.palette.len > 0:
    refuse("a second palette")
  if chunk.len == 0 or chunk.len mod 3 != 0 or chunk.len > 3 * 256:
    refuse("a palette of " & $chunk.len & " bytes")
  if png.info.color == pcPalette and chunk.len div 3 > 1 shl png.info.bitDepth:
    refuse(
      "a palette of " & $(chunk.len div 3) & " colours for " & $png.info.bitDepth &
        " bits a pixel"
    )
  bytes.checkSum(chunk)
  png.palette.add bytes.toOpenArrayChar(chunk.start, chunk.start + chunk.len - 1)

proc readTransparency(png: var PngFile, bytes: openArray[byte], chunk: Chunk) =
  let fits =
    case png.info.color
    of pcGrey:
      chunk.len == 2
    of pcRgb:
      chunk.len == 6
    of pcPalette:
      chunk.len <= png.palette.len div 3
    of pcGreyAlpha, pcRgba:
      false
  if not fits or png.transparency.len > 0:
    refuse("a tRNS chunk that does not fit the picture")
  bytes.checkSum(chunk)
  png.transparency.add bytes.toOpenArrayChar(chunk.start, chunk.start + chunk.len - 1)

proc checkPacked(png: PngFile) =
  ## Checks what the packed rows show without being unpacked: the zlib header, and
  ## that there are enough of them for the size the header gives.
  let data = png.packed
  if data.len <= ZlibFrame:
    refuse("it holds no picture data")
  let first = ord(data[0])
  let second = ord(data[1])
  # Deflate, a window of 32 KB at most, a multiple of 31, and no preset dictionary.
  if (first and 15) != 8 or first shr 4 > 7 or (first * 256 + second) mod 31 != 0 or
      (second and 32) != 0:
    refuse("the picture data has no zlib header")
  if png.info.unpackedSize(MaxExpansion * int64(data.len - ZlibFrame)) < 0:
    refuse(
      "too little picture data for " & $png.info.width & " x " & $png.info.height &
        " pixels"
    )

proc readPng*(bytes: sink string): PngFile =
  ## Takes a PNG file apart. Of a file with several pictures (APNG) this is the first.
  ## The file leaves memory on return if the caller has no more use for it, so that
  ## only its packed rows remain.
  ##
  ## Raises `PdfValueError` when the file is cut, its chunks do not fit together, or
  ## the packed rows are too few for the size in the header or are no zlib stream.
  ## The rows are not unpacked. The checksums of the header, the palette and the
  ## transparency are checked, no others.
  result = PngFile(info: pngInfo(bytes.toOpenArrayByte(0, bytes.high)))
  result.packed = newStringOfCap(bytes.len)
  var
    at = FirstChunk
    hasData, dataEnded, ended = false
  while not ended:
    let chunk = chunkAt(bytes.toOpenArrayByte(0, bytes.high), at)
    dataEnded = hasData and chunk.name != "IDAT" or dataEnded
    case chunk.name
    of "IDAT":
      if dataEnded:
        refuse("its IDAT chunks are apart")
      hasData = true
      result.packed.add bytes.toOpenArray(chunk.start, chunk.start + chunk.len - 1)
    of "PLTE", "tRNS":
      if dataEnded:
        refuse("a " & chunk.name & " chunk after the picture data")
      elif chunk.name == "PLTE":
        result.readPalette(bytes.toOpenArrayByte(0, bytes.high), chunk)
      else:
        result.readTransparency(bytes.toOpenArrayByte(0, bytes.high), chunk)
    of "IEND":
      ended = true
    else:
      # A small first letter marks a chunk that a program may pass over.
      if chunk.name[0] notin {'a' .. 'z'}:
        refuse("unknown chunk " & chunk.name.escape)
    at = chunk.start + chunk.len + 4
  if result.info.color == pcPalette and result.palette.len == 0:
    refuse("it has no palette")
  result.checkPacked()

func hasAlpha(png: PngFile): bool =
  png.info.color in {pcGreyAlpha, pcRgba} or png.transparency.len > 0

func isPlain*(png: PngFile): bool =
  ## Whether a PDF can hold the packed rows as they are: neither interlaced nor with
  ## any transparency.
  not (png.info.interlaced or png.hasAlpha)

proc inflated(packed: sink string, size: int): seq[byte] =
  ## Unpacks rows that are `size` bytes with their filter bytes.
  let rows = inflate(packed.toOpenArrayByte(0, packed.high), size)
  # Bytes after a stream whose checksum matches do no harm.
  if rows.status notin {isOk, isTrailing}:
    refuse("the picture data is damaged: " & rows.status.describe)
  if rows.data.len < size:
    refuse("the picture data is damaged: " & isTooShort.describe)
  result = rows.data

proc unfiltered(info: PngInfo, filtered: sink seq[byte]): string =
  ## Undoes the filters. The rows of all passes follow one another.
  result = ""
  var at = 0
  for pass in info.passes:
    let
      size = int(info.rowBytes(pass) + 1) * pass.height
      layout = Predictor(
        predictor: 15,
        colors: info.color.samples,
        bitsPerComponent: info.bitDepth,
        columns: pass.width,
      )
    var rows = unpredict(filtered.toOpenArray(at, at + size - 1), layout, size)
    if rows.status != dsWhole:
      refuse("a row has an unknown filter")
    if at == 0:
      result = move(rows.data)
    else:
      result.add rows.data
    at += size

func sample(row: openArray[byte], index, depth: int): int {.inline.} =
  ## The sample at place `index` of a row. Small ones fill a byte from its high bits.
  case depth
  of 8:
    int(row[index])
  of 16:
    int(row[2 * index]) shl 8 or int(row[2 * index + 1])
  else:
    let bit = index * depth
    int(row[bit shr 3]) shr (8 - depth - (bit and 7)) and (1 shl depth - 1)

func toByte(value, depth: int): char {.inline.} =
  ## The nearest of 256 steps to a sample of `depth` bits.
  case depth
  of 8:
    char(value)
  of 16:
    char((value + 128) div 257)
  else:
    char(value * 255 div (1 shl depth - 1))

func transparentColor(png: PngFile): array[3, int] =
  ## The samples of the one colour that is transparent, or -1 without such a one.
  result = [-1, -1, -1]
  if png.info.color in {pcGrey, pcRgb} and png.transparency.len > 0:
    for i in 0 ..< png.info.color.samples:
      let value = ord(png.transparency[2 * i]) shl 8 or ord(png.transparency[2 * i + 1])
      result[i] = value and (1 shl png.info.bitDepth - 1) # The bits above mean nothing.

proc placePaletteRow(
    image: var PngPixels, png: PngFile, row: openArray[byte], pass: Pass, first: int
) =
  ## Looks the colours of a row up. Its pixels go to `first` and each `dx` after.
  for x in 0 ..< pass.width:
    let
      entry = row.sample(x, png.info.bitDepth)
      at = first + x * pass.dx
    if 3 * entry >= png.palette.len:
      refuse("a pixel has colour " & $entry & " of " & $(png.palette.len div 3))
    for i in 0 .. 2:
      image.pixels[3 * at + i] = png.palette[3 * entry + i]
    if image.alpha.len > 0:
      image.alpha[at] =
        if entry < png.transparency.len:
          png.transparency[entry]
        else:
          '\xFF'

proc placeRow(
    image: var PngPixels, png: PngFile, row: openArray[byte], pass: Pass, first: int
) =
  ## Turns the samples of a row to bytes. Its pixels go to `first` and each `dx` after.
  let
    depth = png.info.bitDepth
    samples = png.info.color.samples
    transparent = png.transparentColor
  for x in 0 ..< pass.width:
    let at = first + x * pass.dx
    var isTransparent = true
    for i in 0 ..< image.channels:
      let value = row.sample(x * samples + i, depth)
      isTransparent = isTransparent and value == transparent[i]
      image.pixels[image.channels * at + i] = value.toByte(depth)
    if samples > image.channels:
      image.alpha[at] = row.sample(x * samples + image.channels, depth).toByte(depth)
    elif image.alpha.len > 0:
      image.alpha[at] = if isTransparent: '\0' else: '\xFF'

proc unpack*(png: sink PngFile, maxBytes: Natural): PngPixels =
  ## Unpacks the picture to 8 bits a channel, the rows in order. Raises
  ## `PdfValueError` when that takes more than `maxBytes` bytes with the alpha, or
  ## the packed rows are damaged or not as many as the header says.
  let
    info = png.info
    channels = if info.color in {pcGrey, pcGreyAlpha}: 1 else: 3
    perPixel = channels + ord(png.hasAlpha)
  if info.width > maxBytes div perPixel div info.height:
    refuse(
      $info.width & " x " & $info.height & " pixels take more than " & $maxBytes &
        " bytes unpacked"
    )
  # `readPng` compared the size with the packed rows, so it is no more than they can give.
  let size = info.unpackedSize(MaxExpansion * int64(png.packed.len))
  let rows = info.unfiltered(inflated(move(png.packed), int(size)))
  let pixels = info.width * info.height
  result = PngPixels(channels: channels, pixels: newString(channels * pixels))
  if png.hasAlpha:
    result.alpha = newString(pixels)
  var start = 0
  for pass in info.passes:
    let rowBytes = int(info.rowBytes(pass))
    for y in 0 ..< pass.height:
      let first = (pass.y + y * pass.dy) * info.width + pass.x
      template row(): untyped =
        rows.toOpenArrayByte(start, start + rowBytes - 1)

      if info.color == pcPalette:
        result.placePaletteRow(png, row, pass, first)
      else:
        result.placeRow(png, row, pass, first)
      start += rowBytes
