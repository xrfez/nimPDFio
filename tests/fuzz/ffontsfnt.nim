## Checks font files: parsing one, then every question a caller can ask of the result.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/assertions
import nimPDFio/objects
import nimPDFio/fonts/sfnt

type FontTable* = tuple[tag, bytes: string]

const
  MaxGlyphs = 300 ## Keeps one input fast, and lets inputs reach the limit.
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
  for format in [0x10000, 0x25000, 0x30000]:
    result.add fontFile(requiredTables() & (tag: "post", bytes: postTable(format)))

proc checkTables(font: SfntFont) {.raises: [].} =
  for tag in ["head", "glyf", "CFF ", "cmap"]:
    try:
      let table = font.tableRange(tag)
      doAssert table.len == 0 or (table.a >= 0 and table.b < font.data.len),
        "table outside the file"
    except PdfError:
      discard

proc checkGlyphs(font: SfntFont) {.raises: [].} =
  for glyph in 0 .. font.glyphCount:
    try:
      let width = font.advanceWidth(glyph)
      doAssert width in 0 .. 0xFFFF
      let name = font.glyphName(glyph)
      doAssert name.len <= 255
      doAssert glyph < font.glyphCount or (width == 0 and name == ""),
        "answer for a glyph the font lacks"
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
      checkGlyphs(font)
    except PdfError:
      discard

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
      if size == 0:
        checkFont([])
      else:
        checkFont(data.toOpenArray(0, size - 1))
      result = 0
