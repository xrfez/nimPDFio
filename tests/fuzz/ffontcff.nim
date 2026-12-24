## Checks CFF fonts: parsing one, then every question a caller can ask of the result.
##
## Build and run it with `nim fuzz ffontcff`.

import std/[assertions, options, strutils]
import nimPDFio/objects
import nimPDFio/fonts/cff

type
  PrivateParts* = object ## A private dictionary, and the local subroutines after it.
    dict*: string
    subrs*: seq[string]

  FontDictParts* = object ## A font dictionary of a font by CID.
    dict*: string
    private*: PrivateParts

  CffParts* = object
    ## What a font is built from. An empty charset, encoding or list of font dictionaries is
    ## not written, and neither is the operator for it.
    name*: string
    top*, topEnd*: string ## Entries before and after those with offsets.
    strings*, globalSubrs*, charstrings*: seq[string]
    charset*, encoding*, fontDictSelect*: string
    private*: PrivateParts
    fontDicts*: seq[FontDictParts]

const
  MaxGlyphs = 300 ## Keeps one input fast, and lets inputs reach the limit.
  OpCharset* = "\x0F"
  OpEncoding* = "\x10"
  OpCharstrings* = "\x11"
  OpPrivate* = "\x12"
  OpSubrs* = "\x13"
  OpDefaultWidth* = "\x14"
  OpNominalWidth* = "\x15"
  OpFontBox* = "\x05"
  OpCharstringType* = "\x0C\x06"
  OpFontMatrix* = "\x0C\x07"
  OpRos* = "\x0C\x1E"
  OpFontDicts* = "\x0C\x24"
  OpFontDictSelect* = "\x0C\x25"

func bigEndian*(value: int64, size: int): string =
  for i in countdown(size - 1, 0):
    result.add char(value shr (8 * i) and 0xFF)

func be16*(values: varargs[int]): string =
  for v in values:
    result.add bigEndian(v, 2)

func cffIndex*(items: openArray[string], offsetSize = 1): string =
  ## Builds an INDEX. Offsets too large for `offsetSize` get the size they need.
  result = be16(items.len)
  if items.len > 0:
    var offsets = @[1]
    for item in items:
      offsets.add offsets[^1] + item.len
    var size = offsetSize
    while offsets[^1] shr (8 * size) > 0:
      inc size
    result.add char(size)
    for offset in offsets:
      result.add bigEndian(offset, size)
    for item in items:
      result.add item

func number*(value: int): string =
  ## Builds a number of a dictionary in its shortest form.
  if value in -107 .. 107:
    result = $char(value + 139)
  elif value in 108 .. 1131:
    result = bigEndian(247 * 256 + value - 108, 2)
  elif value in -1131 .. -108:
    result = bigEndian(251 * 256 - value - 108, 2)
  elif value in -32768 .. 32767:
    result = "\x1C" & bigEndian(value, 2)
  else:
    result = "\x1D" & bigEndian(value, 4)

func offset*(value: int): string =
  ## Builds a number that is five bytes long, whatever its value.
  "\x1D" & bigEndian(value, 4)

func real*(text: string): string =
  ## Builds a real number. In `text`, "e" stands for "E-", "d" for the reserved digit.
  const Digits = "0123456789.Eed-"
  var digits: seq[int] = @[]
  for c in text:
    digits.add Digits.find(c)
  digits.add 0xF
  if digits.len mod 2 == 1:
    digits.add 0xF
  result = "\x1E"
  for i in countup(0, digits.high, 2):
    result.add char(digits[i] shl 4 or digits[i + 1])

func privateBytes(private: PrivateParts): tuple[bytes: string, dictSize: int] =
  ## Builds a private dictionary with its subroutines right after it.
  result.bytes = private.dict
  if private.subrs.len > 0:
    result.bytes.add offset(private.dict.len + 6) & OpSubrs
  result.dictSize = result.bytes.len
  if private.subrs.len > 0:
    result.bytes.add cffIndex(private.subrs)

func cffFont*(parts: CffParts): string =
  ## Builds a font in the order: main dictionary, strings, global subroutines, charset,
  ## encoding, FDSelect, CharStrings, private dictionaries, FDArray.
  func body(start: int): tuple[top, bytes: string] =
    var bytes = ""
    var top = parts.top
    for (part, operator) in [
      (parts.charset, OpCharset),
      (parts.encoding, OpEncoding),
      (parts.fontDictSelect, OpFontDictSelect),
      (cffIndex(parts.charstrings), OpCharstrings),
    ]:
      if part.len > 0:
        top.add offset(start + bytes.len) & operator
        bytes.add part
    if parts.fontDicts.len == 0:
      let (private, dictSize) = privateBytes(parts.private)
      top.add offset(dictSize) & offset(start + bytes.len) & OpPrivate
      bytes.add private
    else:
      var dicts: seq[string] = @[]
      for fontDict in parts.fontDicts:
        let (private, dictSize) = privateBytes(fontDict.private)
        dicts.add fontDict.dict & offset(dictSize) & offset(start + bytes.len) &
          OpPrivate
        bytes.add private
      top.add offset(start + bytes.len) & OpFontDicts
      bytes.add cffIndex(dicts)
    result = (top & parts.topEnd, bytes)

  func head(top: string): string =
    "\1\0\4\1" & cffIndex([parts.name]) & cffIndex([top]) & cffIndex(parts.strings) &
      cffIndex(parts.globalSubrs)

  # Offsets have one length, so the size of the first draft is that of the font.
  let (top, bytes) = body(head(body(0).top).len)
  result = head(top) & bytes

func namedFont*(): CffParts =
  ## Builds a font by name: .notdef, A, B, "alpha" and "beta", at the codes 65, 66, 97 and 98.
  CffParts(
    name: "Ann",
    top: number(-50) & number(-200) & number(1000) & number(900) & OpFontBox,
    strings: @["alpha", "beta"],
    globalSubrs: @["\x0B", "\x8B\x0B"],
    charstrings: @["\x0E", "\x8C\x0E", "\x8D\x0E", "\x8E\x0E", "\x8F\x0E"],
    charset: "\0" & be16(34, 35, 391, 392),
    encoding: "\0\4ABab",
    private: PrivateParts(
      dict: number(500) & OpDefaultWidth & number(600) & OpNominalWidth,
      subrs: @["\x0B", "\x8C\x0B", "\x8D\x0B"],
    ),
  )

func cidFont*(): CffParts =
  ## Builds a font by CID with two font dictionaries. The glyphs 1 to 4 have the CIDs 10, 11,
  ## 12 and 500. Glyph 0 and the last two use the second dictionary.
  CffParts(
    name: "Bob",
    top: number(391) & number(392) & number(7) & OpRos,
    strings: @["Adobe", "Japan1"],
    globalSubrs: @["\x0B"],
    charstrings: @["\x0E", "\x8C\x0E", "\x8D\x0E", "\x8E\x0E", "\x8F\x0E"],
    charset: "\1" & be16(10) & "\2" & be16(500) & "\0",
    fontDictSelect: "\3" & be16(3, 0) & "\1" & be16(1) & "\0" & be16(3) & "\1" & be16(5),
    fontDicts: @[
      FontDictParts(
        private: PrivateParts(
          dict: number(1000) & OpDefaultWidth & number(700) & OpNominalWidth,
          subrs: @["\x0B"],
        )
      ),
      FontDictParts(
        dict:
          real("0.002") & number(0) & number(0) & real("0.002") & number(0) & number(0) &
          OpFontMatrix,
        private:
          PrivateParts(dict: number(300) & OpDefaultWidth, subrs: @["\x0B", "\x8C\x0B"]),
      ),
    ],
  )

func cffSeeds*(): seq[string] =
  ## Builds a corpus with every kind of part the parser reads.
  var ranges = namedFont()
  ranges.charset = "\2" & be16(34, 1) & be16(391, 1)
  ranges.encoding = "\x81\2A\1a\1\2" & "C" & be16(34) & "D" & be16(391)
  var predefined = namedFont()
  predefined.charset = ""
  predefined.encoding = ""
  predefined.topEnd =
    number(1) & OpCharset & number(1) & OpEncoding & real("-1.5e3") & "\x0C\x02"
  var listed = cidFont()
  listed.fontDictSelect = "\0\1\0\0\1\1"
  result = @[
    cffFont(namedFont()),
    cffFont(cidFont()),
    cffFont(ranges),
    cffFont(predefined),
    cffFont(listed),
  ]

func cffFindings*(): seq[string] =
  ## Inputs that failed here once. In the first a real number has an exponent of more digits
  ## than an int holds.
  const LongExponent =
    "010004270001010104416E6E000101016E000101012559FB5CFA7CFA3118051CFFFD004D111D00D1070C1D00" &
    "00005F128C0F02000200000000000101064A617C70686162657461FA7CFA3118051CFFFD004D111D00D1070C" &
    "1D0000005F128C0F8C10FB5C1EE1A5C3010004010001010104426F620001010122F81BF8F7C0141D00000000" &
    "000009130002010102040B8C0B000201FF0C011C920C021E1D000000490F00021D0000"
  result = @[parseHexStr(LongExponent)]

func isInside(font: CffFont, bytes: Slice[int]): bool =
  bytes.len == 0 or (bytes.a >= 0 and bytes.b < font.data.len)

proc checkGlyphs(font: CffFont) {.raises: [].} =
  for glyph in 0 .. font.glyphCount:
    doAssert font.isInside(font.charstring(glyph))
    for index in -1 .. min(font.localSubrCount(glyph), 40):
      doAssert font.isInside(font.localSubr(glyph, index))
    let widths = font.widths(glyph)
    if widths.isSome:
      doAssert abs(widths.get.default) < Inf and abs(widths.get.nominal) < Inf
    for value in font.fontMatrix(glyph):
      doAssert abs(value) < Inf
    let cid = font.cid(glyph)
    let name = font.glyphName(glyph)
    doAssert cid.isNone or font.isCid
    doAssert name.len == 0 or not font.isCid
    if cid.isSome:
      let first = font.glyphOfCid(cid.get)
      doAssert first <= glyph and font.cid(first) == cid
    if name.len > 0:
      let first = font.glyphOf(name)
      doAssert first <= glyph and font.glyphName(first) == name
  doAssert font.charstring(font.glyphCount).len == 0
  doAssert font.widths(font.glyphCount).isNone

proc checkCffFont*(data: openArray[byte]) {.raises: [].} =
  ## A font must be refused with a PDF error or answer every question within its bounds.
  var file = newString(data.len)
  for i, b in data:
    file[i] = char(b)
  try:
    let font = parseCff(file, MaxGlyphs)
    doAssert font.data == file
    doAssert font.glyphCount in 1 .. MaxGlyphs
    doAssert font.fontCount > 0
    for value in [font.xMin, font.yMin, font.xMax, font.yMax]:
      doAssert abs(value) < Inf
    for i, part in font.damagedParts:
      doAssert font.damagedParts.find(part) == i, "part listed twice"
    for code in 0 .. 255:
      doAssert font.glyphOf(byte(code)) in 0 ..< font.glyphCount
    for index in -1 .. min(font.globalSubrCount, 1000):
      doAssert font.isInside(font.globalSubr(index))
    checkGlyphs(font)
  except PdfError:
    discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in cffSeeds() & cffFindings():
      writeFile(corpus / ("cff-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      if size == 0:
        checkCffFont([])
      else:
        checkCffFont(data.toOpenArray(0, size - 1))
      result = 0
