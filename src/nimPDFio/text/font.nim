## What the bytes of a shown text mean: the text, the width and the glyph of each code.
##
## `loadFont` reads a font dictionary once. Cut a string into codes with `nextCode`, then
## ask `text`, `width` and `glyph` about each. A damaged part of a font leaves the others
## in use, and `missing` names it.

import ../[limits, objects, reader]
import ../fonts/cmap
import ./[fontparts, simplefont]

export CmapCode, CodeGlyph, CodeText, FontKind, FontPart, GlyphStatus, TextSource

type PdfFont* {.acyclic.} = ref object ## A font. It does not change once loaded.
  kind: FontKind
  name: string
  embedded: bool
  missing: set[FontPart]
  codes: SimpleCodes

func kind*(font: PdfFont): FontKind {.inline.} =
  font.kind

func name*(font: PdfFont): lent string {.inline.} =
  ## The /BaseFont as written, with the mark of a subset such as `ABCDEF+`. Empty when the
  ## file gives none, which is usual for a Type 3 font.
  font.name

func embedded*(font: PdfFont): bool {.inline.} =
  ## Whether the file holds the shapes of the font, in any form.
  font.embedded

func missing*(font: PdfFont): set[FontPart] {.inline.} =
  ## The parts that the file should have and lacks, that are damaged, or that are not read
  ## here. Of a damaged part, what could be read is used. With `name`, this is what to tell
  ## a user. The faults of the streams and objects behind it are in the reader's `notes`.
  font.missing

proc kindOf(r: var PdfReader, state: var Loading, dict, descriptor: PdfDict): FontKind =
  ## The /Subtype, or what the font most likely is without a known one.
  let subtype = r.entry(dict, "Subtype").name
  if subtype == "Type0" or "DescendantFonts" in dict:
    let error = newException(PdfUnsupportedError, "unsupported font feature: Type0")
    error.feature = "Type0"
    raise error
  result = if "FontFile2" in descriptor: ftTrueType else: ftType1
  if "CharProcs" in dict:
    result = ftType3
  var known = false
  for kind in FontKind:
    if $kind == subtype:
      result = kind
      known = true
  if not known:
    state.missing.incl fpSubtype

proc loadFont*(r: var PdfReader, value: sink PdfObject): PdfFont =
  ## Loads the font that `value` is or refers to, as found under /Font in a page's
  ## resources. Load a font once and keep it: this reads its whole font program.
  ##
  ## Raises `PdfValueError` when there is no dictionary, `PdfUnsupportedError` for a
  ## composite font, and `PdfLimitError` when a part exceeds a limit.
  let found = r.lookUp(value).value
  if found.kind != pkDict:
    raise
      newException(PdfValueError, "expected a font dictionary, found " & $found.kind)
  var state = Loading(entriesLeft: r.limits.maxFontEntries)
  let descriptor = r.dictAt(found.dictVal, "FontDescriptor")
  let kind = r.kindOf(state, found.dictVal, descriptor)
  var name = r.entry(found.dictVal, "BaseFont").name
  if name.len == 0:
    name = r.entry(descriptor, "FontName").name
  let simple = r.loadSimple(state, kind, name, found.dictVal, descriptor)
  result = PdfFont(
    kind: kind,
    name: name,
    embedded: simple.embedded,
    missing: state.missing,
    codes: simple.codes,
  )

func nextCode*(font: PdfFont, text: openArray[byte], pos: int): CmapCode =
  ## The code at `pos` of a shown string; the next one starts at `pos + result.size`. The
  ## size is 0 past the end of the string and at least 1 before it.
  if pos in 0 ..< text.len:
    result = CmapCode(value: uint32(text[pos]), size: 1, valid: true)

func isByte(code: CmapCode): bool {.inline.} =
  code.size == 1 and code.value <= 255

func text*(font: PdfFont, code: CmapCode): CodeText =
  ## The Unicode text of a code, and where it comes from: /ToUnicode, else the encoding by
  ## glyph names, else a guess from the font program.
  if code.isByte:
    result = font.codes[byte(code.value)].text

func width*(font: PdfFont, code: CmapCode): float64 =
  ## How far a code moves along the line of writing, as a part of the font size: 0.5 is
  ## half an em. From the font dictionary, never from the font program.
  if code.isByte:
    result = font.codes[byte(code.value)].width

func glyph*(font: PdfFont, code: CmapCode): CodeGlyph =
  ## The glyph of a code in the embedded TrueType program, or why there is none.
  if code.isByte:
    result = font.codes[byte(code.value)].glyph
