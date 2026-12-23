## Checks that every glyph name gives valid UTF-8, and that empty text is marked unknown.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, unicode]
import nimPDFio/fonts/glyphnames

func glyphNameSeeds*(): seq[string] =
  ## Names that reach each rule of the parser, and the edges of its refusals.
  @[
    "", "Lcommaaccent_uni20AC0308_u1040C.alternate", "a1_A", "_A__missing_B_",
    "dalethatafpatah", "uni0000D7FFE000FFFF", "uniD800DC00", "uDFFF", "u10FFFF",
    "u110000", "uFFFFFF", "\xFF\xC3_\x80",
  ]

func isScalarText(text: string): bool =
  ## `validateUtf8` alone accepts surrogates and codes above U+10FFFF.
  result = validateUtf8(text) == -1
  if result:
    for rune in text.runes:
      if int(rune) notin 0 .. 0xD7FF and int(rune) notin 0xE000 .. 0x10FFFF:
        return false

proc checkGlyphName*(data: openArray[byte]) {.raises: [].} =
  ## Any bytes give valid UTF-8, and no text only together with `unknown`.
  var name = newStringOfCap(data.len)
  for b in data:
    name.add char(b)
  for zapf in [false, true]:
    let glyph = glyphText(name, zapf)
    doAssert isScalarText(glyph.text), "invalid UTF-8 from a glyph name"
    doAssert glyph.unknown or glyph.text.len > 0, "lost a glyph name unnoticed"

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in glyphNameSeeds():
      writeFile(corpus / ("glyphname-" & $i), seed)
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
        checkGlyphName([])
      else:
        checkGlyphName(data.toOpenArray(0, size - 1))
      result = 0
