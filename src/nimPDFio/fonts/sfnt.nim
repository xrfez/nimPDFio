## Reads the tables of TrueType and OpenType font files: metrics, widths, names and the
## glyphs of characters.
##
## Fonts taken from a PDF are often stripped, so only the tables head, maxp, hhea and hmtx
## are required. What a missing table would have said stays empty or zero.
##
## Damage in a required table raises `PdfSyntaxError`, but an hmtx that is too short or runs
## past the end of the file is read as far as it goes. A missing left side bearing raises
## when it is read. An hhea that counts no widths is damage that does not raise either: every
## glyph then has a width and a left side bearing of 0, as FreeType has it.
##
## The glyphs can be sound without the tables name, post, OS/2 and cmap, so damage in these
## never raises. Of name and cmap only the damaged records and character tables are left out,
## while a damaged post or OS/2 counts as missing. A character table whose codes are out of
## order, or lead to a glyph the font does not have, is kept and listed: `glyphOf` gives 0 for
## a character that is not found, or has no such glyph. When the file was cut off, the last
## table in it is read as far as it goes. `SfntFont.damagedTables` names every table concerned.
##
## A damaged table that `parseSfnt` does not read is reported by `tableRange`.

import std/[options, strutils, tables]
from std/unicode import Rune, add, toRunes
import ../limits
import ./sfntcmap

type
  GlyphNaming = enum
    gnNone
    gnStandard ## Glyph n has the n-th standard Macintosh name.
    gnListed ## The post table has a name number for each glyph.
    gnUnsupported

  GlyphNames = object ## What the post table says about glyph names.
    naming: GlyphNaming
    table: Slice[int]
    listedGlyphs: int ## Glyphs with a name number.
    starts: seq[int]
      ## The font's own names: where each length byte stands. A cut table lacks the last ones.

  Os2Metrics* = object
    ## The OS/2 table. A field that the table is too short for, or that was cut off with the
    ## end of the file, is zero.
    weightClass*: int ## 400 for regular, 700 for bold.
    widthClass*: int ## 5 for normal, less for condensed.
    embedding*: int ## The fsType bits: what the font's licence says about embedding.
    familyClass*: int
      ## The IBM family class in the high byte, its subclass in the low one.
    selection*: int ## The fsSelection bits: bit 0 for italic, bit 5 for bold.
    typoAscent*, typoDescent*, typoLineGap*: int
    winAscent*, winDescent*: int ## Both count away from the baseline.
    xHeight*, capHeight*: int

  SfntFont* = object
    ## A font file. Lengths are in font units, `unitsPerEm` of which make the font size.
    familyName*, postScriptName*: string ## UTF-8, empty when the font has none.
    fontCount*: int ## Fonts in the file. Only a collection has more than one.
    glyphCount*: int
    unitsPerEm*: int
    xMin*, yMin*, xMax*, yMax*: int ## The box around all glyphs.
    ascent*, descent*, lineGap*: int
      ## From hhea. A descent below the baseline is negative.
    italicAngle*: float64 ## Degrees counter-clockwise from the vertical.
    underlinePosition*, underlineThickness*: int
    fixedPitch*: bool
    os2*: Option[Os2Metrics]
    damagedTables*: seq[string]
      ## The tags of the tables that are damaged and yet did not raise. name, post, OS/2 and
      ## cmap were left out, in part or whole. Other names or characters can still be there.
      ## cmap is also listed when a font has more than 64 different character tables (the
      ## others are left out), when a character's glyph is one the font does not have, and when
      ## the ranges of codes in formats 4 and 12 are out of order. `glyphOf` then gives 0 for
      ## the characters concerned.
      ## hmtx is shorter than hhea claims or runs past the end of the file. Glyphs without a
      ## width then have the last one it holds, or 0. A missing bearing raises when read.
      ## hhea is listed when it counts no widths: all widths and bearings are then 0.
    data: string
    tables: Table[string, int] ## Where each tag's entry stands in the table directory.
    hmtx: Slice[int]
    advanceCount: int
      ## Glyphs with a width of their own. The rest repeat the last one. 0 without any width.
    hMetricCount: int
      ## Long metrics hhea claims. A glyph past this has only a left side bearing.
    glyphNames: GlyphNames
    cmap: Cmap

const
  StandardNames = splitWhitespace(
    """
    .notdef .null nonmarkingreturn space exclam quotedbl numbersign dollar percent
    ampersand quotesingle parenleft parenright asterisk plus comma hyphen period slash
    zero one two three four five six seven eight nine colon semicolon less equal greater
    question at A B C D E F G H I J K L M N O P Q R S T U V W X Y Z bracketleft backslash
    bracketright asciicircum underscore grave a b c d e f g h i j k l m n o p q r s t u v
    w x y z braceleft bar braceright asciitilde Adieresis Aring Ccedilla Eacute Ntilde
    Odieresis Udieresis aacute agrave acircumflex adieresis atilde aring ccedilla eacute
    egrave ecircumflex edieresis iacute igrave icircumflex idieresis ntilde oacute ograve
    ocircumflex odieresis otilde uacute ugrave ucircumflex udieresis dagger degree cent
    sterling section bullet paragraph germandbls registered copyright trademark acute
    dieresis notequal AE Oslash infinity plusminus lessequal greaterequal yen mu
    partialdiff summation product pi integral ordfeminine ordmasculine Omega ae oslash
    questiondown exclamdown logicalnot radical florin approxequal Delta guillemotleft
    guillemotright ellipsis nonbreakingspace Agrave Atilde Otilde OE oe endash emdash
    quotedblleft quotedblright quoteleft quoteright divide lozenge ydieresis Ydieresis
    fraction currency guilsinglleft guilsinglright fi fl daggerdbl periodcentered
    quotesinglbase quotedblbase perthousand Acircumflex Ecircumflex Aacute Edieresis
    Egrave Iacute Icircumflex Idieresis Igrave Oacute Ocircumflex apple Ograve Uacute
    Ucircumflex Ugrave dotlessi circumflex tilde macron breve dotaccent ring cedilla
    hungarumlaut ogonek caron Lslash lslash Scaron scaron Zcaron zcaron brokenbar Eth eth
    Yacute yacute Thorn thorn minus multiply onesuperior twosuperior threesuperior onehalf
    onequarter threequarters franc Gbreve gbreve Idotaccent Scedilla scedilla Cacute
    cacute Ccaron ccaron dcroat
    """
  ) ## The 258 glyph names that the post table refers to by number.
  MacRomanHigh = toRunes(
    "ÄÅÇÉÑÖÜáàâäãåçéèêëíìîïñóòôöõúùûü†°¢£§•¶ß®©™´¨≠ÆØ∞±≤≥¥µ∂∑∏π∫ªºΩæø" &
      "¿¡¬√ƒ≈∆«»…\u00A0ÀÃÕŒœ–—“”‘’÷◊ÿŸ⁄€‹›ﬁﬂ‡·‚„‰ÂÊÁËÈÍÎÏÌÓÔ\uF8FFÒÚÛÙıˆ˜¯˘˙˚¸˝˛ˇ"
  ) ## The characters of the Mac Roman bytes from 0x80 on.
  NameIndexStart = 34 ## Where the name numbers start in a post table of format 2.
  Os2RequiredSize = 64
    ## Up to the fsSelection bits. An OS/2 table of any version has them.
  NameRecordsStart = 6
  NameRecordSize = 12
  FamilyNameId = 1
  PostScriptNameId = 6

static:
  doAssert StandardNames.len == 258
  doAssert MacRomanHigh.len == 128

func data*(f: SfntFont): lent string {.inline.} =
  ## The whole font file.
  f.data

func claimedRange(data: string, entry: int): Slice[int64] =
  ## Returns where a table lies by its directory entry, even if the file is shorter.
  let file = 0 .. data.high
  let start = u32At(data, file, entry + 8)
  result = start .. start + u32At(data, file, entry + 12) - 1

func tableRange(data: string, tables: Table[string, int], tag: string): Slice[int] =
  let entry = tables.getOrDefault(tag, -1)
  if entry < 0:
    result = 0 .. -1
  else:
    let claimed = claimedRange(data, entry)
    if claimed.b >= data.len:
      raise syntaxError(
        entry, "font table " & escape(tag) & " runs past the end of the file"
      )
    result = int(claimed.a) .. int(claimed.b)

func tableRange*(f: SfntFont, tag: string): Slice[int] =
  ## Returns where the table lies in `data`, ready for `toOpenArrayByte`. The range is empty
  ## when the font has no such table. `tag` has four characters, as in `"CFF "`.
  ##
  ## Raises `PdfSyntaxError` when the table runs past the end of the file, also for one that
  ## `parseSfnt` read as far as it goes.
  tableRange(f.data, f.tables, tag)

func remainingRange(f: SfntFont, start: int64): Slice[int] =
  ## Returns what the file has of a table that runs past its end: the bytes from `start` to
  ## the next table or, without one, to the end of the file.
  result = int(start) .. f.data.high
  for entry in f.tables.values:
    let other = claimedRange(f.data, entry)
    if other.a > start and other.len > 0:
      result.b = int(min(result.b, other.a - 1))

func presentPart*(f: SfntFont, tag: string): tuple[table: Slice[int], cut: bool] =
  ## Returns where the table lies in the file, and whether the file ends before the table does.
  let entry = f.tables.getOrDefault(tag, -1)
  if entry >= 0 and claimedRange(f.data, entry).b >= f.data.len:
    result = (f.remainingRange(claimedRange(f.data, entry).a), true)
  else:
    result = (f.tableRange(tag), false)

func requireTable(f: SfntFont, tag: string) =
  if tag notin f.tables:
    raise syntaxError(0, "font without the table " & escape(tag))

func requiredTable(f: SfntFont, tag: string): Slice[int] =
  f.requireTable(tag)
  result = f.tableRange(tag)

func findFont(data: string, index: int): tuple[start: int64, count: int] =
  ## Finds the table directory of one font of the file.
  let file = 0 .. data.high
  result = (0'i64, 1)
  if data.startsWith("ttcf"):
    let count = u32At(data, file, 8)
    requireBytes(file, 12, 4 * count)
    result.count = int(count)
  if index >= result.count:
    raise syntaxError(0, "font file without a font number " & $index)
  if data.startsWith("ttcf"):
    result.start = u32At(data, file, 12 + 4 * index)

func checkVersion(data: string, start: int64) =
  requireBytes(0 .. data.high, start, 4)
  let version = data[int(start) ..< int(start) + 4]
  case version
  of "\x00\x01\x00\x00", "true", "OTTO":
    discard
  of "typ1", "wOFF", "wOF2":
    raise unsupported("font file type " & version)
  else:
    raise syntaxError(int(start), "not a TrueType or OpenType font")

func readDirectory(data: string, start: int64): Table[string, int] =
  ## Finds where the entry of each table stands.
  checkVersion(data, start)
  let file = 0 .. data.high
  let count = u16At(data, file, start + 4)
  requireBytes(file, start + 12, 16 * count)
  for i in 0 ..< count:
    let entry = int(start) + 12 + 16 * i
    # The first of two entries with the same tag counts.
    discard result.hasKeyOrPut(data[entry ..< entry + 4], entry)

func cffTable*(data: string): Slice[int] =
  ## Returns where the CFF program of a font file lies in `data`, empty when it has none. Of
  ## a collection, that of the first font. Only the table directory is read, as a PDF may
  ## hold a font file that has no other table. A "CFF2" table counts too. In a file that also
  ## has a "glyf" table, the CFF program counts only when the file calls itself `OTTO`.
  ##
  ## Raises `PdfSyntaxError` for a damaged directory and a table that runs past the end of
  ## the file, and `PdfUnsupportedError` for the files that `parseSfnt` does not read.
  let start = findFont(data, 0).start
  let tables = readDirectory(data, start)
  if "glyf" in tables and not data.continuesWith("OTTO", int(start)):
    result = 0 .. -1
  else:
    result = tableRange(data, tables, "CFF ")
    if result.len == 0:
      result = tableRange(data, tables, "CFF2")

proc readHead(f: var SfntFont) =
  let head = f.requiredTable("head")
  f.unitsPerEm = u16At(f.data, head, 18)
  if f.unitsPerEm == 0:
    raise syntaxError(head.a + 18, "font with zero units per em")
  f.xMin = i16At(f.data, head, 36)
  f.yMin = i16At(f.data, head, 38)
  f.xMax = i16At(f.data, head, 40)
  f.yMax = i16At(f.data, head, 42)

proc readGlyphCount(f: var SfntFont, maxGlyphs: int) =
  let maxp = f.requiredTable("maxp")
  f.glyphCount = u16At(f.data, maxp, 4)
  if f.glyphCount == 0:
    raise syntaxError(maxp.a + 4, "font without glyphs")
  if f.glyphCount > maxGlyphs:
    raise limitError("maxGlyphs")

proc readHorizontal(f: var SfntFont) =
  ## Reads hhea and finds the widths in hmtx.
  let hhea = f.requiredTable("hhea")
  f.ascent = i16At(f.data, hhea, 4)
  f.descent = i16At(f.data, hhea, 6)
  f.lineGap = i16At(f.data, hhea, 8)
  let claimed = u16At(f.data, hhea, 34)
  # The shapes are sound without widths: a PDF has its own, so the letters are not refused.
  if claimed == 0:
    f.damagedTables.add "hhea"
  f.requireTable("hmtx")
  let (hmtx, cut) = f.presentPart("hmtx")
  f.hmtx = hmtx
  if cut or hmtx.len < 4 * claimed:
    f.damagedTables.add "hmtx"
  # Each width has 2 bytes and is followed by 2 that are not read, so the last may lack them.
  f.advanceCount = min(claimed, (f.hmtx.len + 2) div 4)
  f.hMetricCount = claimed

func utf16Text(data: string, text: Slice[int]): string =
  ## Decodes big-endian UTF-16. Half of a surrogate pair becomes U+FFFD.
  var pos = 0
  while pos < text.len:
    var code = u16At(data, text, pos)
    pos += 2
    if code in 0xD800 .. 0xDFFF:
      let low =
        if code < 0xDC00 and pos < text.len:
          u16At(data, text, pos)
        else:
          0
      if low in 0xDC00 .. 0xDFFF:
        code = 0x10000 + ((code - 0xD800) shl 10) + (low - 0xDC00)
        pos += 2
      else:
        code = 0xFFFD
    result.add Rune(code)

func macRomanText(data: string, text: Slice[int]): string =
  for i in text:
    if data[i] < '\x80':
      result.add data[i]
    else:
      result.add MacRomanHigh[ord(data[i]) - 0x80]

func nameRank(platform, encoding, language: int): int =
  ## Orders the copies of a name: English first, 0 for one in an encoding not read here.
  if platform == 3 and encoding in [0, 1, 10]:
    result = if language == 0x409: 4 else: 1
  elif platform == 0:
    result = 3
  elif platform == 1 and encoding == 0 and language == 0:
    result = 2

func readName(
    f: SfntFont, table: Slice[int], nameId: int
): tuple[text: string, sound: bool] =
  ## Reads the best copy of a name. `sound` is false when a copy had to be left out.
  let count = u16At(f.data, table, 2)
  let storage = u16At(f.data, table, 4)
  let present = min(count, (table.len - NameRecordsStart) div NameRecordSize)
  result.sound = present == count
  # Only the best copy is decoded: many records can point at the same long text.
  var bestRank = 0
  var best = 0 .. -1
  var isMacRoman = false
  for i in 0 ..< present:
    let entry = NameRecordsStart + NameRecordSize * i
    if u16At(f.data, table, entry + 6) == nameId:
      let platform = u16At(f.data, table, entry)
      let rank = nameRank(
        platform, u16At(f.data, table, entry + 2), u16At(f.data, table, entry + 4)
      )
      if rank > 0:
        let size = u16At(f.data, table, entry + 8)
        let start = storage + u16At(f.data, table, entry + 10)
        let wholeUnits = platform == 1 or size mod 2 == 0
        if start + size > table.len or not wholeUnits:
          result.sound = false
        elif rank > bestRank:
          bestRank = rank
          best = table.a + start ..< table.a + start + size
          isMacRoman = platform == 1
  result.text =
    if isMacRoman:
      macRomanText(f.data, best)
    else:
      utf16Text(f.data, best)

proc readNames(f: var SfntFont, table: Slice[int], cut: bool): bool =
  let family = f.readName(table, FamilyNameId)
  let postScript = f.readName(table, PostScriptNameId)
  f.familyName = family.text
  f.postScriptName = postScript.text
  result = family.sound and postScript.sound

func holds(table: Slice[int], pos, count: int): bool {.inline.} =
  pos + count <= table.len

func presentU16(data: string, table: Slice[int], pos: int): int =
  ## Reads a number as `u16At` does, 0 when the table ends before it.
  if table.holds(pos, 2):
    result = u16At(data, table, pos)

func presentI16(data: string, table: Slice[int], pos: int): int =
  if table.holds(pos, 2):
    result = i16At(data, table, pos)

proc readOs2(f: var SfntFont, table: Slice[int], cut: bool): bool =
  # A cut table still says something once it has the weight.
  requireBytes(table, 0, if cut: 6 else: Os2RequiredSize)
  var os2 = Os2Metrics(
    weightClass: presentU16(f.data, table, 4),
    widthClass: presentU16(f.data, table, 6),
    embedding: presentU16(f.data, table, 8),
    familyClass: presentU16(f.data, table, 30),
    selection: presentU16(f.data, table, 62),
    typoAscent: presentI16(f.data, table, 68),
    typoDescent: presentI16(f.data, table, 70),
    typoLineGap: presentI16(f.data, table, 72),
    winAscent: presentU16(f.data, table, 74),
    winDescent: presentU16(f.data, table, 76),
  )
  if presentU16(f.data, table, 0) >= 2:
    os2.xHeight = presentI16(f.data, table, 86)
    os2.capHeight = presentI16(f.data, table, 88)
  f.os2 = some(os2)
  result = true

func readListedNames(data: string, post: Slice[int], cut: bool): GlyphNames =
  ## Finds the font's own glyph names, which are as long as they say and follow one another.
  ## Of a cut table, those that are whole.
  let count = u16At(data, post, NameIndexStart - 2)
  let present =
    if cut:
      min(count, (post.len - NameIndexStart) div 2)
    else:
      count
  result = GlyphNames(naming: gnListed, table: post, listedGlyphs: present)
  var ownNames = 0
  for i in 0 ..< present:
    let number = u16At(data, post, NameIndexStart + 2 * i)
    ownNames = max(ownNames, number + 1 - StandardNames.len)
  var pos = NameIndexStart + 2 * count
  var ended = false
  while result.starts.len < ownNames and not ended:
    ended = not post.holds(pos, 1) or not post.holds(pos + 1, ord(data[post.a + pos]))
    if not ended:
      result.starts.add post.a + pos
      pos += 1 + ord(data[post.a + pos])
  if ended and not cut:
    raise syntaxError(post.b + 1, "font table ends early")

func readGlyphNames(data: string, post: Slice[int], cut: bool): GlyphNames =
  case u32At(data, post, 0)
  of 0x10000:
    result = GlyphNames(naming: gnStandard)
  of 0x20000:
    result =
      if cut and not post.holds(0, NameIndexStart):
        GlyphNames(naming: gnNone)
      else:
        readListedNames(data, post, cut)
  of 0x30000:
    result = GlyphNames(naming: gnNone)
  else:
    result = GlyphNames(naming: gnUnsupported)

proc readPost(f: var SfntFont, table: Slice[int], cut: bool): bool =
  if not cut:
    requireBytes(table, 0, 16)
  let names = readGlyphNames(f.data, table, cut)
  # The angle is a signed number with 16 bits after the point.
  let angle =
    if table.holds(4, 4):
      float64(i16At(f.data, table, 4)) + float64(u16At(f.data, table, 6)) / 65536
    else:
      0.0
  let fixedPitch = table.holds(12, 4) and u32At(f.data, table, 12) != 0
  f.glyphNames = names
  f.italicAngle = angle
  f.underlinePosition = presentI16(f.data, table, 8)
  f.underlineThickness = presentI16(f.data, table, 10)
  f.fixedPitch = fixedPitch
  result = true

proc readCmap(f: var SfntFont, table: Slice[int], cut: bool): bool =
  f.cmap = parseCmap(f.data, table, f.glyphCount)
  result = not f.cmap.damaged

proc readLesser(
    f: var SfntFont,
    tag: string,
    read: proc(f: var SfntFont, table: Slice[int], cut: bool): bool {.
      nimcall, gcsafe, raises: [PdfSyntaxError]
    .},
) =
  ## Reads a table that the glyphs do not need, and lists it when it is damaged. `read`
  ## returns false when it left out a part. It must leave the font as it was when it raises.
  let (table, cut) = f.presentPart(tag)
  var sound = not cut
  # When another table follows a cut one, the file was not cut there: the size is wrong, and
  # nothing says where the table ends.
  if table.len > 0 and (not cut or table.b == f.data.high):
    try:
      if not f.read(table, cut):
        sound = false
    except PdfSyntaxError:
      sound = false
  if not sound:
    f.damagedTables.add tag

func advanceWidth*(f: SfntFont, glyph: Natural): int =
  ## The glyph's width in font units, 0 when the font has no such glyph or no widths.
  if glyph < f.glyphCount and f.advanceCount > 0:
    result = u16At(f.data, f.hmtx, 4 * min(glyph, f.advanceCount - 1))

func leftSideBearing*(f: SfntFont, glyph: Natural): int =
  ## The glyph's left side bearing in font units, 0 when the font has no such glyph or hhea
  ## counts no widths.
  ##
  ## Raises `PdfSyntaxError` when the bearing's two bytes are missing.
  if glyph < f.glyphCount and f.hMetricCount > 0:
    let pos =
      if glyph < f.hMetricCount:
        4 * glyph + 2
      else:
        4 * f.hMetricCount + 2 * (glyph - f.hMetricCount)
    result = i16At(f.data, f.hmtx, pos)

func glyphName*(f: SfntFont, glyph: Natural): string =
  ## The glyph's name, empty when the font does not name it.
  ##
  ## Raises `PdfUnsupportedError` when the post table's format is not 1, 2 or 3.
  if glyph < f.glyphCount:
    case f.glyphNames.naming
    of gnNone:
      discard
    of gnStandard:
      if glyph < StandardNames.len:
        result = StandardNames[glyph]
    of gnListed:
      if glyph < f.glyphNames.listedGlyphs:
        let number = u16At(f.data, f.glyphNames.table, NameIndexStart + 2 * glyph)
        let own = number - StandardNames.len
        if own < 0:
          result = StandardNames[number]
        elif own < f.glyphNames.starts.len:
          let start = f.glyphNames.starts[own]
          result = f.data[start + 1 .. start + ord(f.data[start])]
    of gnUnsupported:
      raise unsupported("glyph names in a post table of an old format")

func knownGlyph(f: SfntFont, glyph: int64): int =
  # Listed when the font is read. A stripped font's stale glyph is not a character.
  if glyph < f.glyphCount:
    int(glyph)
  else:
    0

func glyphOf*(f: SfntFont, rune: Rune): int =
  ## Finds a character's glyph in the font's largest Unicode table. Returns 0 when the font
  ## has no such character, or no Unicode table, as symbolic fonts often do. It is 0 too when
  ## the character's glyph is one the font does not have; `damagedTables` then lists cmap.
  ##
  ## Raises `PdfUnsupportedError` when no Unicode table has a format read here: 0, 4, 6 or 12.
  f.knownGlyph(f.cmap.unicodeGlyph(f.data, int64(rune)))

func glyphOf*(f: SfntFont, platform, encoding, code: int): int =
  ## Finds the glyph of a code in the table of one platform and encoding. Symbolic fonts have
  ## (3, 0), often with codes from 0xF000 on, and (1, 0). Returns 0 when the font has no such
  ## code or table, or the glyph is one the font does not have, and raises as the search by
  ## character does.
  f.knownGlyph(f.cmap.glyph(f.data, (platform, encoding), code))

iterator characters*(f: SfntFont): tuple[rune: Rune, glyph: int] =
  ## Yields each character that has a glyph in the font's largest Unicode table, in ascending
  ## order, with the glyph that `glyphOf` finds. When the ranges of codes are out of order,
  ## characters that `glyphOf` still finds can be missing; `damagedTables` then lists cmap.
  ##
  ## Raises as the search by character does.
  for codes in f.cmap.unicodeRanges(f.data, f.glyphCount):
    for code in codes.a .. min(codes.b, 0x10FFFF):
      # Halves of a surrogate pair are no characters.
      if code notin 0xD800'i64 .. 0xDFFF'i64:
        let glyph = f.glyphOf(Rune(code))
        if glyph > 0:
          yield (Rune(code), glyph)

func hasCmap*(f: SfntFont, platform, encoding: int): bool =
  ## Whether the font has a character table for the platform and encoding, in any format.
  (platform, encoding) in f.cmap

proc parseSfnt*(data: sink string, maxGlyphs: Natural, index: Natural = 0): SfntFont =
  ## Reads a font file and keeps `data`. `index` picks a font of a collection.
  ##
  ## Damage in name, post, OS/2 or cmap does not raise, nor do widths missing from hmtx, an
  ## hhea that counts none, or a file that ends inside hmtx or one of those four: see
  ## `SfntFont.damagedTables`.
  ##
  ## Raises `PdfSyntaxError` for a damaged table directory, a missing or damaged required
  ## table or an `index` that the file does not have, `PdfLimitError` for more than
  ## `maxGlyphs` glyphs, and `PdfUnsupportedError` for WOFF files and Type 1 fonts in an sfnt
  ## file.
  let (start, count) = findFont(data, index)
  result = SfntFont(data: ensureMove(data), fontCount: count)
  result.tables = readDirectory(result.data, start)
  result.readHead()
  result.readGlyphCount(maxGlyphs)
  result.readHorizontal()
  result.readLesser("name", readNames)
  result.readLesser("post", readPost)
  result.readLesser("OS/2", readOs2)
  result.readLesser("cmap", readCmap)
