## What the bytes of a shown text mean: the text, the width, the glyph and the shape of
## each code.
##
## `loadFont` reads a font dictionary once. Cut a string into codes with `nextCode`, then
## ask `text`, `width`, `glyph` and `outline` about each. A damaged part of a font leaves
## the others in use, and `missing` names it.

import std/options
import ../[limits, objects, reader]
import ../fonts/cmap
import ./[compositefont, fontparts, fontprogram, simplefont]

export
  CmapCode, CodeGlyph, CodeText, FontKind, FontPart, GlyphOutline, GlyphStatus,
  TextSource, VerticalMetrics

type PdfFont* {.acyclic.} = ref object
  ## A font. It does not change once loaded, but it and its copies stay on the thread that
  ## loaded it, as their count is not atomic. The font type that threads may share is
  ## `FontFace`, a font file read for writing.
  kind: FontKind
  name: string
  embedded: bool
  missing: set[FontPart]
  flags: int
  fontWeight: float64
  case composite: bool
  of false:
    codes: SimpleCodes
    program: FontProgram
  of true: parts: CompositeFont

func kind*(font: PdfFont): FontKind {.inline.} =
  ## The /Subtype of the font, or of its descendant when the font is composite.
  font.kind

func name*(font: PdfFont): lent string {.inline.} =
  ## The /BaseFont as written, with the mark of a subset such as `ABCDEF+`, else the
  ## descriptor's /FontName for a simple font. Empty when the file gives none, which is
  ## usual for a Type 3 font.
  font.name

func embedded*(font: PdfFont): bool {.inline.} =
  ## Whether the file holds the shapes of the font, in any form.
  font.embedded

func missing*(font: PdfFont): set[FontPart] {.inline.} =
  ## The parts that the file should have and lacks, that are damaged, or that are not read
  ## here. Of a damaged part, what could be read is used. With `name`, this is what to tell
  ## a user. The faults of the streams and objects behind it are in the reader's `notes`.
  font.missing

func flags*(font: PdfFont): int {.inline.} =
  ## The /Flags of the descriptor, 0 when it gives no whole number from 0 to 2^31 - 1.
  font.flags

func fontWeight*(font: PdfFont): float64 {.inline.} =
  ## The /FontWeight of the descriptor, 0 when it gives no number. 400 is regular, 700
  ## bold.
  font.fontWeight

func vertical*(font: PdfFont): bool {.inline.} =
  ## Whether the font writes in columns: then `verticalMetrics` places a code, not `width`.
  font.composite and font.parts.vertical

# Loading

proc kindOf(
    r: var PdfReader,
    state: var Loading,
    dict: PdfDict,
    kinds: Slice[FontKind],
    likely: FontKind,
): FontKind =
  ## The /Subtype when it is one of `kinds`, else `likely`, which is noted.
  let subtype = r.entry(state, dict, "Subtype").name
  result = likely
  var known = false
  for kind in kinds:
    if $kind == subtype:
      result = kind
      known = true
  if not known:
    state.missing.incl fpSubtype

proc isComposite(r: var PdfReader, state: var Loading, dict: PdfDict): bool =
  let subtype = r.entry(state, dict, "Subtype").name
  result = subtype == "Type0"
  if not result and "DescendantFonts" in dict:
    result = true
    for kind in ftType1 .. ftType3:
      result = result and $kind != subtype

proc descendantOf(r: var PdfReader, state: var Loading, dict: PdfDict): PdfDict =
  ## The one font below a composite font, empty when there is none.
  var value = r.entry(state, dict, "DescendantFonts")
  if value.kind == pkArray and value.arrayVal.len > 0:
    value = r.find(state, value.arrayVal[0]).value
  if value.kind == pkDict: # also without the array around it
    result = value.dictVal

proc readStyle(
    r: var PdfReader, state: var Loading, descriptor: PdfDict, font: PdfFont
) =
  ## Keeps what the descriptor says of the look of the font. What cannot be read says
  ## nothing, and is no fault of the font.
  font.flags = max(0, r.entry(state, descriptor, "Flags").count(high(int32)))
  font.fontWeight = r.entry(state, descriptor, "FontWeight").number.get(0)

proc simpleFont(r: var PdfReader, state: var Loading, dict: PdfDict): PdfFont =
  let descriptor = r.dictAt(state, dict, "FontDescriptor")
  let likely =
    if "CharProcs" in dict:
      ftType3
    elif "FontFile2" in descriptor:
      ftTrueType
    else:
      ftType1
  let kind = r.kindOf(state, dict, ftType1 .. ftType3, likely)
  var name = r.entry(state, dict, "BaseFont").name
  if name.len == 0:
    name = r.entry(state, descriptor, "FontName").name
  let simple = r.loadSimple(state, kind, name, dict, descriptor)
  result = PdfFont(
    kind: kind,
    name: name,
    embedded: simple.program.status != gsNotEmbedded,
    composite: false,
    codes: simple.codes,
    program: simple.program,
  )
  r.readStyle(state, descriptor, result)

proc compositeFont(r: var PdfReader, state: var Loading, dict: PdfDict): PdfFont =
  let descendant = r.descendantOf(state, dict)
  if descendant.len == 0:
    state.missing.incl fpWidths
  let descriptor = r.dictAt(state, descendant, "FontDescriptor")
  let likely =
    if "FontFile" in descriptor or "FontFile3" in descriptor: ftCidType0 else: ftCidType2
  let kind = r.kindOf(state, descendant, ftCidType0 .. ftCidType2, likely)
  if r.entry(state, dict, "Subtype").name != "Type0":
    state.missing.incl fpSubtype
  var name = r.entry(state, dict, "BaseFont").name
  if name.len == 0:
    name = r.entry(state, descendant, "BaseFont").name
  let parts = r.loadComposite(state, dict, descendant, descriptor)
  result = PdfFont(
    kind: kind, name: name, embedded: parts.embedded, composite: true, parts: parts
  )
  r.readStyle(state, descriptor, result)

const ValuesPerFont = 1024 ## What one font takes before the entries of its lists.

proc loadFont*(
    r: var PdfReader, value: sink PdfObject, bytesLeft: var int, valuesLeft: var int
): PdfFont =
  ## Loads a font like the other `loadFont`, for a caller that loads many. `bytesLeft` is
  ## what the streams of all of them together may still unpack to, and `valuesLeft` what
  ## of `maxResourceValues` is left for them. Each font takes 1,024 first, then one for
  ## each entry of its lists and each glyph in its table of characters, and all that an
  ## object holds each time the font reads it through a reference. Both go down by what
  ## this font uses, also when an error is raised. `PdfLimitError` names the limit that
  ## does not suffice.
  let found = r.lookUp(value).value
  if found.kind != pkDict:
    raise
      newException(PdfValueError, "expected a font dictionary, found " & $found.kind)
  if valuesLeft < ValuesPerFont:
    raise limitError("maxResourceValues")
  valuesLeft -= ValuesPerFont
  var state = Loading(
    entriesLeft: r.limits.maxFontEntries, bytesLeft: bytesLeft, valuesLeft: valuesLeft
  )
  try:
    result =
      if r.isComposite(state, found.dictVal):
        r.compositeFont(state, found.dictVal)
      else:
        r.simpleFont(state, found.dictVal)
  finally:
    bytesLeft = state.bytesLeft
    valuesLeft = state.valuesLeft
  result.missing = state.missing

proc loadFont*(r: var PdfReader, value: sink PdfObject): PdfFont =
  ## Loads the font that `value` is or refers to, as found under /Font in a page's
  ## resources. Load a font once and keep it: this reads its whole font program, and the
  ## font holds the bytes of the program from then on. A font loaded on its own may use the
  ## whole of `maxDecodedStreamBytes` and `maxResourceValues`, not what a page has left.
  ##
  ## Raises `PdfValueError` when there is no dictionary, and `PdfLimitError` when a part
  ## exceeds a limit, or all its streams together `maxDecodedStreamBytes`. A composite
  ## font whose codes cannot be told apart raises too:
  ## `PdfUnsupportedError` for an encoding by a predefined character map other than
  ## Identity-H and Identity-V, whose name is the `feature`, and `PdfSyntaxError` for one
  ## that is absent or cannot be read.
  var
    bytesLeft = r.limits.maxDecodedStreamBytes
    valuesLeft = r.limits.maxResourceValues
  result = r.loadFont(value, bytesLeft, valuesLeft)

# Asking about a code

func isByte(code: CmapCode): bool {.inline.} =
  code.size == 1 and code.value <= 255

func nextCode*(font: PdfFont, text: openArray[byte], pos: int): CmapCode =
  ## The code at `pos` of a shown string; the next one starts at `pos + result.size`. The
  ## size is 0 past the end of the string and at least 1 before it. Bytes that a composite
  ## font has no code for give one that is not `valid`.
  if font.composite:
    result = font.parts.nextCode(text, pos)
  elif pos in 0 ..< text.len:
    result = CmapCode(value: uint32(text[pos]), size: 1, valid: true)

func text*(font: PdfFont, code: CmapCode): CodeText =
  ## The Unicode text of a code, and where it comes from: /ToUnicode, else an encoding that
  ## the file names or an embedded Type 1 or CFF program has, else a guess from the font's
  ## kind or from its program.
  if font.composite:
    result = font.parts.text(code)
  elif code.isByte:
    result = font.codes[byte(code.value)].text

func width*(font: PdfFont, code: CmapCode): float64 =
  ## How far a code moves along a horizontal line, as a part of the font size: 0.5 is half
  ## an em. From /Widths, or /MissingWidth when a code is outside it; standard metrics
  ## when /Widths is no array. A Type 3 font's /Widths count in its /FontMatrix. Never
  ## from the font program.
  if font.composite:
    result = font.parts.width(code)
  elif code.isByte:
    result = font.codes[byte(code.value)].width

func verticalMetrics*(font: PdfFont, code: CmapCode): VerticalMetrics =
  ## How a code of a composite font is set in a column. All zero for any other font.
  if font.composite:
    result = font.parts.verticalMetrics(code)

func glyph*(font: PdfFont, code: CmapCode): CodeGlyph =
  ## The glyph of a code in the embedded program, or why there is none.
  ##
  ## In a composite font the code leads to a CID. A CFF program that is keyed by CID says
  ## which glyph that is, and lacks the others. In any other program the CID is the number of
  ## the glyph, unless /CIDToGIDMap gives another one. That map counts for a TrueType program
  ## and for a CFF program in an OpenType file, not for a Type 1 or a bare CFF program.
  ##
  ## In a Type 1 or CFF program of a simple font the name that the font's encoding has for
  ## the code leads to the glyph. A name that the program lacks leads to a glyph whose name
  ## means the same character, as `increment` for `Delta`. Last comes the glyph that the
  ## program's own encoding has for the code.
  if font.composite:
    result = font.parts.glyph(code)
  elif code.isByte:
    result = font.codes[byte(code.value)].glyph

func outline*(font: PdfFont, code: CmapCode): Option[GlyphOutline] =
  ## The shape that a viewer draws for a code, in em, from the embedded program. It is worked
  ## out anew by each call: keep what is drawn more than once.
  ##
  ## Its `advance` is that of the program, also where `width`, by which text is set, differs.
  ##
  ## A code without a glyph shows glyph 0, the font's sign for a missing letter, often a
  ## box or an empty path; `glyph` tells the two apart. A space has a shape too, with an empty
  ## path. A damaged glyph gives what could be read, marked `incomplete`.
  ##
  ## None when the file holds no program, or one that is damaged or of a kind not read here:
  ## the status of `glyph` says which. None too when a composite font asks for a glyph that
  ## its program does not have, and for a code that is no single byte in a simple font.
  if font.composite:
    result = font.parts.outline(code)
  elif code.isByte:
    result = font.program.outline(font.codes[byte(code.value)].glyph.number)
