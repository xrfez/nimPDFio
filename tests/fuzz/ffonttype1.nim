## Checks Type 1 fonts: parsing one, then every question a caller can ask of the result.
##
## A change to an encrypted byte garbles all that follow it. So an input is tried twice: as it
## is, and with everything after the word eexec encrypted first.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, strutils]
import nimPDFio/objects
import nimPDFio/fonts/type1

type Type1Parts* = object ## What a font is built from.
  fontName*, matrix*, box*, encoding*: string ## Whole entries of the clear part.
  privateStart*: string ## Stands before the subroutines.
  subrsHead*, charstringsHead*: string
  subrs*: seq[tuple[index: int, program: string]]
  glyphs*: seq[tuple[name, program: string]]
  subrsEnd*, charstringsEnd*: string
  rd*, nd*, np*: string ## The words before and after a program.
  leadBytes*: int ## Before each program. Programs are not encrypted when it is negative.

const
  MaxGlyphs = 300 ## Keeps one input fast, and lets inputs reach the limit.
  Eexec* = "currentfile eexec\n"
  Trailer* = repeat(repeat('0', 64) & "\n", 8) & "cleartomark\n"

func encrypted*(clear: string, key: int): string =
  var key = key
  for c in clear:
    let cipher = ord(c) xor (key shr 8)
    result.add char(cipher)
    key = ((cipher + key) * 52845 + 22719) and 0xFFFF

func programBytes*(program: string, leadBytes = 4): string =
  ## Builds a program as it stands in a font.
  if leadBytes < 0:
    result = program
  else:
    var lead = ""
    for i in 1 .. leadBytes:
      lead.add char(i * 77 and 0xFF)
    result = encrypted(lead & program, 4330)

func smallFont*(): Type1Parts =
  ## Builds a font with the glyphs .notdef, A, B, C and D at their codes in the standard
  ## encoding. The program of a glyph is its name twice, that of .notdef is "--".
  Type1Parts(
    fontName: "/FontName /Ann def\n",
    matrix: "/FontMatrix [0.001 0 0 0.001 0 0] readonly def\n",
    box: "/FontBBox {-50 -200 1000 900.5} readonly def\n",
    encoding: "/Encoding StandardEncoding def\n",
    privateStart: "/OtherSubrs [{}{}{} {pop 3}] noaccess def\n/password 5839 def\n",
    subrsHead: "/Subrs 4 array\n",
    subrs: @[(0, "s0"), (1, "s1"), (2, "s2"), (3, "s3")],
    subrsEnd: "ND\n",
    charstringsHead: "2 index /CharStrings 5 dict dup begin\n",
    glyphs: @[(".notdef", "--"), ("A", "AA"), ("B", "BB"), ("C", "CC"), ("D", "DD")],
    charstringsEnd: "end\nend\nreadonly put\nmark currentfile closefile\n",
    rd: "RD",
    nd: "ND",
    np: "NP",
    leadBytes: 4,
  )

func clearText*(parts: Type1Parts): string =
  "%!PS-AdobeFont-1.0: Ann 1.0\n11 dict begin\n/FontInfo 1 dict dup begin\n" &
    "/Notice (Drawn by \\(Ann\\) (2026)) readonly def\nend readonly def\n" &
    parts.fontName & "/PaintType 0 def\n/FontType 1 def\n" & parts.matrix & parts.box &
    parts.encoding & "currentdict end\n" & Eexec

func subrsText*(parts: Type1Parts): string =
  result = parts.subrsHead
  for (index, program) in parts.subrs:
    let bytes = programBytes(program, parts.leadBytes)
    result.add "dup " & $index & " " & $bytes.len & " " & parts.rd & " " & bytes & " " &
      parts.np & "\n"
  result.add parts.subrsEnd

func charstringsText*(parts: Type1Parts): string =
  result = parts.charstringsHead
  for (name, program) in parts.glyphs:
    let bytes = programBytes(program, parts.leadBytes)
    result.add "/" & name & " " & $bytes.len & " " & parts.rd & " " & bytes & " " &
      parts.nd & "\n"
  result.add parts.charstringsEnd

func privateText*(parts: Type1Parts): string =
  "dup /Private 8 dict dup begin\n/RD {string currentfile exch readstring pop} def\n" &
    parts.privateStart & parts.subrsText & parts.charstringsText

func secondPart*(clear: string): string =
  encrypted("\xC3\x5A\x99\x01" & clear, 55665)

func type1Font*(parts: Type1Parts): string =
  parts.clearText & secondPart(parts.privateText) & Trailer

func hexLines*(bytes: string): string =
  for i, c in bytes:
    result.add toHex(ord(c), 2)
    if i mod 32 == 31:
      result.add '\n'

func segment*(kind: char, bytes: string, length: int): string =
  ## Builds a segment of a .pfb file that says it has `length` bytes.
  result = "\x80" & kind
  for i in 0 .. 3:
    result.add char(length shr (8 * i) and 0xFF)
  result.add bytes

func segment*(kind: char, bytes: string): string =
  segment(kind, bytes, bytes.len)

func type1Seeds*(): seq[string] =
  ## Builds a corpus with every form of the parts the parser reads. Some are not encrypted.
  let small = smallFont()
  var other = smallFont()
  other.encoding =
    "/Encoding 256 array\n0 1 255 {1 index exch /.notdef put} for\n" &
    "dup 65/B put dup 8#102 /A put\nreadonly def\n"
  other.privateStart = "/lenIV 0 def\n"
  other.leadBytes = 0
  var listed = smallFont()
  listed.encoding = "/Encoding[/A/B 3/C]def /Encoding ISOLatin1Encoding def\n"
  listed.matrix = "/FontMatrix{1e-3 0 .0 0.001 0 0}def\n"
  let clear = small.clearText
  let second = secondPart(small.privateText)
  result = @[
    type1Font(small),
    clear & hexLines(second),
    segment('\1', clear) & segment('\2', second) & segment('\1', Trailer) & "\x80\3",
    clear & small.privateText,
    other.clearText & other.privateText,
    listed.clearText & small.subrsText & listed.privateText & small.charstringsText,
  ]

proc checkFont(file: string) {.raises: [].} =
  try:
    let font = parseType1(file, MaxGlyphs)
    doAssert font.glyphCount in 1 .. MaxGlyphs
    for value in font.fontMatrix:
      doAssert abs(value) < Inf
    for value in [font.xMin, font.yMin, font.xMax, font.yMax]:
      doAssert abs(value) < Inf
    for i, part in font.damagedParts:
      doAssert font.damagedParts.find(part) == i, "part listed twice"
    for code in 0 .. 255:
      doAssert font.glyphOf(byte(code)) in 0 ..< font.glyphCount
    var bytes = 0
    for glyph in 0 ..< font.glyphCount:
      let first = font.glyphOf(font.glyphName(glyph))
      doAssert first <= glyph and font.glyphName(first) == font.glyphName(glyph)
      bytes += font.charstring(glyph).len
    doAssert bytes in 1 .. file.len
    doAssert font.glyphName(0) == ".notdef"
    doAssert font.glyphName(font.glyphCount) == ""
    doAssert font.charstring(font.glyphCount).len == 0
    for index in -1 .. 100:
      doAssert font.subr(index).len <= file.len
  except PdfError:
    discard

proc checkType1Font*(data: openArray[byte]) {.raises: [].} =
  ## A font must be refused with a PDF error or answer every question within its bounds.
  var file = newString(data.len)
  for i, b in data:
    file[i] = char(b)
  checkFont(file)
  let at = file.find(Eexec)
  if at >= 0:
    let start = at + Eexec.len
    checkFont(file.substr(0, start - 1) & secondPart(file.substr(start)))

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in type1Seeds():
      writeFile(corpus / ("type1-" & $i), seed)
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
        checkType1Font([])
      else:
        checkType1Font(data.toOpenArray(0, size - 1))
      result = 0
