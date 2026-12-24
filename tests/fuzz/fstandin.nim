## Hands over a changed font to stand in for another, and asks it for any text at any width.
##
## Build and run it with `nim fuzz fstandin`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[assertions, options, unicode]
import nimPDFio/[geometry, limits, objects]
import nimPDFio/fonts/sfnt
import nimPDFio/text/standin
from ./ffontsfnt import faceSeeds, fontFile, glyphFontTables, charTable, simpleGlyph

const
  WidthSize = sizeof(float64)
  MaxAsked = 40 ## Characters of one font that are asked for, besides the input's text.

func fuzzInput*(width: float64, text, program: string): string =
  ## Lays out what the target reads: the width, the length of the text in a byte, the text and
  ## the font.
  doAssert text.len <= 255
  result = newString(WidthSize)
  copyMem(addr result[0], addr width, WidthSize)
  result.add char(text.len)
  result.add text
  result.add program

func standInSeeds*(): seq[string] =
  let blank = fontFile(
    glyphFontTables(
      ["", "", simpleGlyph(@[(-90, 0, true), (900, 0, true), (0, 9, true)])]
    ) & (tag: "cmap", bytes: charTable([(0x20, 1), (0x41, 2)]))
  )
  for program in faceSeeds() & blank:
    for (width, text) in {300.0: "A", 0.0: " ", 1e9: "ab", -1.0: "\u{1F600}", NaN: ""}:
      result.add fuzzInput(width, text, program)

func checkShape(face: StandIn, text: string, width: float64) =
  ## The shape at a width must be the font's own, with nothing but x made smaller.
  let own = face.outline(text, width, vertical = true)
  let shown = face.outline(text, width)
  doAssert own.isSome == shown.isSome, "the width decides whether there is a letter"
  if shown.isSome:
    let (own, shown) = (own.get, shown.get)
    doAssert shown.path.verbs == own.path.verbs
    doAssert shown.incomplete == own.incomplete
    doAssert shown.advance >= 0 and shown.advance <= own.advance
    if width > 0:
      doAssert shown.advance <= float32(width / 1000), "wider than asked"
    else:
      doAssert shown == own, "narrowed to no width"
    doAssert shown.path.points.len == own.path.points.len
    for i, p in shown.path.points:
      let before = own.path.points[i]
      doAssert p.isFinite, "a point is not finite"
      doAssert p.y == before.y and abs(p.x) <= abs(before.x), "a point moved outward"

proc checkStandIn*(input: string) {.raises: [].} =
  ## Only a PDF error may refuse the font. One that was read answers every question.
  if input.len > WidthSize:
    var width: float64
    copyMem(addr width, addr input[0], WidthSize)
    let start = WidthSize + 1
    let past = min(input.len, start + ord(input[WidthSize]))
    let text = input[start ..< past]
    let program = input[past .. ^1]
    var face = StandIn()
    var isRead = false
    try:
      face = initStandIn(program, {fsBold})
      isRead = true
    except PdfError:
      discard
    try:
      face.checkShape(text, width)
      if isRead:
        var asked = 0
        for (r, _) in parseSfnt(program, 0xFFFF).characters:
          if asked == MaxAsked:
            break
          inc asked
          face.checkShape($r, width)
    except PdfError as error:
      doAssert false, "a font that was read refused a question: " & error.msg

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in standInSeeds():
      writeFile(corpus / ("standin-" & $i), seed)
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
      checkStandIn(input)
      result = 0
