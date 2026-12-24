## Checks the outlines of CFF glyphs whose programs and subroutines are the input.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, strutils]
import nimPDFio/[geometry, objects]
import nimPDFio/fonts/[cff, charstring2]
import ./ffontcff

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
    "callsubr": "\x0A",
    "return": "\x0B",
    "endchar": "\x0E",
    "hstemhm": "\x12",
    "hintmask": "\x13",
    "cntrmask": "\x14",
    "rmoveto": "\x15",
    "hmoveto": "\x16",
    "vstemhm": "\x17",
    "rcurveline": "\x18",
    "rlinecurve": "\x19",
    "vvcurveto": "\x1A",
    "hhcurveto": "\x1B",
    "callgsubr": "\x1D",
    "vhcurveto": "\x1E",
    "hvcurveto": "\x1F",
    "dotsection": "\x0C\x00",
    "and": "\x0C\x03",
    "or": "\x0C\x04",
    "not": "\x0C\x05",
    "abs": "\x0C\x09",
    "add": "\x0C\x0A",
    "sub": "\x0C\x0B",
    "div": "\x0C\x0C",
    "neg": "\x0C\x0E",
    "eq": "\x0C\x0F",
    "drop": "\x0C\x12",
    "put": "\x0C\x14",
    "get": "\x0C\x15",
    "ifelse": "\x0C\x16",
    "random": "\x0C\x17",
    "mul": "\x0C\x18",
    "sqrt": "\x0C\x1A",
    "dup": "\x0C\x1B",
    "exch": "\x0C\x1C",
    "index": "\x0C\x1D",
    "roll": "\x0C\x1E",
    "hflex": "\x0C\x22",
    "flex": "\x0C\x23",
    "hflex1": "\x0C\x24",
    "flex1": "\x0C\x25",
  }

func charstring*(text: string): string =
  ## Builds a program from the names of operators, numbers, and bytes written as xFF. A number
  ## with a point takes the form with 16 bits after the point.
  for word in text.splitWhitespace:
    var bytes = ""
    for (name, code) in Operators:
      if name == word:
        bytes = code
    if bytes.len > 0:
      result.add bytes
    elif word[0] == 'x':
      result.add parseHexStr(word[1 .. ^1])
    elif '.' in word:
      result.add "\xFF" & bigEndian(int64(parseFloat(word) * 65536), 4)
    else:
      result.add number(parseInt(word))

func packed(isCid: bool, programs: openArray[string]): string =
  ## Builds an input: the kind of font, then each program after its length.
  result = $char(ord(isCid))
  for program in programs:
    result.add char(program.len)
    result.add program

func charstringSeeds*(): seq[string] =
  ## Builds a corpus with every operator. The order is that of `fontOf`.
  const Subrs = [
    "10 20 rlineto -106 callsubr return", "5 5 5 5 hvcurveto return",
    "-106 callgsubr return", "7 hlineto 3 4 rmoveto return",
  ]
  const Glyphs = [
    "20 10 30 hstemhm 5 5 5 5 hintmask xC0 10 hmoveto 10 20 30 40 50 60 rrcurveto " &
      "-107 callsubr -107 callgsubr endchar",
    "10 20 vstem 5 vmoveto 1 2 3 4 5 6 7 8 rcurveline 1 2 3 4 5 6 7 8 rlinecurve " &
      "1 2 3 4 5 vvcurveto 1 2 3 4 5 hhcurveto 1 2 3 4 5 vhcurveto 9 vlineto " &
      "10 20 65 66 endchar",
    "1 2 vstemhm cntrmask x80 1 2 rmoveto 1 2 3 4 5 6 7 hflex " &
      "1 2 3 4 5 6 7 8 9 10 11 12 50 flex 1 2 3 4 5 6 7 8 9 hflex1 " &
      "1 2 3 4 5 6 7 8 9 10 11 flex1 endchar",
    "0 hmoveto 1 2 and 3 or not abs 4 add 5 sub 2.5 div neg 0 eq 6 7 drop 3 put 3 get " &
      "1 2 ifelse random 2 mul sqrt dup exch 1 index 3 1 roll rlineto dotsection endchar",
  ]
  for isCid in [false, true]:
    for i in 0 .. Glyphs.high:
      var programs: seq[string] = @[]
      for text in [Glyphs[i], Glyphs[(i + 1) mod Glyphs.len]]:
        programs.add charstring(text)
      for text in Subrs:
        programs.add charstring(text)
      result.add packed(isCid, programs)
  for font in cffSeeds():
    result.add "\2" & font

func fontOf(input: string): string =
  ## Builds the font for an input. A first byte above 1 stands before a whole font.
  if input.len > 0 and input[0] > '\1':
    result = input[1 .. ^1]
  else:
    var programs: array[6, string]
    var pos = 1
    for program in programs.mitems:
      if pos < input.len:
        let past = min(pos + 1 + ord(input[pos]), input.len)
        program = input[pos + 1 ..< past]
        pos = past
    var parts = namedFont()
    if input.len > 0 and input[0] == '\1':
      parts = cidFont()
      for fontDict in parts.fontDicts.mitems:
        fontDict.private.subrs = @[programs[2], programs[3]]
    parts.private.subrs = @[programs[2], programs[3]]
    parts.globalSubrs = @[programs[4], programs[5]]
    # The first glyph must hold a program for the font to be read at all.
    parts.charstrings = @["\x0E", programs[0], programs[1], programs[0], programs[1]]
    result = cffFont(parts)

func checkOutline(font: CffFont, glyph: int) {.raises: [].} =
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

proc checkCharstrings*(data: openArray[byte]) {.raises: [].} =
  ## Every glyph must give an outline that can be drawn.
  var input = newString(data.len)
  for i, b in data:
    input[i] = char(b)
  try:
    let font = parseCff(fontOf(input), MaxGlyphs)
    for glyph in 0 .. min(font.glyphCount, 8):
      font.checkOutline(glyph)
  except PdfError:
    discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in charstringSeeds():
      writeFile(corpus / ("charstring-" & $i), seed)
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
        checkCharstrings([])
      else:
        checkCharstrings(data.toOpenArray(0, size - 1))
      result = 0
