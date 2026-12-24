## Runs the programs of Type 1 glyphs that the test builds operator by operator, and those of
## the Type 1 fonts installed on this machine.
## Before the module existed, importing it failed. Removing any one check of the module breaks
## a case below.
##
## The rows of odd programs expect the points and the advance that FreeType gives. With
## -d:rowsAgainstFreeType each row is held against the FreeType of this machine too. Where
## FreeType gives the glyph up, a row expects what was drawn until then, and the mark.

import std/[assertions, dynlib, math, os, random, strutils, syncio]
import nimPDFio/[geometry, limits]
import nimPDFio/fonts/[charstring1, type1]
import ./fuzz/[ffontcharstring1, ffonttype1]

# FreeType, for as much of it as the comparison needs

type
  FtVector = object
    x, y: clong

  FtGeneric = object
    data, finalizer: pointer

  FtBitmap = object
    rows, width: cuint
    pitch: cint
    buffer: pointer
    grays: cushort
    pixelMode, paletteMode: uint8
    palette: pointer

  FtOutline = object
    contourCount, pointCount: cshort
    points: ptr UncheckedArray[FtVector]
    tags: ptr UncheckedArray[uint8]
    contourEnds: ptr UncheckedArray[cshort]

  FtSlot = object
    library, face, next: pointer
    index: cuint
    generic: FtGeneric
    size, horizontalBearing: FtVector
    advance: clong
    vertical: array[3, clong]
    linear: array[2, clong]
    advances: FtVector
    format: cint
    bitmap: FtBitmap
    left, top: cint
    outline: FtOutline

  FtFace = object
    counts: array[5, clong]
    names: array[2, pointer]
    sizeCount: clong
    sizes: pointer
    charmapCount: clong
    charmaps: pointer
    generic: FtGeneric
    box: array[4, clong]
    unitsPerEm: cushort
    heights: array[7, cshort]
    slot: ptr FtSlot

  FreeType = object
    library: pointer
    openFace: proc(
      library: pointer, data: cstring, size, index: clong, face: ptr ptr FtFace
    ): cint {.cdecl.}
    closeFace: proc(face: ptr FtFace): cint {.cdecl.}
    loadGlyph: proc(face: ptr FtFace, glyph: cuint, flags: int32): cint {.cdecl.}
    nameIndex: proc(face: ptr FtFace, name: cstring): cuint {.cdecl.}

const
  FtNoScale = 1'i32
  FtLibraries = ["libfreetype.so.6", "libfreetype.6.dylib", "freetype.dll"]

proc loadFreeType(): FreeType =
  ## The library stays nil when this machine has no FreeType.
  var handle: LibHandle = nil
  for name in FtLibraries:
    if handle == nil:
      handle = loadLib(name)
  if handle != nil:
    let start = cast[proc(library: ptr pointer): cint {.cdecl.}](handle.symAddr(
      "FT_Init_FreeType"
    ))
    result.openFace =
      cast[typeof(result.openFace)](handle.symAddr("FT_New_Memory_Face"))
    result.closeFace = cast[typeof(result.closeFace)](handle.symAddr("FT_Done_Face"))
    result.loadGlyph = cast[typeof(result.loadGlyph)](handle.symAddr("FT_Load_Glyph"))
    result.nameIndex =
      cast[typeof(result.nameIndex)](handle.symAddr("FT_Get_Name_Index"))
    doAssert start(addr result.library) == 0

let freeType = loadFreeType()

type FlatPoint = object
  ## A point in the units of FreeType, and whether the path goes through it.
  x, y: float64
  isOn: bool

func contours(path: Path, unitsPerEm: float64): seq[seq[FlatPoint]] =
  var at = 0
  for verb in path.verbs:
    let count = [1, 1, 3, 0][ord(verb)]
    if verb == pvMove:
      result.add @[]
    for i in 0 ..< count:
      let point = path.points[at + i]
      result[^1].add FlatPoint(
        x: point.x * unitsPerEm, y: point.y * unitsPerEm, isOn: i == count - 1
      )
    at += count

func contours(outline: FtOutline): seq[seq[FlatPoint]] =
  var at = 0
  for i in 0 ..< int(outline.contourCount):
    result.add @[]
    while at <= int(outline.contourEnds[i]):
      let point = outline.points[at]
      result[^1].add FlatPoint(
        x: float64(point.x), y: float64(point.y), isOn: (outline.tags[at] and 3) == 1
      )
      inc at

func distance(a, b: FlatPoint): float64 =
  if a.isOn == b.isOn:
    max(abs(a.x - b.x), abs(a.y - b.y))
  else:
    Inf

func distance(ours, theirs: seq[seq[FlatPoint]]): float64 =
  ## Returns the largest one, infinite when the shapes differ. FreeType leaves out the last
  ## point of a contour that ends where it starts.
  if ours.len != theirs.len:
    result = Inf
  else:
    for i, contour in ours:
      let isShorter =
        theirs[i].len == contour.len - 1 and distance(contour[0], contour[^1]) < 1
      if isShorter or theirs[i].len == contour.len:
        for k, point in theirs[i]:
          result = max(result, distance(contour[k], point))
      else:
        result = Inf

proc distance(shown: GlyphOutline, name: string, face: ptr FtFace): float64 =
  ## Compares a glyph with FreeType's, in the font's units. Infinite when FreeType has none.
  if freeType.loadGlyph(face, freeType.nameIndex(face, name.cstring), FtNoScale) != 0:
    result = Inf
  else:
    let units = float64(face.unitsPerEm)
    result = max(
      distance(shown.path.contours(units), face.slot.outline.contours),
      abs(shown.advance * units - float64(face.slot.advance)),
    )

template withFace(file: string, face, body: untyped) =
  ## Runs the body with FreeType's view of the font in `face`.
  var face: ptr FtFace = nil
  let size = clong(file.len)
  doAssert freeType.openFace(freeType.library, file.cstring, size, 0, addr face) == 0
  body
  discard freeType.closeFace(face)

# Programs that the test builds

const
  Units = 1000.0 ## Of the small font.
  Start = "10 500 hsbw 20 30 rmoveto 40 hlineto " ## Draws from (30, 30) to (70, 30).
  Letter = "5 300 hsbw 1 2 rmoveto 100 hlineto 100 vlineto closepath endchar"
  Accent = "7 200 hsbw 3 4 rmoveto 10 hlineto 10 vlineto closepath endchar"

type Shown = tuple[path: string, advance: string, incomplete: bool]

func inUnits(value: float32): string =
  ## Writes thousandths of an em without needless zeros.
  result = formatFloat(round(float64(value) * Units, 2), ffDecimal, 2)
  result = result.strip(leading = false, chars = {'0'})
  result = result.strip(leading = false, chars = {'.'})
  if result == "-0":
    result = "0"

func drawn(path: Path): string =
  ## Writes a path in font units: M 0 0 L 9 0 Z.
  var at = 0
  var parts: seq[string] = @[]
  for verb in path.verbs:
    parts.add ["M", "L", "C", "Z"][ord(verb)]
    let count = [1, 1, 3, 0][ord(verb)]
    for p in path.points[at ..< at + count]:
      parts.add p.x.inUnits
      parts.add p.y.inUnits
    at += count
  doAssert at == path.points.len
  result = parts.join(" ")

type Rest = object ## What a font has beside the glyph A that a row is about.
  subrs: seq[string]
  letter = Letter ## Empty when the font has no glyph B.
  accent = Accent ## Empty when the font has no grave accent.
  notdef = "0 333 hsbw endchar"
  matrix: string

func subrs(texts: varargs[string]): Rest =
  Rest(subrs: @texts)

func fontFile(text: string, rest: Rest): string =
  var glyphs = @{".notdef": charstring1(rest.notdef), "A": charstring1(text)}
  if rest.letter.len > 0:
    glyphs.add ("B", charstring1(rest.letter))
  if rest.accent.len > 0:
    glyphs.add ("grave", charstring1(rest.accent))
  var programs: seq[string] = @[]
  for subr in rest.subrs:
    programs.add charstring1(subr)
  var parts = programFont(glyphs, programs)
  if rest.matrix.len > 0:
    parts.matrix = "/FontMatrix [" & rest.matrix & "] readonly def\n"
  result = type1Font(parts)

proc outlineOf(file: string): GlyphOutline =
  parseType1(file, 100).outline(1)

proc shown(text: string, rest = Rest()): Shown =
  let outline = outlineOf(fontFile(text, rest))
  result = (drawn(outline.path), outline.advance.inUnits, outline.incomplete)

proc sameAsFreeType(text: string, rest: Rest) =
  when defined(rowsAgainstFreeType):
    let file = fontFile(text, rest)
    withFace(file, face):
      let far = distance(outlineOf(file), "A", face)
      doAssert far <= 1, text & ": FreeType is " & $far & " away"

proc draws(text, path: string, rest = Rest(), advance = "500") =
  ## Checks a program that is used without a mark.
  let got = shown(text, rest)
  doAssert got == (path, advance, false), text & ": " & $got
  sameAsFreeType(text, rest)

proc marked(text, path: string, rest = Rest(), advance = "500") =
  ## Checks a program that leaves something out, or that FreeType gives up.
  let got = shown(text, rest)
  doAssert got == (path, advance, true), text & ": " & $got

const
  First = "M 30 30 L 70 30 Z" ## What `Start` draws.
  Second = "M 30 30 L 70 30 L 70 80 Z" ## The same with "50 vlineto".

block operators:
  draws Start & "50 vlineto closepath endchar", Second
  draws Start & "1 2 rlineto closepath endchar", "M 30 30 L 70 30 L 71 32 Z"
  draws Start & "1 2 3 4 5 6 rrcurveto closepath endchar",
    "M 30 30 L 70 30 C 71 32 74 36 79 42 Z"
  draws Start & "1 2 3 4 hvcurveto closepath endchar",
    "M 30 30 L 70 30 C 71 30 73 33 73 37 Z"
  draws Start & "1 2 3 4 vhcurveto closepath endchar",
    "M 30 30 L 70 30 C 70 31 72 34 76 34 Z"
  # Moves count from the last point, which a closed contour leaves where it was.
  draws Start & "50 vlineto closepath 1 2 rmoveto 7 hlineto 7 vlineto closepath " &
    "3 hmoveto 7 hlineto 7 vlineto closepath 4 vmoveto 7 hlineto 7 vlineto closepath endchar",
    Second & " M 71 82 L 78 82 L 78 89 Z M 81 89 L 88 89 L 88 96 Z" &
      " M 88 100 L 95 100 L 95 107 Z"
  draws "10 20 500 600 sbw 5 hmoveto 7 hlineto 7 vlineto endchar",
    "M 15 20 L 22 20 L 22 27 Z"

block numbers:
  for (bytes, value) in {
    "x20": "-107",
    "xF6": "107",
    "xF700": "108",
    "xFAFF": "1131",
    "xFB00": "-108",
    "xFEFF": "-1131",
    "xFF00000005": "5",
    "xFF00007D00": "32000",
    "xFFFFFF8300": "-32000",
    "100000 1000 div": "100",
    "-100 4 div": "-25",
    "1000 10 div 4 div": "25",
    "21 2 div": "10.5",
  }:
    draws "0 500 hsbw 0 hmoveto " & bytes & " hlineto 1 vlineto endchar",
      "M 0 0 L " & value & " 0 L " & value & " 1 Z"
  # FreeType wraps this one. It is taken whole here.
  doAssert shown("0 500 hsbw 100000 hlineto endchar").path == "M 0 0 L 100000 0 Z"
  draws "10 1001 2 div hsbw endchar", "", advance = "500.5"
  draws "10 -500 hsbw endchar", "", advance = "-500"

block hints:
  draws "10 500 hsbw 1 2 hstem 3 4 vstem 1 2 3 4 5 6 hstem3 1 2 3 4 5 6 vstem3 " &
    "20 30 rmoveto 40 hlineto dotsection 1 hstem 50 vlineto closepath endchar", Second
  doAssert shown(Start & "1 2 vstem3 50 vlineto endchar") == (Second, "500", false)

block missingEnds:
  # No closepath before a move or the end, and no end.
  draws Start & "50 vlineto endchar", Second
  draws Start & "50 vlineto 5 5 rmoveto 9 hlineto 9 vlineto endchar",
    Second & " M 75 85 L 84 85 L 84 94 Z"
  draws Start & "50 vlineto closepath", Second
  draws Start & "50 vlineto", Second
  # Cut in a number, or in an operator of two bytes.
  for ending in ["xF7", "xFE", "xFF", "xFF000000", "x0C"]:
    draws Start & "50 vlineto " & ending, Second
  draws Start & "50 vlineto endchar 7 hlineto", Second
  draws Start & "50 vlineto endchar x0F", Second

block contoursWithoutMoves:
  # Such a contour starts where the last move went, or at the origin. A bearing is no move.
  draws "10 500 hsbw 40 hlineto 50 vlineto closepath endchar", "M 0 0 L 50 0 L 50 50 Z"
  draws "20 30 rmoveto 10 500 hsbw 40 hlineto 50 vlineto endchar",
    "M 20 30 L 70 30 L 70 80 Z"
  draws Start & "50 vlineto closepath 7 hlineto 8 vlineto closepath endchar",
    Second & " M 30 30 L 77 80 L 77 88 Z"
  # Contours with nothing in them leave no trace.
  draws "10 500 hsbw closepath 5 5 rmoveto closepath 7 7 rmoveto 5 hlineto 5 vlineto " &
    "closepath closepath 3 3 rmoveto endchar", "M 22 12 L 27 12 L 27 17 Z"

block widths:
  draws "20 30 rmoveto 40 hlineto 50 vlineto endchar",
    "M 20 30 L 60 30 L 60 80 Z", advance = "0"
  draws Start & "50 vlineto 100 700 hsbw 7 hlineto 7 vlineto endchar",
    "M 30 30 L 70 30 L 70 80 L 177 80 L 177 87 Z", advance = "700"
  draws "10 500 hsbw 100 700 hsbw 7 hlineto 7 vlineto endchar",
    "M 0 0 L 117 0 L 117 7 Z", advance = "700"
  draws "10 500 hsbw", ""
  draws "endchar", "", advance = "0"

block emptyProgram:
  # FreeType opens no font with one, so there is nothing to compare. A shift is no width.
  let shift = Rest(matrix: "0.001 0 0 0.001 0.1 0.2")
  doAssert shown("", shift) == ("", "0", false)
  let font = parseType1(fontFile("endchar", shift), 100)
  for glyph in [4, high(int)]:
    doAssert font.outline(glyph) == GlyphOutline()

block extraNumbers:
  # The last ones count for a move, the size, a division and a call.
  draws Start & "50 vlineto 9 1 2 rmoveto 7 hlineto 7 vlineto endchar",
    Second & " M 71 82 L 78 82 L 78 89 Z"
  draws Start & "50 vlineto 9 1 hmoveto 7 hlineto 7 vlineto endchar",
    Second & " M 71 80 L 78 80 L 78 87 Z"
  draws "9 " & Start & "50 vlineto endchar", Second
  draws "9 10 0 500 0 sbw 20 30 rmoveto 40 hlineto 50 vlineto endchar", Second
  draws Start & "50 vlineto 1 2 closepath endchar", Second
  draws Start & "50 vlineto 1 2 65 66 endchar", Second
  draws Start & "9 100 4 div hlineto endchar", "M 30 30 L 70 30 L 79 30 L 79 55 Z"
  draws Start & "9 5 0 callsubr hlineto endchar",
    "M 30 30 L 70 30 L 79 30 L 79 35 Z", subrs("return")
  draws Start & "50 vlineto 9 3 4 setcurrentpoint 7 hlineto endchar",
    "M 30 30 L 70 30 L 70 80 L 10 4 Z"
  # Lines and curves use as many as they can.
  draws Start & "9 8 1 2 rlineto endchar", "M 30 30 L 70 30 L 79 38 L 80 40 Z"
  draws Start & "9 5 6 hlineto endchar", "M 30 30 L 70 30 L 79 30 L 79 35 L 85 35 Z"
  draws Start & "9 5 vlineto endchar", "M 30 30 L 70 30 L 70 39 L 75 39 Z"
  draws Start & "9 8 7 6 5 4 1 2 3 4 5 6 rrcurveto endchar",
    "M 30 30 L 70 30 C 79 38 86 44 91 48 C 92 50 95 54 100 60 Z"
  draws Start & "9 8 1 2 3 4 hvcurveto endchar", "M 30 30 L 70 30 C 71 30 73 33 73 37 Z"
  draws Start & "9 1 2 3 4 hvcurveto endchar", "M 30 30 L 70 30 C 79 30 80 32 84 35 Z"
  draws Start & "9 8 7 6 1 2 3 4 hvcurveto endchar",
    "M 30 30 L 70 30 C 79 30 87 37 87 43 C 87 44 89 47 93 47 Z"
  # FreeType draws the same, and does not tell that the last number has no use.
  marked Start & "1 2 3 4 5 6 9 rrcurveto endchar",
    "M 30 30 L 70 30 C 71 32 74 36 79 42 Z"
  marked Start & "9 8 1 2 3 4 5 vhcurveto endchar",
    "M 30 30 L 70 30 C 70 31 72 34 76 34 Z"
  marked Start & "9 8 1 2 3 4 1 2 3 4 5 hvcurveto endchar",
    "M 30 30 L 70 30 C 71 30 73 33 73 37 C 73 38 75 41 79 41 Z"

block tooFewNumbers:
  for text in [
    "1 rlineto", "rlineto", "1 2 3 rlineto", "hlineto", "vlineto",
    "1 2 3 4 5 rrcurveto", "1 2 3 hvcurveto", "1 2 3 vhcurveto", "1 rmoveto", "hmoveto",
    "vmoveto", "1 hsbw", "1 2 3 sbw", "1 2 3 4 seac", "1 div", "div", "callsubr",
    "callothersubr", "1 callothersubr", "1 setcurrentpoint", "31 32 3 99 callothersubr",
  ]:
    marked Start & "50 vlineto " & text & " 7 hlineto 7 vlineto endchar", Second

block wrongNumbers:
  # Too large to place.
  for text in ["100 0 div", "0 0 div"]:
    marked Start & text & " vlineto 5 hlineto endchar", First
    marked Start & "50 vlineto " & text & " hmoveto 5 hlineto endchar", Second
    marked text & " 500 hsbw 5 hlineto endchar", ""
    marked "0 " & text & " hsbw endchar", "", advance = "0"
  for text in [
    "1 2 div callsubr", "-1 callsubr", "31 -1 99 callothersubr",
    "31 1 -1 callothersubr", "31 1 2 div 99 callothersubr", "31 1 3 2 div callothersubr",
  ]:
    marked Start & text & " 5 vlineto endchar", First, subrs("return")
  # Whole, and past every whole number of the machine.
  const Huge =
    "2147483647 1 2147483647 div div 1 2147483647 div div 1 2147483647 div div "
  marked Start & Huge & "callsubr 5 vlineto endchar", First, subrs("return")
  # 48 numbers have room, one more does not.
  draws Start & "5 ".repeat(48) & "hstem 50 vlineto endchar", Second
  marked Start & "5 ".repeat(49) & "hstem 50 vlineto endchar", First

block unknownOperators:
  # They are passed over with their numbers. Those of the other kind of program are unknown
  # too, though FreeType runs some of them. The bytes after 28 are no number.
  for code in [
    "x00", "x02", "x0F", "x10", "x11", "x12", "x13", "x14", "x17", "x18", "x19", "x1A",
    "x1B", "x1C", "x1D", "x0C03", "x0C0A", "x0C12", "x0C1E", "x0C20", "x0C22", "x0C25",
    "x0CFF",
  ]:
    marked Start & "50 vlineto 1 2 3 4 5 6 7 8 " & code & " 9 hlineto 9 vlineto endchar",
      "M 30 30 L 70 30 L 70 80 L 79 80 L 79 89 Z"

func chain(depth: int): Rest =
  ## Builds subroutines that each call the next one, and the last one draws.
  result = Rest()
  for i in 1 ..< depth:
    result.subrs.add $i & " callsubr return"
  result.subrs.add "50 vlineto return"

block subroutines:
  draws Start & "0 callsubr endchar", Second, subrs("50 vlineto return")
  draws Start & "50 0 callsubr endchar", Second, subrs("vlineto return")
  # Without a return, and with the end of the glyph in it.
  draws Start & "0 callsubr 6 hlineto endchar",
    "M 30 30 L 70 30 L 70 80 L 76 80 Z", subrs("50 vlineto")
  # FreeType leaves a 0 for the number that is cut. It is left out here.
  doAssert shown(Start & "0 callsubr 6 hlineto endchar", subrs("50 vlineto xFF00")) ==
    ("M 30 30 L 70 30 L 70 80 L 76 80 Z", "500", false)
  draws Start & "0 callsubr 6 vlineto endchar", Second, subrs("50 vlineto endchar")
  marked Start & "1 callsubr 6 vlineto endchar", First, subrs("return")
  marked Start & "0 callsubr 6 vlineto endchar", First, subrs("0 callsubr return")
  marked Start & "50 vlineto return 6 hlineto endchar", Second
  draws Start & "0 callsubr endchar", Second, chain(16)
  marked Start & "0 callsubr endchar", First, chain(17)
  # Depth is given back: many calls one after the other are no nesting.
  draws Start & "1 callsubr ".repeat(40) & "0 callsubr endchar",
    Second, subrs("50 vlineto return", "2 callsubr return", "return")
  # An empty subroutine is not a missing one. One shorter than its random bytes is hidden.
  draws Start & "0 callsubr 6 vlineto endchar", "M 30 30 L 70 30 L 70 36 Z", subrs("")
  var short = programFont(
    {
      ".notdef": charstring1("endchar"),
      "A": charstring1(Start & "0 callsubr 6 vlineto endchar"),
    }
  )
  short.subrsHead = "/Subrs 1 array\ndup 0 3 RD abc NP\n"
  let hidden = parseType1(type1Font(short), 100)
  doAssert hidden.damagedParts == @["Subrs"] and hidden.outline(1).incomplete
  doAssert not hidden.hasSubr(0) and not hidden.hasSubr(1)

func flexPoints(count: int): string =
  ## Moves by (1, 1), (2, 2), (3, 0), (4, 1) and so on, each a point of a flex.
  for i in 1 .. count:
    result.add $i & " " & $(i mod 3) & " rmoveto 0 2 callothersubr "

const
  FlexOn = "0 1 callothersubr "
  FlexOff = "50 100 90 3 0 callothersubr pop pop setcurrentpoint "
  Curve = " C 73 33 76 33 80 34"
  Curves = Curve & " C 85 36 91 36 98 37"

block flexes:
  # As fonts write it, with the usual four subroutines.
  draws Start & "1 callsubr 5 5 rmoveto 2 callsubr 10 0 rmoveto 2 callsubr " &
    "10 5 rmoveto 2 callsubr 10 0 rmoveto 2 callsubr 10 0 rmoveto 2 callsubr " &
    "10 -5 rmoveto 2 callsubr 10 -5 rmoveto 2 callsubr 50 135 30 0 callsubr " &
    "50 vlineto closepath endchar",
    "M 30 30 L 70 30 C 85 35 95 40 105 40 C 115 40 125 35 135 30 L 135 80 Z",
    subrs(
      "3 0 callothersubr pop pop setcurrentpoint return", "0 1 callothersubr return",
      "0 2 callothersubr return", "return",
    )
  const Flex = FlexOn & flexPoints(7) & FlexOff
  draws Start & Flex & "50 vlineto endchar", "M 30 30 L 70 30" & Curves & " L 98 87 Z"
  draws Start & Flex & "5 5 rmoveto 5 hlineto 6 vlineto endchar",
    "M 30 30 L 70 30" & Curves & " Z M 103 42 L 108 42 L 108 48 Z"
  # First after a move, and without one.
  draws "10 500 hsbw 60 30 rmoveto " & Flex & "50 vlineto endchar",
    "M 70 30" & Curves & " L 98 87 Z"
  draws "10 500 hsbw " & Flex & "50 vlineto endchar",
    "M 0 0 C 13 3 16 3 20 4 C 25 6 31 6 38 7 L 38 57 Z"
  # A second start counts from there. The font's own numbers for the end are not needed.
  draws Start & FlexOn & Flex & "50 vlineto endchar",
    "M 30 30 L 70 30" & Curves & " L 98 87 Z"
  draws Start & FlexOn & flexPoints(3) & Flex & "50 vlineto endchar",
    "M 30 30 L 70 30 C 79 36 82 36 86 37 C 91 39 97 39 104 40 L 104 90 Z"
  draws Start & FlexOn & flexPoints(7) &
    "50 990 900 3 0 callothersubr pop pop setcurrentpoint 50 vlineto endchar",
    "M 30 30 L 70 30" & Curves & " L 98 87 Z"

block oddFlexes:
  for (count, path) in {0: "", 3: "", 4: Curve, 6: Curve, 7: Curves, 8: Curves}:
    let points = Start & FlexOn & flexPoints(count)
    if count != 7:
      marked points & FlexOff & "50 vlineto endchar", "M 30 30 L 70 30" & path & " Z"
    # Without an end, the points stay where they are.
    draws points & "endchar", "M 30 30 L 70 30" & path & " Z"
  marked Start & FlexOff & "50 vlineto endchar", First
  marked Start & FlexOn & flexPoints(7) & FlexOff & FlexOff & "50 vlineto endchar",
    "M 30 30 L 70 30" & Curves & " Z"
  marked Start & "1 1 rmoveto 0 2 callothersubr 50 vlineto endchar", First
  # The three procedures with other counts of numbers than they take.
  for (before, count) in {"100 90 ": 2, "": 0, "9 50 100 90 ": 4}:
    marked Start & FlexOn & flexPoints(7) & before & $count &
      " 0 callothersubr pop pop setcurrentpoint 50 vlineto endchar",
      "M 30 30 L 70 30" & Curves & " Z"
  marked Start & "1 1 1 callothersubr 50 vlineto endchar", First
  marked Start & FlexOn & "7 1 2 callothersubr 50 vlineto endchar", First
  marked Start & FlexOn & flexPoints(7) &
    "50 100 90 3 0 callothersubr pop pop pop 50 vlineto endchar",
    "M 30 30 L 70 30" & Curves & " Z"
  # A point set without a flex is no move: the line comes from where the path ended.
  draws Start & "50 vlineto 3 4 setcurrentpoint 7 hlineto 7 vlineto endchar",
    "M 30 30 L 70 30 L 70 80 L 10 4 L 10 11 Z"

block procedures:
  let numbered = subrs("return", "5 hlineto return", "return", "9 hlineto return")
  draws Start & "1 1 3 callothersubr pop callsubr 50 vlineto closepath endchar",
    "M 30 30 L 70 30 L 75 30 L 75 80 Z", numbered
  marked Start & "0 3 callothersubr pop callsubr 50 vlineto endchar", First, numbered
  marked Start & "2 1 2 3 callothersubr pop callsubr 50 vlineto endchar",
    First, numbered
  for procedure in ["12", "13"]:
    draws Start & "1 2 3 4 4 " & procedure & " callothersubr 50 vlineto endchar", Second
    marked Start & "1 2 3 4 4 " & procedure & " callothersubr pop 50 vlineto endchar",
      First
  # An unknown one gives back its numbers, the last one first, as many as are asked for.
  for procedure in ["4", "5", "11", "26", "29", "1000", "2147483647"]:
    let call = Start & "31 32 33 3 " & procedure & " callothersubr "
    draws call & "pop pop pop hlineto endchar",
      "M 30 30 L 70 30 L 103 30 L 103 62 L 134 62 Z"
    draws call & "pop hlineto endchar", "M 30 30 L 70 30 L 103 30 Z"
    draws call & "50 vlineto endchar", Second
    marked call & "pop pop pop pop hlineto endchar", First
  draws Start & "50 0 99 callothersubr vlineto endchar", Second
  draws Start & "7 31 32 2 99 callothersubr pop hlineto endchar",
    "M 30 30 L 70 30 L 77 30 L 77 62 Z"
  # Subroutines and numbers can come before a pop, other operators cannot.
  draws Start & "31 32 2 99 callothersubr 0 callsubr hlineto endchar",
    "M 30 30 L 70 30 L 102 30 L 102 61 Z", subrs("pop pop return")
  draws Start & "0 callsubr pop 5 pop hlineto endchar",
    "M 30 30 L 70 30 L 102 30 L 102 35 L 133 35 Z",
    subrs("31 32 2 99 callothersubr return")
  marked Start & "31 32 2 99 callothersubr 50 vlineto pop hlineto endchar", Second
  # Those of multiple master fonts, which FreeType runs in part.
  for procedure in ["14", "18", "19", "20", "25", "27", "28"]:
    marked Start & "1 1 " & procedure & " callothersubr 5 vlineto endchar", First

block composites:
  const
    LetterPath = "M 6 2 L 106 2 L 106 102 Z"
    AccentPath = "M 63 64 L 73 64 L 73 74 Z"
    Both = LetterPath & " " & AccentPath
    Text = "10 500 hsbw 7 50 60 66 193 seac"
  draws Text, Both
  draws Text & " endchar", Both
  draws "10 500 hsbw 9 7 50 60 66 193 seac 5 hlineto", Both
  draws "10 500 hsbw 0 callsubr 5 hlineto endchar",
    Both, subrs("7 50 60 66 193 seac return")
  # The accent goes by the bearing of the whole, less the one it is said to have.
  draws "10 500 hsbw 17 50 60 66 193 seac", LetterPath & " M 53 64 L 63 64 L 63 74 Z"
  draws "10 20 500 600 sbw 7 50 60 66 193 seac", Both
  draws "10 500 hsbw 100 700 hsbw 7 50 60 66 193 seac",
    LetterPath & " M 163 64 L 173 64 L 173 74 Z", advance = "700"
  # FreeType takes the width of the letter here. The glyph has none of its own.
  doAssert shown("7 50 60 66 193 seac") ==
    (LetterPath & " M 53 64 L 63 64 L 63 74 Z", "0", false)
  draws Text,
    "M 0 0 L 105 0 L 105 100 Z M 53 60 L 70 60 L 70 70 Z",
    Rest(
      letter: "5 300 hsbw 100 hlineto 100 vlineto endchar",
      accent: "7 200 hsbw 10 hlineto 10 vlineto",
    )
  # A code without a name.
  let drawnNotdef = Rest(notdef: "0 333 hsbw 1 1 rmoveto 5 hlineto 5 vlineto endchar")
  draws "10 500 hsbw 7 50 60 66 0 seac",
    LetterPath & " M 54 61 L 59 61 L 59 66 Z", drawnNotdef
  draws "10 500 hsbw 7 50 60 0 193 seac",
    "M 1 1 L 6 1 L 6 6 Z " & AccentPath, drawnNotdef
  # What is missing or damaged does not take the other with it.
  marked Text, AccentPath, Rest(letter: "")
  marked Text, LetterPath, Rest(accent: "")
  for code in ["256", "322", "-1", "133 2 div"]:
    marked "10 500 hsbw 7 50 60 " & code & " 193 seac", AccentPath
    marked "10 500 hsbw 7 50 60 66 " & code & " seac", LetterPath
  marked Text,
    "M 6 2 L 106 2 Z " & AccentPath,
    Rest(letter: "5 300 hsbw 1 2 rmoveto 100 hlineto pop 100 vlineto endchar")
  # Numbers put aside are not there for the parts.
  marked "10 500 hsbw 31 1 99 callothersubr 7 50 60 66 193 seac",
    "M 6 2 L 106 2 Z " & AccentPath,
    Rest(letter: "5 300 hsbw 1 2 rmoveto 100 hlineto pop vlineto endchar")
  # A part has no parts, so a glyph that is its own part ends too.
  marked Text, AccentPath, Rest(letter: "5 300 hsbw 7 1 1 193 193 seac")
  marked "10 500 hsbw 7 50 60 65 193 seac", AccentPath
  # What was drawn before the parts does not show, which is no fault.
  for ending in ["", "closepath "]:
    draws Start & "50 vlineto " & ending & "7 50 60 66 193 seac", Both

block fontMatrices:
  const Text = Start & "50 vlineto closepath endchar"
  # The numbers are thousandths of an em, not units.
  draws Text, "M 39 36 L 79 44 L 94 94 Z", Rest(matrix: "0.001 0.0002 0.0003 0.001 0 0")
  draws Text,
    "M 130 230 L 170 230 L 170 280 Z",
    Rest(matrix: "0.001 0 0 0.001 0.1 0.2"),
    advance = "600"
  draws Text, "M 30 -30 L 70 -30 L 70 -80 Z", Rest(matrix: "0.001 0 0 -0.001 0 0")
  draws Text,
    "M -30 30 L -70 30 L -70 80 Z",
    Rest(matrix: "-0.001 0 0 0.001 0 0"),
    advance = "-500"
  draws Text,
    "M 15 15 L 35 15 L 35 40 Z", Rest(matrix: "0.0005 0 0 0.0005 0 0"), advance = "250"
  # How far the next glyph is up does not count.
  draws "10 20 500 600 sbw 20 30 rmoveto 40 hlineto 50 vlineto endchar",
    "M 45 56 L 85 64 L 100 114 Z", Rest(matrix: "0.001 0.0002 0.0003 0.001 0 0")
  # Only the program's units are moved by an accent, and then go through the matrix.
  draws "10 500 hsbw 7 50 60 66 193 seac",
    "M 6.6 3.2 L 106.6 23.2 L 136.6 123.2 Z M 82.2 76.6 L 92.2 78.6 L 95.2 88.6 Z",
    Rest(matrix: "0.001 0.0002 0.0003 0.001 0 0")

block hugeMatrices:
  # Points past the range of a number are left out, and so is such a width.
  let wide = Rest(matrix: "1E35 0 0 0.001 0 0")
  marked "0 0 hsbw 0 hmoveto 1 vlineto 30000 hlineto 1 vlineto endchar",
    "M 0 0 L 0 1 Z", wide, advance = "0"
  marked "0 0 hsbw 30000 hmoveto -30000 hlineto endchar", "", wide, advance = "0"
  marked "0 30000 hsbw endchar", "", wide, advance = "0"

# Limits

block pointLimit:
  # A contour of 1 + 5 * 13107 points has as many as there may be.
  let programs =
    ["1 1 rlineto ".repeat(5) & "return", "0 callsubr ".repeat(100) & "return"]
  for (more, incomplete) in {"": false, "1 hlineto": true}:
    let text =
      "0 0 hsbw 0 hmoveto " & "1 callsubr ".repeat(131) & "0 callsubr ".repeat(7) & more &
      " endchar"
    let outline = outlineOf(fontFile(text, subrs(programs)))
    doAssert outline.path.points.len == 65536 and outline.incomplete == incomplete

block stepLimit:
  # 1048576 numbers and operators, and then one more.
  for (count, incomplete) in {1048565: false, 1048566: true}:
    let text = Start & "50 vlineto x" & "0C00".repeat(count) & " endchar" # dotsection
    let got = shown(text)
    doAssert got == (Second, "500", incomplete), $count & ": " & $got

block endlessPrograms:
  # Sixteen levels of eight calls each would take years.
  var rest = Rest()
  for i in 1 .. 15:
    rest.subrs.add ($i & " callsubr ").repeat(8) & "return"
  rest.subrs.add "return"
  marked Start & "0 callsubr endchar", First, rest

block longSubroutines:
  # Decrypting a megabyte at each of a hundred thousand calls would take many minutes. The
  # parts of a composite call the same subroutine.
  let calls = "x" & "8B0A".repeat(100_000) & " " # 0 callsubr
  var rest = subrs("return")
  rest.letter = "5 300 hsbw 1 2 rmoveto 100 hlineto " & calls & "100 vlineto endchar"
  rest.accent = "7 200 hsbw 3 4 rmoveto 10 hlineto " & calls & "10 vlineto endchar"
  rest.subrs[0].add " x" & "00".repeat(1_000_000)
  draws "10 500 hsbw 7 50 60 66 193 seac",
    "M 6 2 L 106 2 L 106 102 Z M 63 64 L 73 64 L 73 74 Z", rest

# Bytes that are no program

block fuzzTwin:
  # The same checks as the fuzz target: every seed whole, cut short and with changed bytes.
  var rng = initRand(7)
  for seed in charstring1Seeds():
    if seed[0] == '\0':
      for size in 0 .. seed.len:
        checkCharstrings1(seed.toOpenArrayByte(0, size - 1))
      for _ in 0 ..< 300:
        var damaged = seed
        for _ in 0 .. rng.rand(3):
          damaged[rng.rand(damaged.high)] =
            rng.sample(['\0', '\1', '\x7F', '\x80', '\xFF', char(rng.rand(255))])
        checkCharstrings1(damaged.toOpenArrayByte(0, damaged.high))
    else:
      checkCharstrings1(seed.toOpenArrayByte(0, seed.high))
  for _ in 0 ..< 1000:
    var noise = "\0"
    for _ in 0 .. rng.rand(400):
      noise.add char(rng.rand(255))
    checkCharstrings1(noise.toOpenArrayByte(0, noise.high))

# Fonts of this machine

proc compare(path: string): tuple[glyphs: int, largest: float64] =
  ## Holds each glyph of a font against FreeType's.
  let file = readFile(path)
  let font = parseType1(file, 0xFFFF)
  withFace(file, face):
    for glyph in 0 ..< font.glyphCount:
      let shown = font.outline(glyph)
      let far = distance(shown, font.glyphName(glyph), face)
      let name = path.extractFilename & " " & font.glyphName(glyph)
      doAssert far <= 1, name & ": FreeType is " & $far & " away"
      doAssert not shown.incomplete, name
      result.largest = max(result.largest, far)
  result.glyphs = font.glyphCount

block installedFonts:
  # FreeType cuts off the fractions of a unit, so a point can be up to one away.
  var fonts, glyphs = 0
  var largest = 0.0
  if freeType.library != nil:
    for folder in ["/usr/share/fonts", "/usr/local/share/fonts", "/Library/Fonts"]:
      for path in walkDirRec(folder):
        if path.splitFile.ext.toLowerAscii in [".t1", ".pfb", ".pfa"]:
          let same = compare(path)
          inc fonts
          glyphs += same.glyphs
          largest = max(largest, same.largest)
  if fonts == 0:
    echo "skipped: no FreeType or no Type 1 fonts here"
  else:
    echo fonts, " fonts, ", glyphs, " glyphs, largest difference ", largest
