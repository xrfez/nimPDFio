## Checks the outlines of Type 1 glyphs whose programs and subroutines are the input.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, strutils]
import nimPDFio/[geometry, objects]
import nimPDFio/fonts/[charstring1, type1]
import ./ffonttype1

const
  MaxGlyphs = 300 ## Keeps one input fast.
  Operators* = { # Each operator's name in the format, and its bytes.
    "hstem": "\x01",
    "vstem": "\x03",
    "vmoveto": "\x04",
    "rlineto": "\x05",
    "hlineto": "\x06",
    "vlineto": "\x07",
    "rrcurveto": "\x08",
    "closepath": "\x09",
    "callsubr": "\x0A",
    "return": "\x0B",
    "hsbw": "\x0D",
    "endchar": "\x0E",
    "rmoveto": "\x15",
    "hmoveto": "\x16",
    "vhcurveto": "\x1E",
    "hvcurveto": "\x1F",
    "dotsection": "\x0C\x00",
    "vstem3": "\x0C\x01",
    "hstem3": "\x0C\x02",
    "seac": "\x0C\x06",
    "sbw": "\x0C\x07",
    "div": "\x0C\x0C",
    "callothersubr": "\x0C\x10",
    "pop": "\x0C\x11",
    "setcurrentpoint": "\x0C\x21",
  }

func numberBytes(value: int): string =
  if value in -107 .. 107:
    result = $char(value + 139)
  elif value in 108 .. 1131:
    result = char((value - 108) div 256 + 247) & $char((value - 108) mod 256)
  elif value in -1131 .. -108:
    result = char((-value - 108) div 256 + 251) & $char((-value - 108) mod 256)
  else:
    result = "\xFF"
    for shift in [24, 16, 8, 0]:
      result.add char(value shr shift and 0xFF)

func charstring1*(text: string): string =
  ## Builds a program from the names of operators, numbers, and bytes written as xFF.
  for word in text.splitWhitespace:
    var bytes = ""
    for (name, code) in Operators:
      if name == word:
        bytes = code
    if bytes.len > 0:
      result.add bytes
    elif word[0] == 'x':
      result.add parseHexStr(word[1 .. ^1])
    else:
      result.add numberBytes(parseInt(word))

func programFont*(
    glyphs: openArray[tuple[name, program: string]],
    subrs: openArray[string] = [],
    leadBytes = 4,
): Type1Parts =
  ## Builds a font from programs. Subroutines have their places in the list as numbers.
  result = smallFont()
  result.leadBytes = leadBytes
  result.privateStart.add "/lenIV " & $leadBytes & " def\n"
  result.charstringsHead = "2 index /CharStrings " & $glyphs.len & " dict dup begin\n"
  result.glyphs = @glyphs
  result.subrsHead = "/Subrs " & $subrs.len & " array\n"
  result.subrs = @[]
  for i, subr in subrs:
    result.subrs.add (i, subr)

func packed(programs: openArray[string]): string =
  ## Builds an input: a zero, then each program after its length.
  result = "\0"
  for program in programs:
    result.add char(program.len)
    result.add program

func charstring1Seeds*(): seq[string] =
  ## Builds a corpus with every operator. The order is that of `fontOf`.
  const Subrs = [
    "3 0 callothersubr pop pop setcurrentpoint return", "0 1 callothersubr return",
    "0 2 callothersubr return", "return", "1 3 callothersubr pop callsubr return",
    "7 hlineto 3 4 rmoveto 4 callsubr",
  ]
  const Glyphs = [
    "10 500 hsbw 1 2 hstem 3 4 vstem 1 2 3 4 5 6 hstem3 1 2 3 4 5 6 vstem3 dotsection " &
      "20 30 rmoveto 40 hlineto 50 vlineto 1 2 rlineto closepath 3 4 callsubr endchar",
    "10 20 500 600 sbw 5 hmoveto 1 2 3 4 5 6 rrcurveto 1 2 3 4 hvcurveto " &
      "1 2 3 4 vhcurveto closepath 6 vmoveto 1000 10 div hlineto 5 callsubr endchar",
    "10 500 hsbw 5 5 rmoveto 1 callsubr 5 5 rmoveto 2 callsubr 10 0 rmoveto 2 callsubr " &
      "10 5 rmoveto 2 callsubr 10 0 rmoveto 2 callsubr 10 0 rmoveto 2 callsubr " &
      "10 -5 rmoveto 2 callsubr 10 -5 rmoveto 2 callsubr 50 65 0 0 callsubr endchar",
    "10 500 hsbw 7 50 60 66 193 seac",
    "10 500 hsbw 1 2 3 3 99 callothersubr pop pop pop rlineto 9 1 12 callothersubr " &
      "100000 1000 div hlineto endchar",
  ]
  for i in 0 .. Glyphs.high:
    var programs: seq[string] = @[]
    for k in 0 .. 2:
      programs.add charstring1(Glyphs[(i + k) mod Glyphs.len])
    for text in Subrs:
      programs.add charstring1(text)
    result.add packed(programs)
  for font in type1Seeds():
    result.add "\1" & font

func fontOf(input: string): string =
  ## Builds the font for an input. A first byte above 0 stands before a whole font.
  if input.len > 0 and input[0] > '\0':
    result = input[1 .. ^1]
  else:
    var programs: array[9, string]
    var pos = 1
    for program in programs.mitems:
      if pos < input.len:
        let past = min(pos + 1 + ord(input[pos]), input.len)
        program = input[pos + 1 ..< past]
        pos = past
    # The first glyph must hold a program for the font to be read at all. A, the letter B
    # and the grave accent can be parts of one another.
    let glyphs =
      {".notdef": "\x0E", "A": programs[0], "B": programs[1], "grave": programs[2]}
    result = type1Font(programFont(glyphs, programs.toOpenArray(3, 8), leadBytes = -1))

func checkOutline(font: Type1Font, glyph: int) {.raises: [].} =
  let shown = font.outline(glyph)
  doAssert abs(shown.advance) < Inf
  doAssert shown.path.points.len <= 65536
  for point in shown.path.points:
    doAssert point.isFinite
  # Every contour is a move, lines and curves, and a close.
  var count = 0
  var isOpen = false
  var drawn = 0
  for verb in shown.path.verbs:
    case verb
    of pvMove:
      doAssert not isOpen
      isOpen = true
      drawn = 0
      inc count
    of pvLine, pvCubic:
      doAssert isOpen
      inc drawn
      count += (if verb == pvLine: 1 else: 3)
    of pvClose:
      doAssert isOpen and drawn > 0
      isOpen = false
  doAssert not isOpen and count == shown.path.points.len
  doAssert font.outline(glyph) == shown, "not the same twice"

proc checkCharstrings1*(data: openArray[byte]) {.raises: [].} =
  ## Every glyph must give an outline that can be drawn.
  var input = newString(data.len)
  for i, b in data:
    input[i] = char(b)
  try:
    let font = parseType1(fontOf(input), MaxGlyphs)
    for glyph in 0 .. min(font.glyphCount, 8):
      font.checkOutline(glyph)
  except PdfError:
    discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in charstring1Seeds():
      writeFile(corpus / ("charstring1-" & $i), seed)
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
        checkCharstrings1([])
      else:
        checkCharstrings1(data.toOpenArray(0, size - 1))
      result = 0
