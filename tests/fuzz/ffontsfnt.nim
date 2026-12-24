## Checks font files: parsing one, then every question a caller can ask of the result, and of
## the font to write with that is made of it.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, options, unicode]
import nimPDFio/[geometry, limits, objects]
import nimPDFio/fonts/[glyf, sfnt, ttsubset]
import nimPDFio/stdfonts
import nimPDFio/write/fontface

type FontTable* = tuple[tag, bytes: string]

const
  MaxGlyphs = 300 ## Keeps one input fast, and lets inputs reach the limit.
  MaxMeasured = 500 ## Characters of one font that are measured one by one.
  TrueType* = "\x00\x01\x00\x00"

func be16*(values: varargs[int]): string =
  ## Writes 16-bit numbers as a font file holds them. Negative ones wrap around.
  for v in values:
    result.add char(v shr 8 and 0xFF)
    result.add char(v and 0xFF)

func be32*(values: varargs[int64, int64]): string =
  for v in values:
    result.add be16(int(v shr 16 and 0xFFFF), int(v and 0xFFFF))

func fontFile*(tables: openArray[FontTable], version = TrueType, base = 0): string =
  ## Builds a font whose first byte stands `base` bytes into its file.
  result = version & be16(tables.len, 0, 0, 0)
  var body = ""
  let bodyStart = base + 12 + 16 * tables.len
  for table in tables:
    result.add table.tag & be32(0, bodyStart + body.len, table.bytes.len)
    body.add table.bytes
    while body.len mod 4 != 0:
      body.add '\0'
  result.add body

func collection*(fonts: openArray[seq[FontTable]]): string =
  ## Builds a font collection.
  result = "ttcf" & be32(0x10000, fonts.len)
  var body = ""
  let bodyStart = result.len + 4 * fonts.len
  for font in fonts:
    let start = bodyStart + body.len
    result.add be32(start)
    body.add fontFile(font, base = start)
  result.add body

func requiredTables*(): seq[FontTable] =
  ## Builds the four tables no font can lack: 4 glyphs, of which 2 have a width of their own.
  let head =
    be32(0x10000, 0, 0, 0x5F0F3CF5) & be16(0, 1000) & be32(0, 0, 0, 0) &
    be16(-50, -200, 900, 800) & be16(0, 8, 2, 0, 0)
  let hhea =
    be32(0x10000) & be16(750, -250, 90, 600) & be16(0, 0, 0, 1, 0, 0) &
    be16(0, 0, 0, 0, 0, 2)
  @[
    (tag: "head", bytes: head),
    (tag: "hhea", bytes: hhea),
    (tag: "hmtx", bytes: be16(500, 10, 600, 20, 30, 40)),
    (tag: "maxp", bytes: be32(0x10000) & be16(4)),
  ]

func postTable*(format: int, names = ""): string =
  ## Builds a post table: slanted by 12.5 degrees, fixed pitch. `names` follows the header.
  be32(format, -0xC8000) & be16(-100, 50) & be32(1, 0, 0, 0, 0) & names

func nameTable*(
    records: openArray[tuple[platform, encoding, language, id: int, text: string]]
): string =
  result = be16(0, records.len, 6 + 12 * records.len)
  var storage = ""
  for r in records:
    result.add be16(r.platform, r.encoding, r.language, r.id, r.text.len, storage.len)
    storage.add r.text
  result.add storage

func os2Table*(version: int): string =
  ## Builds an OS/2 table as long as versions 2 to 4 have it.
  be16(version, 480, 700, 5, 4) & be16(1, 2, 3, 4, 5, 6, 7, 8, 9, 10) & be16(0x0802) &
    be32(0, 0, 0) & be16(0, 0, 0) & be32(0, 0, 0) & be16(0x21, 32, 255) &
    be16(740, -240, 80, 900, 210) & be32(0, 0) & be16(510, 710, 0, 32, 2)

func cmapTable*(
    subtables: openArray[tuple[platform, encoding: int, bytes: string]]
): string =
  result = be16(0, subtables.len)
  var body = ""
  for subtable in subtables:
    result.add be16(subtable.platform, subtable.encoding)
    result.add be32(4 + 8 * subtables.len + body.len)
    body.add subtable.bytes
  result.add body

func cmapBytes*(): string =
  ## Builds a subtable of format 0: "A" is glyph 1, byte 255 is glyph 3.
  result = be16(0, 262, 0)
  for code in 0 .. 255:
    result.add(
      case code
      of 65: '\1'
      of 255: '\3'
      else: '\0'
    )

func cmapSegments*(): string =
  ## Builds a subtable of format 4. Codes 0x20 to 0x22 are glyphs 1 to 3 by their delta. Codes
  ## 0x41 to 0x43 are glyphs 3, none and 2 by the array at the end, with a delta of 1.
  be16(4, 46, 0, 6, 4, 1, 2) & be16(0x22, 0x43, 0xFFFF) & be16(0) &
    be16(0x20, 0x41, 0xFFFF) & be16(-0x1F, 1, 1) & be16(0, 4, 0) & be16(2, 0, 1)

func cmapRun*(): string =
  ## Builds a subtable of format 6: codes 0xF041 to 0xF043 are glyphs 2, none and 1.
  be16(6, 16, 0, 0xF041, 3, 2, 0, 1)

func cmapGroups*(): string =
  ## Builds a subtable of format 12: "a" and "b" are glyphs 1 and 2, U+1F600 is glyph 3.
  be16(12, 0) & be32(40, 0, 2) & be32(0x61, 0x62, 1) & be32(0x1F600, 0x1F600, 3)

type GlyphPoint* = tuple[x, y: int, on: bool]

func simpleGlyph*(contours: varargs[seq[GlyphPoint]]): string =
  ## Builds a simple glyph whose coordinates all take two bytes.
  var
    ends = ""
    flags = ""
    xs = ""
    ys = ""
    count, x, y = 0
  for contour in contours:
    for p in contour:
      flags.add char(ord(p.on))
      xs.add be16(p.x - x)
      ys.add be16(p.y - y)
      (x, y) = (p.x, p.y)
      inc count
    ends.add be16(count - 1)
  be16(contours.len, 0, 0, 0, 0) & ends & be16(0) & flags & xs & ys

func compositeGlyph*(parts: varargs[string]): string =
  ## Builds a composite glyph. Each part is its flags, glyph, arguments and scale.
  result = be16(-1, 0, 0, 0, 0)
  for part in parts:
    result.add part

func glyphFontTables*(glyphs: openArray[string], long = false): seq[FontTable] =
  ## Builds the tables of a TrueType font with these glyphs, `""` for one without a shape.
  ## Glyph n is 500 + 100 n units wide. glyf is the last table.
  var loca, glyf, hmtx = ""
  proc offset() =
    if long:
      loca.add be32(glyf.len)
    else:
      loca.add be16(glyf.len div 2)

  for i, glyph in glyphs:
    offset()
    glyf.add glyph
    if not long and glyf.len mod 2 != 0:
      glyf.add '\0'
    hmtx.add be16(500 + 100 * i, 0)
  offset()
  for table in requiredTables():
    var bytes = table.bytes
    case table.tag
    of "head":
      bytes[50 .. 51] = be16(ord(long))
    of "hhea":
      bytes[34 .. 35] = be16(glyphs.len)
    of "hmtx":
      bytes = hmtx
    of "maxp":
      bytes[4 .. 5] = be16(glyphs.len)
    result.add (table.tag, bytes)
  result.add (tag: "loca", bytes: loca)
  result.add (tag: "glyf", bytes: glyf)

func charTable*(pairs: openArray[(int, int)]): string =
  ## A Unicode table that gives characters, in ascending order, their glyphs.
  var groups = ""
  for (code, glyph) in pairs:
    groups.add be32(code, code, glyph)
  cmapTable([(3, 10, be16(12, 0) & be32(16 + groups.len, 0, pairs.len) & groups)])

func triangleTables*(pairs: openArray[(int, int)]): seq[FontTable] =
  ## A font of 260 glyphs, so that some numbers need two bytes. Glyph n is a triangle 50 + n
  ## units high and 500 + 100 n thousandths wide. Glyph 4 has no shape, like a space.
  var glyphs = newSeq[string](260)
  for n, glyph in glyphs.mpairs:
    if n != 4:
      glyph = simpleGlyph(@[(0, 0, true), (90, 0, true), (0, 50 + n, true)])
  result = glyphFontTables(glyphs) & (tag: "cmap", bytes: charTable(pairs))

proc triangleFont*(pairs: openArray[(int, int)]): FontFace =
  newFontFace(fontFile(triangleTables(pairs)))

proc fontSeeds*(): seq[string] =
  ## Builds a corpus with each kind of table the parser reads.
  let names = nameTable(
    [
      (1, 0, 0, 1, "Ann\x8E"),
      (3, 1, 0x409, 1, "\0A\xD8\x3D\xDE\x00"),
      (0, 3, 0, 6, "\0P"),
    ]
  )
  let listed = be16(4, 0, 36, 258, 259) & "\x03one\x03two"
  let all =
    requiredTables() &
    @[
      (tag: "OS/2", bytes: os2Table(4)),
      (tag: "name", bytes: names),
      (tag: "post", bytes: postTable(0x20000, listed)),
    ]
  result = @[
    fontFile(requiredTables()),
    fontFile(all),
    fontFile(all & (tag: "CFF ", bytes: "\1\0\4\1"), version = "OTTO"),
    collection([all, requiredTables()]),
  ]
  let cmaps = [
    (3, 1, cmapSegments()),
    (1, 0, cmapBytes()),
    (3, 0, cmapRun()),
    (3, 10, cmapGroups()),
  ]
  result.add fontFile(requiredTables() & (tag: "cmap", bytes: cmapTable(cmaps)))
  for cmap in cmaps:
    result.add fontFile(requiredTables() & (tag: "cmap", bytes: cmapTable([cmap])))
  # The first subtable is longer than it says, and the second entry leads into it.
  let long = be16(4, 32) & cmapSegments()[4 .. ^1]
  let nested =
    be16(0, 3, 3, 1) & be32(28) & be16(3, 0) & be32(36) & be16(1, 0) &
    be32(28 + long.len) & long & cmapBytes()
  result.add fontFile(requiredTables() & (tag: "cmap", bytes: nested))
  # Cut short, these end inside a table that a font can be read without.
  let required = requiredTables()
  result.add fontFile([required[0], required[1], required[3], required[2]])
  result.add fontFile(requiredTables() & (tag: "OS/2", bytes: os2Table(4)))
  result.add fontFile(requiredTables() & (tag: "name", bytes: names))
  for format in [0x10000, 0x25000, 0x30000]:
    result.add fontFile(requiredTables() & (tag: "post", bytes: postTable(format)))

func glyphSeeds*(): seq[string] =
  ## Builds fonts with shapes, for the fuzzer to change.
  let curve =
    simpleGlyph(@[(0, 0, true), (300, 600, false), (600, 0, true), (300, 0, false)])
  result = @[
    fontFile(glyphFontTables(["", curve])),
    fontFile(glyphFontTables([curve], long = true)),
  ]

func faceSeeds*(): seq[string] =
  ## Builds fonts that text can be written with: shapes and characters.
  let shape = simpleGlyph(@[(0, 0, true), (300, 600, false), (600, 0, true)])
  let composite = compositeGlyph(be16(0x0023, 1, 10, 20), be16(0x0003, 2, 30, 40))
  let tables = glyphFontTables([shape, shape, shape, composite])
  for (encoding, bytes) in [(1, cmapSegments()), (10, cmapGroups())]:
    result.add fontFile(
      tables & (tag: "cmap", bytes: cmapTable([(3, encoding, bytes)]))
    )

proc checkTables(font: SfntFont) {.raises: [].} =
  for tag in ["head", "glyf", "CFF ", "cmap"]:
    try:
      let table = font.tableRange(tag)
      doAssert table.len == 0 or (table.a >= 0 and table.b < font.data.len),
        "table outside the file"
    except PdfError:
      discard

template answered(body: untyped) =
  ## Damage is found while parsing, so only an unsupported format may refuse a question.
  try:
    body
  except PdfUnsupportedError:
    discard
  except PdfError as error:
    doAssert false, "a parsed font refused a question: " & error.msg

proc isCut(font: SfntFont, tag: string): bool {.raises: [].} =
  try:
    discard font.tableRange(tag)
    result = false
  except PdfSyntaxError:
    result = true

proc checkDamaged(font: SfntFont) {.raises: [].} =
  ## Of a damaged post or OS/2 table that lies inside the file, nothing may be kept.
  var last = -1
  for tag in font.damagedTables:
    let at = ["hmtx", "name", "post", "OS/2", "cmap"].find(tag)
    doAssert at > last, "table listed twice, or one that a font needs"
    last = at
  for tag in ["hmtx", "name", "post", "OS/2", "cmap"]:
    doAssert not font.isCut(tag) or tag in font.damagedTables, "cut table not listed"
  if "post" in font.damagedTables and not font.isCut("post"):
    doAssert font.italicAngle == 0 and not font.fixedPitch
    answered:
      doAssert font.glyphName(0) == ""
  if "OS/2" in font.damagedTables and not font.isCut("OS/2"):
    doAssert font.os2.isNone

proc checkGlyphs(font: SfntFont) {.raises: [].} =
  for glyph in 0 .. font.glyphCount:
    answered:
      let width = font.advanceWidth(glyph)
      doAssert width in 0 .. 0xFFFF
      let name = font.glyphName(glyph)
      doAssert name.len <= 255
      doAssert glyph < font.glyphCount or (width == 0 and name == ""),
        "answer for a glyph the font lacks"

proc checkCharacters(font: SfntFont) {.raises: [].} =
  const Codes = [
    low(int32).int,
    -1,
    0,
    0x20,
    0x41,
    0x42,
    0x61,
    0xFF,
    0x100,
    0xF041,
    0xFFFF,
    0x10000,
    0x1F600,
    high(int32).int,
  ]
  for code in Codes:
    answered:
      doAssert font.glyphOf(Rune(code)) in 0 ..< font.glyphCount
    for (platform, encoding) in [(0, 3), (1, 0), (3, 0), (3, 1), (3, 10)]:
      answered:
        let glyph = font.glyphOf(platform, encoding, code)
        doAssert glyph in 0 ..< font.glyphCount
        doAssert glyph == 0 or font.hasCmap(platform, encoding)

proc checkWalk(font: SfntFont) {.raises: [].} =
  ## The walk must give the characters in order, each once and with the glyph a search finds.
  answered:
    var last = -1
    for (r, glyph) in font.characters:
      doAssert int(r) > last and int(r) notin 0xD800 .. 0xDFFF and int(r) <= 0x10FFFF
      doAssert glyph > 0 and glyph == font.glyphOf(r)
      last = int(r)

proc checkOutlines(font: SfntFont) {.raises: [].} =
  ## Every outline must be a sound path of finite points.
  for glyph in 0 .. font.glyphCount:
    let shown = font.outline(glyph)
    var points = 0
    for verb in shown.path.verbs:
      case verb
      of pvMove, pvLine:
        inc points
      of pvCubic:
        points += 3
      of pvClose:
        discard
    doAssert points == shown.path.points.len, "verbs and points differ"
    for p in shown.path.points:
      doAssert p.isFinite, "a point is not finite"

proc checkFace(file: string, index: int) {.raises: [].} =
  ## A font that was made must measure every character it does not refuse, and be cut down to
  ## any of them without losing one.
  try:
    let face = newFontFace(file, index)
    var measured = 0
    var used: seq[uint16] = @[]
    for (r, glyph) in face.parsed.characters:
      if measured < MaxMeasured:
        inc measured
        let letter = r.toUTF8
        try:
          let width = face.textWidth(float64(face.parsed.unitsPerEm), letter)
          doAssert width == float64(face.parsed.advanceWidth(glyph))
          doAssert face.firstUnencodable(letter) == -1
          doAssert int(face.characterOf(glyph)) in 1 .. int(r)
          if measured mod 3 > 0:
            used.add uint16(glyph)
        except PdfEncodingError, PdfUnsupportedError:
          doAssert face.firstUnencodable(letter) == 0
    var damaged: seq[uint16] = @[]
    discard face.parsed.subset(used, damaged)
    for glyph in used:
      doAssert glyph notin damaged, "a letter that would be left empty"
  except PdfError:
    discard

proc checkFont*(data: openArray[byte]) {.raises: [].} =
  ## A font file must be refused with a PDF error or answer every question within its bounds.
  var file = newString(data.len)
  for i, b in data:
    file[i] = char(b)
  for index in 0 .. 1:
    try:
      let font = parseSfnt(file, MaxGlyphs, index)
      doAssert font.data == file
      doAssert font.glyphCount in 1 .. MaxGlyphs
      doAssert font.unitsPerEm > 0
      checkTables(font)
      checkDamaged(font)
      checkGlyphs(font)
      checkCharacters(font)
      checkWalk(font)
      checkOutlines(font)
      checkFace(file, index)
    except PdfError:
      discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in fontSeeds() & glyphSeeds() & faceSeeds():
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
      if size == 0:
        checkFont([])
      else:
        checkFont(data.toOpenArray(0, size - 1))
      result = 0
