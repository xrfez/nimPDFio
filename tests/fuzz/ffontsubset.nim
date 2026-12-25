## Checks font subsets: the file must be well formed, and must draw the glyphs as the whole
## font does.
##
## Build and run it with `nim fuzz ffontsubset`.
## Its seeds are fonts built as `ffontsfnt.nim` builds its own.

import std/[assertions, strutils]
import nimPDFio/[geometry, limits, objects]
import nimPDFio/fonts/[glyf, sfnt, sfntcmap, ttsubset]
import ./ffontsfnt

const MaxGlyphs = 200 ## Keeps one input fast.

func sumOf(file: string, at: Slice[int64]): int64 =
  ## Adds up big-endian numbers of 32 bits. `at` is a whole number of them.
  let whole = 0 .. file.high
  for pos in countup(at.a, at.b, 4):
    result = (result + u32At(file, whole, pos)) and 0xFFFFFFFF

proc checkFile*(file: string) {.raises: [PdfSyntaxError].} =
  ## Checks what the format asks of any font file: its directory, places and checksums.
  let whole = 0 .. file.high
  doAssert file[0 .. 3] == TrueType and file.len mod 4 == 0
  let count = u16At(file, whole, 4)
  let power = u16At(file, whole, 8)
  doAssert 1 shl power <= count and count < 2 shl power
  doAssert u16At(file, whole, 6) == 16 shl power
  doAssert u16At(file, whole, 10) == 16 * count - (16 shl power)
  var past = int64(12 + 16 * count)
  var lastTag = ""
  for i in 0 ..< count:
    let entry = 12 + 16 * i
    let tag = file[entry ..< entry + 4]
    doAssert tag > lastTag, "tags out of order"
    lastTag = tag
    let start = u32At(file, whole, entry + 8)
    let size = u32At(file, whole, entry + 12)
    doAssert start == past, "tables with a gap between them"
    past = start + (size + 3) div 4 * 4
    var sum = sumOf(file, start .. past - 1)
    if tag == "head":
      sum = (sum - u32At(file, whole, start + 8)) and 0xFFFFFFFF
    doAssert sum == u32At(file, whole, entry + 4), "wrong checksum of " & tag
    for pos in start + size ..< past:
      doAssert file[int(pos)] == '\0', "a table is filled up with other bytes"
  doAssert past == file.len
  doAssert sumOf(file, 0'i64 .. past - 1) == 0xB1B0AFBA, "wrong checkSumAdjustment"

func sharesBytes(font: SfntFont): bool =
  ## Whether loca gives the glyphs more bytes than the file has, so that one may be left out
  ## that is sound by itself.
  var size = 0
  var cut = false
  try:
    let tables = font.glyphTables
    for glyph in 0 ..< font.glyphCount:
      size += glyphBytes(font.data, tables, glyph, cut).len
  except PdfSyntaxError:
    discard
  result = size > font.data.len

proc checkGlyphsOf(
    font: SfntFont, glyphs: seq[uint16]
) {.raises: [PdfSyntaxError, PdfLimitError, PdfUnsupportedError, PdfValueError].} =
  var damaged: seq[uint16] = @[]
  let file = font.subset(glyphs, damaged)
  checkFile(file)
  doAssert file.len <= 3 * font.data.len + 6 * 0x10000, "far larger than the font"
  let cut = parseSfnt(file, MaxGlyphs)
  doAssert cut.glyphCount == font.glyphCount and cut.unitsPerEm == font.unitsPerEm
  let shares = font.sharesBytes
  for glyph in glyphs & 0'u16 & damaged:
    let before = font.outline(glyph)
    let after = cut.outline(glyph)
    # A part cut short by the file's end draws the glyph whole, but its width is the other's.
    doAssert after.advance == before.advance or glyph in damaged or before.incomplete
    if glyph in damaged:
      doAssert after.path.verbs.len == 0 and not after.incomplete
      doAssert before.incomplete or shares, "a sound glyph was left empty"
    else:
      # A bearing that hmtx lacks is 0 in the subset, which can move the shape.
      doAssert after.path == before.path or before.incomplete, "another shape"
      doAssert before.incomplete or not after.incomplete
  if damaged.len == 0:
    # A damaged glyph is empty in the subset, so nothing there asks for its sound parts.
    doAssert cut.subset(glyphs) == file, "a second subset differs"

proc checkSubset*(data: openArray[byte]) {.raises: [].} =
  ## A font file must be refused with a PDF error or give sound subsets.
  var file = newString(data.len)
  for i, b in data:
    file[i] = char(b)
  for index in 0 .. 1:
    try:
      let font = parseSfnt(file, MaxGlyphs, index)
      var all, some: seq[uint16] = @[]
      for glyph in 0 ..< font.glyphCount:
        all.add uint16(glyph)
        if glyph mod 3 == 1:
          some.add uint16(glyph)
      font.checkGlyphsOf(@[])
      font.checkGlyphsOf(some)
      font.checkGlyphsOf(all)
    except PdfError:
      discard

func subsetSeeds*(): seq[string] =
  ## Builds fonts with simple, composite and nested glyphs, hinting tables and both forms of
  ## loca.
  let
    shape = simpleGlyph(@[(0, 0, true), (90, 0, true), (0, 90, true)])
    packed =
      be16(1, 0, 0, 0, 0) & be16(4) & be16(3) & "ins" & "\x01\x37\x0F\x01\x31" & be16(
        10
      ) & "\x05\x06\x07" & be16(20) & "\x03\x02\x01"
    pair = compositeGlyph(
      be16(0x002B, 1, 5, 5, 0x2000), # Half size, and more parts follow.
      be16(0x0100, 0) & "\1\2" & be16(2) & "in", # By points, then instructions.
    )
    outer = compositeGlyph(be16(0x0203, 2, 7, 0))
    glyphs = [shape, packed, pair, outer, "", shape]
    hinting = @[
      (tag: "cvt ", bytes: be16(1, 2, 3)),
      (tag: "fpgm", bytes: "\1"),
      (tag: "prep", bytes: "\2\3\4\5"),
    ]
  result = @[
    fontFile(glyphFontTables(glyphs)),
    fontFile(hinting & glyphFontTables(glyphs, long = true)),
    collection([requiredTables(), hinting & glyphFontTables(glyphs)]),
  ]

func subsetFindings*(): seq[string] =
  ## Inputs that failed here once. In the first, glyphs 1 and 5 are damaged and have sound
  ## parts, whose bearings a second subset leaves out. In the second, composite glyph 3 has
  ## a part, glyph 1, that runs past the end of the file: its width comes from its second part.
  const DamagedWithParts =
    "00010000000600000000000068656164000000000000006C000000366868656100000000000000A400000024" &
    "686D747800000000000000C8000000186D61787000000000000000E0000000066C6F636100000000000000E8" &
    "0000000E676C796600000000000000F80000008C0001000000000000000000005F0F3CF5000003E800000000" &
    "000000000000000000000000FFCEFF38038403200000000800020000000000000001000002EEFF06005A0258" &
    "00000000000000010000000000000000000000000000000601F4000000000000000017000320000003840000" &
    "03E8000000010000000600000000000F001F002E00370037000000000000000000005F0F3CF5000003E80000" &
    "0000000000000000000000000000FFCEFF38038403200000000800020000000000000001000002EEFF06005A" &
    "025800000000000000010000000000000000000000000000000601F400000000000000001700032000000384" &
    "000003E8000000010000000600000000000F001F002E00370037004600000001000000000000000000020000" &
    "0001000101005AFFA600000000005A000001000000000000000000040003696E7301370F0131000A05060700" &
    "14030201FFFF0000000000000000002B00014100000000000000000500052000004600000001000000000000" &
    "0000000200000001000101005AFFA600000000005A000001000000000000000000040003696E7301370F0131" &
    "000A0506070014030201FFFF0000000000000000002B00014100000000000000000500052000010000000102" &
    "0002696EFFFF000000000000000002030002000700000001000000000000000000020000F8FE010000005AFF" &
    "A600000000E9E9E9E9E9E9E9E9E9E9E9E9E9E9E9E9005A00"
  const CompositeWidth =
    "00010000000600000000000068656164000000000000006C000000366868656100000000000000A400000024" &
    "686D747800000000000000C8000000186D61787000000000000000E0000000066C6F636100000000000000E8" &
    "0000000E676C796600000000000000F80000008C0001000000000000000000005F0F3CF5000003E800000000" &
    "000000000000000000000000FFCEFF30038403200000000800020000000000000401000002EEFF06005A0258" &
    "00000000000001000000000000400000000000000000000601F400000258000002BC00000320000003840000" &
    "03E8000000010000000600000000000F2E00001F003700370046000000010000000000000000000200000101" &
    "010000005AFFA600000000005A000001000000000000000000040003696E7301370F0131000A050607001403" &
    "0201FFFF0000000000000000002B000102EEFF06005A02580000000000000001000000000000000000000000" &
    "0000000601F400000258000002BC0000032000000384000003E8000000010000000600000000000F001F002E" &
    "003700370046000000010000000000000000000200000101010000005AFFA600000000005A00000100000000" &
    "0101000000A60059FFFFFFFF005A00"
  result = @[parseHexStr(DamagedWithParts), parseHexStr(CompositeWidth)]

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in subsetSeeds() & subsetFindings():
      writeFile(corpus / ("subset-" & $i), seed)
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
        checkSubset([])
      else:
        checkSubset(data.toOpenArray(0, size - 1))
      result = 0
