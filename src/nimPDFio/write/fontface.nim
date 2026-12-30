## Reads TrueType font files and measures text in them: what a font is called, which
## characters it can write and how wide they are.
##
## A `FontFace` is read whole when it is made. After that only a text or a size is refused.

import std/[algorithm, atomics, options, sequtils, strutils]
from std/unicode import Rune, `==`, fastRuneAt, size, validateUtf8
import ../[limits, objects, stdfonts]
import ../fonts/[glyf, sfnt, sfntcmap, ttsubset]

const
  MaxGlyphs = 0xFFFF ## The most that a font file can count.
  LastCharacter = 0x10FFFF
  BlockSize = 0x100

  # The two lists come from the Unicode Character Database, version 14.0, by whole blocks,
  # since a new character of a script stands in a block of the script.
  #
  # Left out are scripts whose letters stand as they are typed (Thai, Lao, Tai Viet, New Tai
  # Lue), where only the marks may sit less well than a shaping program puts them; the joiner
  # U+200D, as in emoji made of several; shorthands and hieroglyphs; what came after 14.0.
  RightToLeft = [
    # Bidi_Class R or AL, and the controls RLM, RLE, RLO and RLI.
    0x0590 .. 0x08FF, # Hebrew, Arabic, Syriac, Thaana, N'Ko, Samaritan, Mandaic
    0x200F .. 0x200F,
    0x202B .. 0x202B,
    0x202E .. 0x202E,
    0x2067 .. 0x2067,
    0xFB1D .. 0xFDFF, # Hebrew and Arabic presentation forms
    0xFE70 .. 0xFEFE, # Arabic presentation forms
    0x10800 .. 0x10FFF, # Cypriot to Elymaic
    0x1E800 .. 0x1EFFF, # Mende Kikakui, Adlam, Arabic mathematical letters
  ]
  Joining = [
    # Joining_Type D, R or L, Hangul_Syllable_Type L, V or T, Indic_Positional_Category
    # Left, or Indic_Syllabic_Category Virama, Invisible_Stacker or Consonant_Subjoined.
    0x0900 .. 0x0DFF, # Devanagari to Sinhala
    0x0F00 .. 0x109F, # Tibetan, Myanmar
    0x1100 .. 0x11FF, # Hangul Jamo. The syllables from U+AC00 on are whole.
    0x1780 .. 0x18AF, # Khmer, Mongolian
    0x1900 .. 0x194F, # Limbu
    0x1A00 .. 0x1AAF, # Buginese, Tai Tham
    0x1B00 .. 0x1C4F, # Balinese, Sundanese, Batak, Lepcha
    0xA800 .. 0xA82F, # Syloti Nagri
    0xA840 .. 0xA8FF, # Phags-pa, Saurashtra, more of Devanagari
    0xA960 .. 0xAA7F, # More Hangul Jamo, Javanese, Cham, more of Myanmar
    0xAAE0 .. 0xAAFF, # More of Meetei Mayek
    0xABC0 .. 0xABFF, # Meetei Mayek
    0xD7B0 .. 0xD7FF, # More Hangul Jamo
    0x11000 .. 0x110CF, # Brahmi, Kaithi
    0x11100 .. 0x1184F, # Chakma to Dogra
    0x11900 .. 0x11AAF, # Dives Akuru, Nandinagari, Zanabazar Square, Soyombo
    0x11C00 .. 0x11EFF, # Bhaiksuki to Makasar
  ]

type
  FaceData = object
    font: SfntFont
    blocks: array[LastCharacter div BlockSize + 1, uint16]
      ## For each 256 characters, which block of `glyphs` has theirs. Block 0 has none.
    glyphs: seq[uint16]
      ## The glyph of each character that can be written, 0 for one that cannot.
    byGlyph: seq[Rune]
      ## The characters that can be written, glyph after glyph, ascending within each. The
      ## place among those of its glyph is the rank of a character.
    starts: seq[int32]
      ## For each glyph where its characters start in `byGlyph`, and then where the last end.

  SharedFace = object
    otherOwners: Atomic[int] ## Handles besides one.
    face: FaceData
      ## Never changes once a caller has the handle, so reading needs no lock.

  FontFace* = object
    ## A TrueType font file, read once to measure text and to write it with `Content.text`.
    ##
    ## A copy is another name for the same font and equal to it. It costs no memory, and any
    ## number of threads may use copies at once, each its own, because nothing in the font
    ## changes. The font is freed with its last copy. The default value is no font: every
    ## call raises `PdfValueError` for it.
    shared: ptr SharedFace

  EmbeddingLevel* = enum
    ## How far a font file lets itself be put into documents: fsType in its OS/2 table.
    elUnstated ## The file does not say, or the table that would is missing or damaged.
    elInstallable ## Without limit.
    elRestricted ## Not without leave of the font's maker.
    elPreviewPrint ## In documents that are read and printed.
    elEditable ## Also in documents that are edited.

  EmbeddingRights* = object ## What a font file says about being embedded.
    level*: EmbeddingLevel
    wholeFontOnly*: bool ## The font asks not to be cut down to the letters used.
    bitmapsOnly*: bool ## Only bitmaps may be embedded, not the outlines.

proc `=destroy`*(font: FontFace) =
  ## Lets go of the font, which is freed with its last copy.
  if font.shared != nil:
    if font.shared.otherOwners.fetchSub(1, moAcquireRelease) == 0:
      `=destroy`(font.shared.face)
      deallocShared(font.shared)

proc `=wasMoved`*(font: var FontFace) =
  ## Leaves the default value, which is no font.
  font.shared = nil

proc `=dup`*(source: FontFace): FontFace =
  ## Gives another name for the same font.
  if source.shared != nil:
    discard source.shared.otherOwners.fetchAdd(1, moRelaxed)
  result.shared = source.shared

proc `=copy`*(target: var FontFace, source: FontFace) =
  ## Makes `target` another name for the font of `source`.
  # Counted before the target lets go, so that a font copied onto itself stays.
  if source.shared != nil:
    discard source.shared.otherOwners.fetchAdd(1, moRelaxed)
  `=destroy`(target)
  target.shared = source.shared

func isIn(r: Rune, ranges: openArray[Slice[int]]): bool =
  result = false
  for range in ranges:
    if int(r) in range:
      return true

func isControl(r: Rune): bool =
  ## Fonts give line ends and the like a blank glyph, which would hide them in the text.
  ## U+2028 and U+2029 are line ends as well.
  let code = int(r)
  result = code in 0 .. 0x1F or code in 0x7F .. 0x9F or code == 0x2028 or code == 0x2029

func hasOverlaidGlyphs(font: SfntFont): bool =
  ## Whether loca gives the glyphs together more bytes than the file has. `subset` then stops
  ## reading at some glyph, and which one it is depends on the letters that a document uses.
  let tables = font.glyphTables
  var claimed = 0
  var incomplete = false
  try:
    for glyph in 0 ..< font.glyphCount:
      claimed += glyphBytes(font.data, tables, glyph, incomplete).len
  except PdfSyntaxError:
    discard # Behind the end of loca no glyph has bytes.
  result = claimed > font.data.len

func soundGlyphs(font: SfntFont): seq[bool] =
  ## Reads every glyph and tells which are sound. Raises what `subset` raises for a font that
  ## no subset can be made of.
  let all = toSeq(0'u16 .. uint16(font.glyphCount - 1))
  var damaged: seq[uint16] = @[]
  discard font.subset(all, damaged)
  if font.hasOverlaidGlyphs:
    raise syntaxError(0, "font whose glyphs lie over one another")
  result = newSeqWith(font.glyphCount, true)
  for glyph in damaged:
    result[glyph] = false

func hasUnicodeTable(font: SfntFont): bool =
  ## Whether the font has a Unicode character table, whatever letters it lists.
  result = font.hasCmap(3, 1) or font.hasCmap(3, 10)
  if not result:
    for encoding in [0, 1, 2, 3, 4, 6]:
      if font.hasCmap(0, encoding):
        result = true

func everyWidth(font: SfntFont): bool =
  ## Whether hmtx holds a width for every glyph hhea counts. The last bearing may be absent.
  let claimed = u16At(font.data, font.tableRange("hhea"), 34)
  # With none counted, every letter of a text written here would stand on the one before.
  result = claimed > 0 and (font.presentPart("hmtx").table.len + 2) div 4 >= claimed

func setGlyph(face: var FaceData, r: Rune, glyph: int) =
  let page = int(r) div BlockSize
  if face.blocks[page] == 0:
    face.blocks[page] = uint16(face.glyphs.len div BlockSize)
    face.glyphs.setLen(face.glyphs.len + BlockSize)
  face.glyphs[int(face.blocks[page]) * BlockSize + int(r) mod BlockSize] = uint16(glyph)

func glyphOf(face: FaceData, r: Rune): int {.inline.} =
  ## The glyph that writes a character, 0 when it cannot be written.
  let blockStart = int(face.blocks[int(r) div BlockSize]) * BlockSize
  result = int(face.glyphs[blockStart + int(r) mod BlockSize])

iterator written(face: FaceData): tuple[r: Rune, glyph: int] =
  ## Yields the characters that can be written, in ascending order, with their glyphs.
  for page, number in face.blocks:
    if number != 0:
      for code in page * BlockSize ..< (page + 1) * BlockSize:
        let glyph = face.glyphOf(Rune(code))
        if glyph != 0:
          yield (Rune(code), glyph)

func rankCharacters(face: var FaceData, glyphCount: int) =
  ## Fills `byGlyph` by counting, since a font may give one glyph a million characters.
  face.starts = newSeq[int32](glyphCount + 1)
  for (_, glyph) in face.written:
    inc face.starts[glyph + 1]
  for glyph in 1 .. glyphCount:
    face.starts[glyph] += face.starts[glyph - 1]
  face.byGlyph = newSeq[Rune](face.starts[glyphCount])
  var next = face.starts
  for (r, glyph) in face.written:
    face.byGlyph[next[glyph]] = r
    inc next[glyph]

func rankOf(face: FaceData, r: Rune, glyph: int): int32 {.inline.} =
  ## The rank of a character among those that its glyph writes, 0 for the lowest.
  let first = face.starts[glyph]
  if face.byGlyph[first] == r:
    result = 0 # Nearly every letter of a text. The search alone made drawing 12% slower.
  else:
    let last = face.starts[glyph + 1] - 1
    result = int32(
      face.byGlyph.toOpenArray(first, last).lowerBound(
        r,
        func (a, b: Rune): int =
          cmp(int(a), int(b)),
      )
    )

proc readFace(data: sink string, index: int): FaceData =
  ## Does all that can fail, before there is a handle.
  var font = parseSfnt(data, MaxGlyphs, index)
  if not font.everyWidth:
    raise syntaxError(0, "font without the widths of all its glyphs")
  let sound = font.soundGlyphs()
  result = FaceData(glyphs: newSeq[uint16](BlockSize))
  var writable, hasDamage = false
  for (r, glyph) in font.characters:
    if not sound[glyph]:
      hasDamage = true
    elif not (r.isControl or r.isIn(RightToLeft) or r.isIn(Joining)):
      writable = true
      result.setGlyph(r, glyph)
  # A Unicode table is kept whatever it lists. Letters this build does not write are refused
  # by name when the text is measured. Only a font with no such table is refused here.
  if not writable and (hasDamage or "cmap" in font.damagedTables):
    raise syntaxError(0, "font without a sound character")
  elif not writable and not font.hasUnicodeTable:
    raise unsupported("a font without a Unicode table of characters to write")
  result.rankCharacters(sound.len)
  result.font = move(font)

proc newFontFace*(data: sink string, index: Natural = 0): FontFace =
  ## Reads a TrueType font file and keeps its bytes. `index` picks a font of a collection.
  ## For the bundled fonts, use `liberationFace` of `nimPDFio/liberation`.
  ##
  ## Every glyph is looked at here, so that the font itself cannot fail later. A character
  ## whose glyph is damaged counts as one that the font lacks: ask `firstUnencodable`.
  ## Reading the same bytes twice gives two fonts, each with bytes of its own. Whether the
  ## font may be embedded is not judged: see `embedding`.
  ##
  ## Raises `PdfSyntaxError` for a damaged file and when a glyph lacks a width, as all do
  ## when hhea counts none. A left side
  ## bearing that hmtx does not hold does not refuse the font: the outline moves nothing.
  ## `PdfUnsupportedError` is raised for CFF outlines, a WOFF file and a font without a
  ## Unicode table, as symbol fonts are. A table of only letters this build does not write
  ## is kept; `textWidth` refuses them by the script's name.
  var face = readFace(data, index)
  result = FontFace(shared: cast[ptr SharedFace](allocShared0(sizeof(SharedFace))))
  result.shared.face = move(face)

func data(font: FontFace): ptr FaceData {.inline.} =
  # A pointer, since a `let` would copy the font out of a borrowed one.
  if font.shared == nil:
    raise newException(PdfValueError, "FontFace without a font")
  result = addr font.shared.face

func parsed*(font: FontFace): lent SfntFont =
  ## The font file with its tables. A character of a damaged glyph is still in its
  ## character table, while `glyphs` refuses it.
  font.data.font

func characterOf*(font: FontFace, glyph: Natural, rank: Natural = 0): Rune =
  ## The character of this rank among those that `glyphs` gives this glyph for, the lowest
  ## for 0. U+0000 when there is none. Raises `IndexDefect` for a glyph the font lacks.
  let face = font.data
  let count = face.starts[glyph + 1] - face.starts[glyph]
  if rank < count:
    result = face.byGlyph[face.starts[glyph] + rank]
  else:
    result = Rune(0)

func name*(font: FontFace): string =
  ## The font's PostScript name, such as `DejaVuSans-Bold`, empty when the file has none.
  font.data.font.postScriptName

func embedding*(font: FontFace): EmbeddingRights =
  ## What the font file says about being embedded in documents. Nothing in the library acts on
  ## it: whether the font may be embedded is the caller's to decide.
  let font = addr font.data.font
  let bits = if font.os2.isSome: font.os2.get.embedding else: 0
  result = EmbeddingRights(
    wholeFontOnly: (bits and 0x100) != 0, bitmapsOnly: (bits and 0x200) != 0
  )
  # Old fonts set several of the first bits. The one that allows most counts.
  if (bits and 8) != 0:
    result.level = elEditable
  elif (bits and 4) != 0:
    result.level = elPreviewPrint
  elif (bits and 2) != 0:
    result.level = elRestricted
  elif font.os2.isSome and "OS/2" notin font.damagedTables:
    result.level = elInstallable

func points(font: ptr FaceData, units: int, size: float64): float64 =
  checkSize(size)
  result = float64(units) * size / float64(font.font.unitsPerEm)

func ascent*(font: FontFace, size: float64): float64 =
  ## How far the font reaches above the baseline, in points at the given size.
  ## Raises `PdfValueError` for a size outside 0.000001 to 1e12 points.
  font.data.points(font.data.font.ascent, size)

func descent*(font: FontFace, size: float64): float64 =
  ## How far the font reaches below the baseline, in points: a negative number.
  ## Raises as `ascent` does.
  font.data.points(font.data.font.descent, size)

func lineGap*(font: FontFace, size: float64): float64 =
  ## The room in points that the font wants between the descent of one line and the ascent of
  ## the next, often 0. Raises as `ascent` does.
  font.data.points(font.data.font.lineGap, size)

iterator characters(s: string): tuple[pos: int, r: Rune] =
  ## Yields each character of UTF-8 text and where it starts.
  let bad = validateUtf8(s)
  if bad >= 0:
    raise newException(PdfValueError, "invalid UTF-8 at byte " & $bad)
  var i = 0
  while i < s.len:
    let start = i
    var r: Rune
    fastRuneAt(s, i, r)
    # validateUtf8 checks byte structure but permits non-shortest forms and non-scalars.
    if i - start != r.size or int(r) in 0xD800 .. 0xDFFF or int(r) > LastCharacter:
      raise newException(PdfValueError, "invalid UTF-8 at byte " & $start)
    yield (start, r)

func firstUnencodable*(font: FontFace, s: string): int =
  ## Returns the UTF-8 byte index of the first character that `textWidth` refuses, or -1 if it
  ## takes them all. Invalid UTF-8 raises `PdfValueError`.
  let face = font.data
  result = -1
  for (pos, r) in characters(s):
    if result == -1 and face[].glyphOf(r) == 0:
      result = pos

func refuse(face: ptr FaceData, r: Rune) {.noinline, noreturn.} =
  ## Raises the error for a character that cannot be written.
  let hex = toHex(int(r)).strip(leading = true, trailing = false, chars = {'0'})
  let character = "U+" & hex.align(4, '0')
  var feature = ""
  if r.isIn(RightToLeft):
    feature = "text from right to left"
  elif r.isIn(Joining):
    feature = "text whose letters join or change places"
  if feature.len > 0:
    raise (ref PdfUnsupportedError)(
      msg: "unsupported " & feature & ": " & character, feature: feature
    )
  else:
    let message =
      "font " & escape(face.font.postScriptName) & " cannot encode " & character &
      ". Use a TrueType font that covers it."
    raise (ref PdfEncodingError)(msg: message, rune: r)

func writableGlyph(face: ptr FaceData, r: Rune): int {.inline.} =
  ## The glyph that writes a character. Raises for one that cannot be written.
  result = face[].glyphOf(r)
  if result == 0:
    face.refuse(r)

iterator glyphs*(font: FontFace, s: string): int =
  ## Yields the glyph of each character. Raises as `textWidth` does for text.
  let face = font.data
  for (_, r) in characters(s):
    yield face.writableGlyph(r)

iterator rankedGlyphs*(font: FontFace, s: string): tuple[glyph: int, rank: int32] =
  ## Yields the glyph of each character and the rank of the character among those that the
  ## glyph writes: `characterOf` leads back from the two. Raises as `glyphs` does.
  let face = font.data
  for (_, r) in characters(s):
    let glyph = face.writableGlyph(r)
    yield (glyph, face[].rankOf(r, glyph))

func textWidth*(font: FontFace, size: float64, s: string): float64 =
  ## Returns the advance in points for UTF-8 text at the given point size: the widths that the
  ## font file has for the letters, added up. Each letter stands for itself, from left to
  ## right: there is no kerning, and there are no ligatures. Marks of Thai, Lao, Tai Viet and
  ## New Tai Lue, and U+200D, may sit poorly.
  ##
  ## Raises `PdfEncodingError` for a character that the font lacks and for a control character
  ## such as a line end, including U+2028 and U+2029, `PdfUnsupportedError` for one of a script
  ## that runs from right to left or whose letters join or change places, and `PdfValueError`
  ## for invalid UTF-8 or a size outside 0.000001 to 1e12 points.
  let face = font.data
  var units = 0
  for glyph in font.glyphs(s):
    units += face.font.advanceWidth(glyph)
  result = face.points(units, size)
