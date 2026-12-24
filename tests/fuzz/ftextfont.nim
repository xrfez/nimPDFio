## Loads the font in a file whose objects the fuzzer writes, and asks it about every code.
##
## Build and run it with `nim fuzz ftextfont`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[assertions, math, options, strutils, unicode]
import nimPDFio/[limits, objects, reader]
import nimPDFio/text/font
import ./fdocpages
from ./ffontsfnt import
  FontTable, be16, cmapGroups, cmapRun, cmapSegments, cmapTable, fontFile, postTable,
  requiredTables
from ./ffontcff import cffFont, cidFont, namedFont
from ./ffonttype1 import smallFont, type1Font

const Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.

func streamOf(data: string, entries = ""): string =
  "<</Length " & $data.len & entries & ">>stream\n" & data & "\nendstream"

proc fontSeeds*(): seq[string] =
  ## Bodies of the objects of a file, the font first, as the fuzzer's input holds them.
  let tables = @[
    (tag: "cmap", bytes: cmapTable([(3, 0, cmapRun()), (3, 1, cmapSegments())])),
    (tag: "post", bytes: postTable(0x20000, be16(4, 0, 36, 258, 259) & "\3one\3two")),
  ]
  let full = @[(tag: "cmap", bytes: cmapTable([(3, 10, cmapGroups())]))]
  let program = streamOf(fontFile(requiredTables() & tables))
  let map = streamOf(
    "begincmap 1 begincodespacerange <00> <FF> endcodespacerange " &
      "1 beginbfrange <0041> <0043> <0391> endbfrange endcmap",
    "/UseCMap 3 0 R",
  )
  @[
    [
      "<</Subtype/TrueType/BaseFont/ABCDEF+Map/FirstChar 65/LastChar 67" &
        "/Widths[500 600.5 4 0 R]/Encoding<</BaseEncoding/WinAnsiEncoding" &
        "/Differences[66/eacute/two]>>/ToUnicode 3 0 R" &
        "/FontDescriptor<</Flags 32/MissingWidth 250/FontFile2 2 0 R>>>>", program, map,
      "700",
    ].join(Separator),
    [
      "<</Subtype/TrueType/BaseFont/Map/FontDescriptor<</Flags 4/FontFile2 2 0 R>>>>",
      program,
    ].join(Separator),
    [
      "<</Subtype/TrueType/FontDescriptor<</Flags 4/FontFile2 2 0 R>>>>",
      streamOf(fontFile(requiredTables() & full)),
    ].join(Separator),
    "<</Subtype/Type1/BaseFont/Symbol/Encoding<</Differences[1/a/b 9/c]>>>>",
    "<</Subtype/Type3/CharProcs<<>>/FontMatrix[.01 0 0 .01 0 0]/Widths[9]/FirstChar 1" &
      "/Encoding<</Differences[1/a]>>>>",
    [
      "<</Subtype/Type0/BaseFont/Map/Encoding 3 0 R/ToUnicode 3 0 R/DescendantFonts[4 0 R]>>",
      streamOf(fontFile(requiredTables() & full)),
      streamOf(
        "begincmap /WMode 1 def 2 begincodespacerange <00> <7F> <8000> <FFFF> " &
          "endcodespacerange 1 begincidrange <40> <43> 0 endcidrange endcmap"
      ),
      "<</Subtype/CIDFontType2/DW 900/W[1[500 600]7 9 700]/DW2[880 -1000]" &
        "/W2[1[-500 250 700]7 9 -400 1 2]/CIDToGIDMap 5 0 R" &
        "/FontDescriptor<</Flags 4/FontFile2 2 0 R>>>>",
      streamOf("\0\0\0\2\0\1\0\3"),
    ].join(Separator),
    [
      "<</Subtype/Type0/Encoding/Identity-V/DescendantFonts[<</Subtype/CIDFontType2" &
        "/FontDescriptor<</FontFile2 2 0 R>>>>]>>", program,
    ].join(Separator),
    [
      "<</Subtype/Type1/Encoding<</Differences[67/A]>>" &
        "/FontDescriptor<</FontFile 2 0 R>>>>",
      streamOf(type1Font(smallFont())),
    ].join(Separator),
    [
      "<</Subtype/Type1/FontDescriptor<</FontFile3 2 0 R>>>>",
      streamOf(cffFont(namedFont()), "/Subtype/Type1C"),
    ].join(Separator),
    [
      "<</Subtype/Type0/Encoding/Identity-H/DescendantFonts[<</Subtype/CIDFontType0" &
        "/FontDescriptor<</FontFile3 2 0 R>>>>]>>",
      streamOf(fontFile([(tag: "CFF ", bytes: cffFont(cidFont()))], "OTTO")),
    ].join(Separator),
  ]

proc checkCode(font: PdfFont, code: CmapCode) =
  let text = font.text(code)
  doAssert (text.source == tsNone) == (text.text.len == 0), "text and source disagree"
  doAssert validateUtf8(text.text) == -1, "invalid UTF-8"
  let glyph = font.glyph(code)
  doAssert (glyph.status == gsFound) == (glyph.number > 0), "glyph and status disagree"
  doAssert glyph.number in 0 .. 0xFFFF
  let column = font.verticalMetrics(code)
  for number in [font.width(code), column.advance, column.originX, column.originY]:
    doAssert number.classify notin {fcNan, fcInf, fcNegInf}

proc checkOutline(font: PdfFont, code: byte) =
  ## Shapes have targets of their own, so that one of a simple font is enough here.
  let one = CmapCode(value: uint32(code), size: 1, valid: true)
  let shape = font.outline(one)
  if font.kind <= ftType3:
    let hasShapes = font.glyph(one).status in {gsNoGlyph, gsFound}
    doAssert shape.isSome == hasShapes, "outline and status disagree"

proc checkString(font: PdfFont, text: openArray[byte]) =
  var pos = 0
  while pos < text.len:
    let code = font.nextCode(text, pos)
    doAssert code.size in 1 .. 4 and code.size <= text.len - pos, "no progress"
    font.checkCode(code)
    pos += code.size
  doAssert font.nextCode(text, pos).size == 0

proc tryFont(file: string, limits: PdfLimits): Option[PdfFont] {.raises: [].} =
  try:
    var r = openPdf(file, limits)
    result = some(r.loadFont(toPdf(PdfRef(num: 1))))
  except PdfError:
    result = none(PdfFont)

proc checkFonts*(input: string) {.raises: [].} =
  ## Only a PDF error may refuse the font, and every byte string can be asked about.
  let limits = PdfLimits(
    maxGlyphs: 2000,
    maxFontEntries: 200_000,
    maxCmapEntries: 2000,
    maxDecodedStreamBytes: 1_000_000,
  )
  let loaded = tryFont(fileOf(input.split(Separator)), limits)
  if loaded.isSome:
    var text: seq[byte] = @[]
    for code in byte.low .. byte.high:
      text.add [code, 0, code]
    loaded.get.checkString(text)
    loaded.get.checkString(input.toOpenArrayByte(0, input.high))
    loaded.get.checkOutline(65)

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in fontSeeds():
      writeFile(corpus / ("font-" & $i), seed)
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
      var input = newString(size)
      if size > 0:
        copyMem(addr input[0], data, size)
      checkFonts(input)
      result = 0
