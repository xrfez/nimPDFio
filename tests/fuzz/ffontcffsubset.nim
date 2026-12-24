## Checks subsets of CFF fonts: the file must be sound, and must draw the glyphs as the whole
## font does.
##
## Build and run it with `nim fuzz ffontcffsubset`.
## Its seeds are fonts built as `ffontcff.nim` builds its own.

import std/[assertions, options]
import nimPDFio/objects
import nimPDFio/fonts/[cff, cffsubset, charstring2]
import ./[ffontcff, ffontcharstring]

const
  MaxGlyphs = 300 ## Keeps one input fast.
  StepsOfAll = 1 shl 20
    ## With fewer for all glyphs together, none is left out for its steps.
  Mended = [
    "header", "Name INDEX", "String INDEX", "Global Subr INDEX", "CharStrings",
    "FDSelect", "Subrs",
  ] ## Parts that a subset writes anew, so that they are never damaged there.
  InstalledFonts* = [
    "/usr/share/fonts/opentype/urw-base35/NimbusSans-Regular.otf", # Debian, Ubuntu
    "/usr/share/fonts/opentype/urw-base35/C059-BdIta.otf",
    "/usr/share/fonts/opentype/urw-base35/D050000L.otf",
    "/usr/share/fonts/gsfonts/NimbusSans-Regular.otf", # Arch
    "/usr/share/fonts/gsfonts/C059-BdIta.otf",
    "/usr/share/fonts/gsfonts/D050000L.otf",
  ] ## Real CFF fonts for the tests, where they are installed.

func bytesAt(font: CffFont, bytes: Slice[int]): string =
  font.data[bytes]

proc asksTooMuch(font: CffFont): bool {.raises: [].} =
  ## Whether the programs of all glyphs have more bytes than the font or take many steps, so
  ## that one may be left out that is sound by itself.
  var size, steps = 0
  for glyph in 0 ..< font.glyphCount:
    size += font.charstring(glyph).len
    steps += font.programCalls(glyph).steps
    for index in 0 ..< font.localSubrCount(glyph):
      size += font.localSubr(glyph, index).len
  for index in 0 ..< font.globalSubrCount:
    size += font.globalSubr(index).len
  result = size > font.data.len or steps > StepsOfAll

proc checkSameFacts(font, cut: CffFont) {.raises: [].} =
  ## Checks what a subset leaves as it is.
  doAssert cut.fontCount == 1 and cut.fontName == font.fontName
  doAssert cut.glyphCount == font.glyphCount and cut.isCid == font.isCid
  doAssert (cut.registry, cut.ordering, cut.supplement) ==
    (font.registry, font.ordering, font.supplement)
  doAssert [cut.xMin, cut.yMin, cut.xMax, cut.yMax] ==
    [font.xMin, font.yMin, font.xMax, font.yMax]
  for part in cut.damagedParts:
    doAssert part in font.damagedParts and part notin Mended, part
  doAssert cut.globalSubrCount == font.globalSubrCount
  for code in 0 .. 0xFF:
    let (before, after) = (font.glyphOf(byte(code)), cut.glyphOf(byte(code)))
    # Of a cut table only the names of the glyphs are kept, and 255 codes at most.
    doAssert before == after or
      (font.encoding.a < 0 and font.glyphName(before) == cut.glyphName(after)) or
      (font.encoding.a < 0 and (before >= font.sids.len or code == 0xFF))
  for glyph in 0 ..< font.sids.len:
    doAssert cut.cid(glyph) == font.cid(glyph)
    doAssert cut.glyphName(glyph) == font.glyphName(glyph)
  for glyph in 0 ..< font.glyphCount:
    if font.groupOf(glyph) >= 0:
      doAssert cut.groupOf(glyph) == font.groupOf(glyph)
      doAssert cut.localSubrCount(glyph) == font.localSubrCount(glyph)
      doAssert cut.fontMatrix(glyph) == font.fontMatrix(glyph)
      if font.widths(glyph).isSome:
        doAssert cut.widths(glyph) == font.widths(glyph)

proc checkGlyphsOf(font: CffFont, glyphs: seq[uint16]) {.raises: [PdfError].} =
  var damaged: seq[uint16] = @[]
  let file = font.subset(glyphs, damaged)
  doAssert file.len <= 20 * font.data.len + 4096, "far larger than the font"
  let cut = parseCff(file, MaxGlyphs)
  checkSameFacts(font, cut)
  for glyph in 0'u16 ..< uint16(font.glyphCount):
    let program = cut.bytesAt(cut.charstring(glyph))
    if glyph in damaged:
      doAssert program == "\x0E"
      doAssert font.outline(glyph).incomplete or font.asksTooMuch,
        "a sound glyph is empty"
    elif glyph == 0 or glyph in glyphs:
      doAssert program == font.bytesAt(font.charstring(glyph))
      doAssert cut.outline(glyph) == font.outline(glyph), "another shape"
    else:
      doAssert program == "\x0E" or program == font.bytesAt(font.charstring(glyph))
  if damaged.len == 0:
    doAssert cut.subset(glyphs) == file, "a second subset differs"

proc checkCffSubset*(data: openArray[byte]) {.raises: [].} =
  ## A font must be refused with a PDF error or give sound subsets.
  var file = newString(data.len)
  for i, b in data:
    file[i] = char(b)
  try:
    let font = parseCff(file, MaxGlyphs)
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

func programs(texts: varargs[string]): seq[string] =
  for text in texts:
    result.add charstring(text)

func subsetParts*(): seq[CffParts] =
  ## Builds a font by name and one by CID whose glyphs call subroutines from one another.
  ## Glyph 3 of the first is an accented letter, made of the glyphs 1 and 4.
  var named = namedFont()
  named.strings = @["alpha", "grave"]
  named.charset = "\0" & be16(34, 35, 391, 124)
  named.charstrings = programs(
    "endchar", "5 -107 callgsubr endchar", "-107 callsubr endchar",
    "10 20 65 193 endchar", "3 hmoveto -105 callsubr endchar",
  )
  named.globalSubrs =
    programs("7 hmoveto 1 2 rlineto return", "9 9 rlineto return", "4 hlineto return")
  named.private.subrs = programs(
    "8 vmoveto -106 callsubr return", "-106 callgsubr return", "6 vlineto return",
    "2 vlineto return",
  )
  var byCid = cidFont()
  byCid.globalSubrs = named.globalSubrs
  byCid.charstrings = programs(
    "endchar", "1 hmoveto -106 callsubr endchar", "2 hmoveto -107 callsubr endchar",
    "3 hmoveto -106 callsubr endchar", "-107 callgsubr endchar",
  )
  byCid.fontDicts[0].private.subrs =
    programs("10 20 rlineto return", "30 hlineto return", "return")
  byCid.fontDicts[1].private.subrs =
    programs("11 21 rlineto return", "31 hlineto -105 callgsubr return")
  result = @[named, byCid]

func subsetSeeds*(): seq[string] =
  for parts in subsetParts():
    result.add cffFont(parts)
  result.add cffSeeds()

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in subsetSeeds():
      writeFile(corpus / ("cffsubset-" & $i), seed)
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
        checkCffSubset([])
      else:
        checkCffSubset(data.toOpenArray(0, size - 1))
      result = 0
