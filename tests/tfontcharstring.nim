## Runs the programs of CFF glyphs that the test builds operator by operator.
## Before the module existed, importing it failed. Removing any one check of the module breaks
## a case below: of the operands an operator needs and leaves, the numbers, the subroutines,
## the ends of programs, the parts of an accented letter, the limits and the range of points.
## An empty subroutine used to be taken as missing, so the line after the call was dropped:
## that case failed before the fix. A skip of two only when the count mod 4 is 2 reads past
## the stack.

import std/[assertions, math, random, strutils]
import nimPDFio/geometry
import nimPDFio/fonts/[cff, charstring2]
import ./fuzz/[ffontcff, ffontcharstring]

type Shown = tuple[path: string, incomplete: bool]

func units(value: float32): string =
  ## Writes thousandths of an em, the units of most fonts, without needless zeros.
  result = formatFloat(round(float64(value) * 1000, 2), ffDecimal, 2)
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
      parts.add p.x.units
      parts.add p.y.units
    at += count
  doAssert at == path.points.len
  result = parts.join(" ")

func programs(texts: varargs[string]): seq[string] =
  for text in texts:
    result.add charstring(text)

func fontWith(
    glyphs: seq[string], locals: seq[string] = @[], globals: seq[string] = @[]
): CffParts =
  ## Builds a font by name whose glyphs from 1 on, A, B and the grave accent, have the
  ## programs. The default width is 500, and other widths count from 600.
  result = namedFont()
  result.charset = "\0" & be16(34, 35, 124)[0 ..< 2 * glyphs.len]
  result.encoding = ""
  result.charstrings = programs("endchar") & glyphs
  result.private.subrs = locals
  result.globalSubrs = globals

proc read(parts: CffParts): CffFont =
  parseCff(cffFont(parts), 100)

proc shown(parts: CffParts, glyph = 1): Shown =
  let outline = parts.read.outline(glyph)
  result = (drawn(outline.path), outline.incomplete)

proc shown(text: string, locals, globals: seq[string] = @[]): Shown =
  shown(fontWith(programs(text), locals, globals))

proc draws(text, path: string) =
  ## Checks a sound program. It starts at (0, 0), and `endchar` is added.
  let got = shown("0 hmoveto " & text & " endchar")
  doAssert got == (path, false), text & ": " & $got

proc marked(text, path: string, locals: seq[string] = @[]) =
  ## Checks a damaged program, given whole.
  let got = shown(text, locals)
  doAssert got == (path, true), text & ": " & $got

block lines:
  draws "10 20 rlineto", "M 0 0 L 10 20 Z"
  draws "10 20 -30 5 rlineto", "M 0 0 L 10 20 L -20 25 Z"
  draws "10 hlineto", "M 0 0 L 10 0 Z"
  draws "10 20 30 40 hlineto", "M 0 0 L 10 0 L 10 20 L 40 20 L 40 60 Z"
  draws "10 20 30 vlineto", "M 0 0 L 0 10 L 20 10 L 20 40 Z"

block moves:
  # Each move ends the contour before it, and starts from its last point.
  let got =
    shown("10 20 rmoveto 5 hlineto 30 hmoveto 5 vlineto 40 vmoveto 5 5 rlineto endchar")
  doAssert got == ("M 10 20 L 15 20 Z M 45 20 L 45 25 Z M 45 65 L 50 70 Z", false), $got
  # A move that nothing is drawn after leaves no contour.
  draws "7 8 rmoveto 1 2 rmoveto 5 hlineto 9 vmoveto", "M 8 10 L 13 10 Z"
  # A line before any move starts at the origin.
  doAssert shown("10 20 rlineto endchar") == ("M 0 0 L 10 20 Z", false)

block curves:
  draws "1 2 3 4 5 6 rrcurveto", "M 0 0 C 1 2 4 6 9 12 Z"
  draws "1 2 3 4 5 6 1 1 1 1 1 1 rrcurveto",
    "M 0 0 C 1 2 4 6 9 12 C 10 13 11 14 12 15 Z"
  draws "1 2 3 4 5 6 1 1 1 1 1 1 10 20 rcurveline",
    "M 0 0 C 1 2 4 6 9 12 C 10 13 11 14 12 15 L 22 35 Z"
  draws "10 20 10 20 1 2 3 4 5 6 rlinecurve",
    "M 0 0 L 10 20 L 20 40 C 21 42 24 46 29 52 Z"

block straightCurves:
  draws "1 2 3 4 hhcurveto", "M 0 0 C 1 0 3 3 7 3 Z"
  draws "9 1 2 3 4 hhcurveto", "M 0 0 C 1 9 3 12 7 12 Z"
  draws "9 1 2 3 4 1 1 1 1 hhcurveto", "M 0 0 C 1 9 3 12 7 12 C 8 12 9 13 10 13 Z"
  draws "1 2 3 4 vvcurveto", "M 0 0 C 0 1 2 4 2 8 Z"
  draws "9 1 2 3 4 1 1 1 1 vvcurveto", "M 0 0 C 9 1 11 4 11 8 C 11 9 12 10 12 11 Z"

block turningCurves:
  draws "1 2 3 4 hvcurveto", "M 0 0 C 1 0 3 3 3 7 Z"
  draws "1 2 3 4 9 hvcurveto", "M 0 0 C 1 0 3 3 12 7 Z"
  draws "1 2 3 4 1 2 3 4 hvcurveto", "M 0 0 C 1 0 3 3 3 7 C 3 8 5 11 9 11 Z"
  draws "1 2 3 4 1 2 3 4 9 hvcurveto", "M 0 0 C 1 0 3 3 3 7 C 3 8 5 11 9 20 Z"
  draws "1 2 3 4 vhcurveto", "M 0 0 C 0 1 2 4 6 4 Z"
  draws "1 2 3 4 9 vhcurveto", "M 0 0 C 0 1 2 4 6 13 Z"
  draws "1 2 3 4 1 2 3 4 9 vhcurveto", "M 0 0 C 0 1 2 4 6 4 C 7 4 9 7 18 11 Z"

block flexes:
  draws "1 2 3 4 5 6 7 hflex", "M 0 0 C 1 0 3 3 7 3 C 12 3 18 0 25 0 Z"
  draws "1 2 3 4 5 6 7 8 9 10 11 12 50 flex",
    "M 0 0 C 1 2 4 6 9 12 C 16 20 25 30 36 42 Z"
  draws "1 2 3 4 5 6 7 8 9 hflex1", "M 0 0 C 1 2 4 6 9 6 C 15 6 22 14 31 0 Z"
  # The last number goes along the longer way: down or up here, then sideways.
  draws "1 2 3 4 5 6 7 8 9 10 11 flex1", "M 0 0 C 1 2 4 6 9 12 C 16 20 25 30 0 41 Z"
  draws "2 1 4 3 6 5 8 7 -30 9 11 flex1", "M 0 0 C 2 1 6 4 12 9 C 20 16 -10 25 0 36 Z"
  draws "2 1 4 3 6 5 8 7 10 9 11 flex1", "M 0 0 C 2 1 6 4 12 9 C 20 16 30 25 41 0 Z"
  # Equal ways count as up.
  draws "1 1 1 1 1 1 1 1 1 1 7 flex1", "M 0 0 C 1 1 2 2 3 3 C 4 4 5 5 0 12 Z"

block numberForms:
  for (bytes, value) in {
    "x20": "-107",
    "x8B": "0",
    "xF6": "107",
    "xF700": "108",
    "xFAFF": "1131",
    "xFB00": "-108",
    "xFEFF": "-1131",
    "x1C7FFF": "32767",
    "x1C8000": "-32768",
    "xFF00018000": "1.5",
    "xFFFFFF4000": "-0.75",
  }:
    if value == "0":
      draws bytes & " 1 rlineto", "M 0 0 L 0 1 Z"
    else:
      draws bytes & " hlineto", "M 0 0 L " & value & " 0 Z"

block arithmetic:
  for (text, value) in {
    "3 0 and": 0,
    "0 3 and": 0,
    "3 -4 and": 1,
    "0 0 or": 0,
    "0 -3 or": 1,
    "3 0 or": 1,
    "0 not": 1,
    "5 not": 0,
    "-5 abs": 5,
    "5 abs": 5,
    "5 3 add": 8,
    "5 3 sub": 2,
    "12 4 div": 3,
    "5 neg": -5,
    "5 5 eq": 1,
    "5 6 eq": 0,
    "6 7 mul": 42,
    "49 sqrt": 7,
    "0 sqrt": 0,
    "5 6 drop": 5,
    "8 9 1 2 ifelse": 8,
    "8 9 2 2 ifelse": 8,
    "8 9 3 2 ifelse": 9,
    "4 31 put 5 0 put 31 get": 4,
    "4 31 put 5 0 put 0 get": 5,
    "31 get": 0,
    "random random eq": 1,
  }:
    # The 7 below shows that nothing more was used.
    let expected = "M 0 0 L 7 0 L 7 " & $value & " Z"
    draws "7 " & text & " hlineto", expected

  draws "1 2 dup hlineto", "M 0 0 L 1 0 L 1 2 L 3 2 Z"
  draws "1 2 exch hlineto", "M 0 0 L 2 0 L 2 1 Z"
  draws "1 2 3 0 index hlineto", "M 0 0 L 1 0 L 1 2 L 4 2 L 4 5 Z"
  draws "1 2 3 2 index hlineto", "M 0 0 L 1 0 L 1 2 L 4 2 L 4 3 Z"
  draws "1 2 3 -5 index hlineto", "M 0 0 L 1 0 L 1 2 L 4 2 L 4 5 Z"

block rolls:
  # Only the last numbers turn: 1 stays the first line.
  for (text, path) in {
    "1 20 30 40 3 1 roll": "M 0 0 L 1 0 L 1 40 L 21 40 L 21 70 Z",
    "1 20 30 40 3 -1 roll": "M 0 0 L 1 0 L 1 30 L 41 30 L 41 50 Z",
    "1 20 30 40 3 4 roll": "M 0 0 L 1 0 L 1 40 L 21 40 L 21 70 Z",
    "1 20 30 40 3 0 roll": "M 0 0 L 1 0 L 1 20 L 31 20 L 31 60 Z",
    "1 20 30 40 0 1 roll": "M 0 0 L 1 0 L 1 20 L 31 20 L 31 60 Z",
  }:
    draws text & " hlineto", path

block hints:
  const Line = " 0 hmoveto 5 hlineto endchar"
  const Path = "M 0 0 L 5 0 Z"
  proc same(text: string) =
    let got = shown(text & Line)
    doAssert got == (Path, false), text & ": " & $got

  for operator in ["hstem", "vstem", "hstemhm", "vstemhm"]:
    same "1 2 3 4 " & operator
  same "dotsection"
  # A bit for each stem, in whole bytes. A wrong count would run mask bytes as a program.
  const Eight = "1 2 1 2 1 2 1 2 1 2 1 2 1 2 1 2 "
  for mask in ["hintmask", "cntrmask"]:
    same "1 2 hstemhm " & mask & " x0E"
    same Eight & "hstemhm " & mask & " x0E"
    same Eight & "hstemhm 1 2 vstemhm " & mask & " x0E0E"
    # The stems before a mask need no operator of their own.
    same Eight & "hstemhm 1 2 " & mask & " x0E0E " & mask & " x0E0E"
    same Eight & "1 2 " & mask & " x0E0E"
    same mask

proc advanceOf(text: string, glyph = 1): float =
  let outline = fontWith(programs(text)).read.outline(glyph)
  doAssert not outline.incomplete, text
  result = round(float64(outline.advance) * 1000, 3)

block widths:
  for operator in [
    "hstem", "vstem", "hstemhm", "vstemhm", "1 2 hintmask x0E", "1 2 cntrmask x0E",
    "rmoveto", "1 hmoveto", "1 vmoveto",
  ]:
    let numbers = if operator[0] == '1': "" else: "1 2 "
    doAssert advanceOf(numbers & operator & " endchar") == 500, operator
    doAssert advanceOf("-50 " & numbers & operator & " endchar") == 550, operator
  doAssert advanceOf("endchar") == 500 and advanceOf("-50 endchar") == 550
  doAssert advanceOf("0 endchar") == 600
  # The rest of the numbers keep their places.
  doAssert shown("-50 10 20 rmoveto 5 hlineto endchar") == ("M 10 20 L 15 20 Z", false)
  doAssert shown("-50 10 vmoveto 5 hlineto endchar") == ("M 0 10 L 5 10 Z", false)
  # A width that is a fraction, and one that comes after a subroutine call.
  doAssert advanceOf("-50.5 endchar") == 549.5
  doAssert shown("9 -107 callsubr endchar", programs("1 hmoveto 5 hlineto return")) ==
    ("M 1 0 L 6 0 Z", false)
  # Only the first operator can have it.
  marked "1 2 hstem -50 1 hmoveto 5 hlineto endchar", "M 1 0 L 6 0 Z"
  doAssert fontWith(programs("1 2 hstem -50 endchar")).read.outline(1).advance == 0.5'f32

block hiddenWidths:
  # Damage hides what the width is based on.
  var parts = fontWith(programs("0 hmoveto 5 hlineto endchar"))
  parts.private.dict = "\xFF" & OpDefaultWidth
  let outline = parts.read.outline(1)
  doAssert outline.advance == 0 and outline.incomplete
  doAssert drawn(outline.path) == "M 0 0 L 5 0 Z"

block subroutines:
  let locals = programs("5 hlineto return", "-107 callsubr 6 vlineto return")
  let globals = programs("7 hlineto return", "-106 callsubr -107 callgsubr return")
  for (text, path) in {
    "-107 callsubr": "M 0 0 L 5 0 Z",
    "-106 callsubr": "M 0 0 L 5 0 L 5 6 Z",
    "-107 callgsubr": "M 0 0 L 7 0 Z",
    "-106 callgsubr": "M 0 0 L 5 0 L 5 6 L 12 6 Z",
    # Numbers stay on the stack through a call.
    "1 2 -107 callsubr": "M 0 0 L 1 0 L 1 2 L 6 2 Z",
  }:
    let got = shown("0 hmoveto " & text & " endchar", locals, globals)
    doAssert got == (path, false), text & ": " & $got
  # The glyph can end inside a subroutine.
  doAssert shown(
    "0 hmoveto -107 callsubr 9 hlineto", programs("5 hlineto endchar 8 hlineto")
  ) == ("M 0 0 L 5 0 Z", false)

block subroutineNumbers:
  # The number that calls subroutine 1 depends on how many there are.
  for (count, number) in {1239: -106, 1240: -1130, 33899: -1130, 33900: -32767}:
    var subrs = newSeq[string](count)
    for subr in subrs.mitems:
      subr = "\x0B"
    subrs[1] = charstring("5 hlineto return")
    let path = ("M 0 0 L 5 0 Z", false)
    doAssert shown("0 hmoveto " & $number & " callsubr endchar", subrs) == path, $count
    doAssert shown("0 hmoveto " & $number & " callgsubr endchar", @[], subrs) == path,
      $count

func chain(depth: int): seq[string] =
  ## Builds subroutines that each call the next one, and the last one draws.
  for i in 1 ..< depth:
    result.add charstring($(i - 107) & " callsubr return")
  result.add charstring("5 hlineto return")

block nestedSubroutines:
  let text = "0 hmoveto -107 callsubr 6 vlineto endchar"
  doAssert shown(text, chain(16)) == ("M 0 0 L 5 0 L 5 6 Z", false)
  marked text, "", chain(17)
  # Depth is given back: many calls one after the other are no nesting.
  doAssert not shown("0 hmoveto " & "-107 callsubr ".repeat(40) & "endchar", chain(16)).incomplete

block endlessPrograms:
  marked "0 hmoveto 9 hlineto -107 callsubr endchar",
    "M 0 0 L 9 0 Z", programs("-107 callsubr return")
  # Sixteen levels of eight calls each would take years.
  var subrs: seq[string] = @[]
  for i in 1 .. 15:
    subrs.add charstring(($(i - 107) & " callsubr ").repeat(8) & "return")
  subrs.add charstring("return")
  marked "0 hmoveto 9 hlineto -107 callsubr endchar", "M 0 0 L 9 0 Z", subrs

block pointLimit:
  # A contour of 1 + 5 * 13107 points has as many as there may be.
  let locals = programs(
    "1 1 ".repeat(5) & "rlineto return", "-107 callsubr ".repeat(100) & "return"
  )
  for (more, incomplete) in {"": false, "1 hlineto": true}:
    let text =
      "0 hmoveto " & "-106 callsubr ".repeat(131) & "-107 callsubr ".repeat(7) & more &
      " endchar"
    let outline = fontWith(programs(text), locals).read.outline(1)
    doAssert outline.path.points.len == 65536 and outline.incomplete == incomplete

block stepLimit:
  # 1048576 numbers and operators, and then two more.
  for (count, incomplete) in {524285: false, 524286: true}:
    let program =
      charstring("-50 0 hmoveto 5 hlineto") & charstring("0 drop").repeat(count) &
      charstring("endchar")
    doAssert shown(fontWith(@[program])) == ("M 0 0 L 5 0 Z", incomplete)

block damagedOperands:
  const Start = "0 hmoveto 9 hlineto "
  const Kept = "M 0 0 L 9 0 Z"
  # Too few numbers: nothing after the operator can be placed.
  for text in [
    "hmoveto", "vmoveto", "1 rmoveto", "1 rcurveline", "1 2 3 4 5 rlinecurve",
    "1 2 3 4 5 6 hflex", "1 2 3 4 5 6 7 8 9 10 11 flex", "1 2 3 4 5 6 7 8 hflex1",
    "1 2 3 4 5 6 7 8 9 10 flex1", "callsubr", "callgsubr", "not", "1 add", "drop",
    "1 put", "get", "1 2 3 ifelse", "dup", "1 exch", "index", "1 1 index", "1 roll",
    "1 2 3 1 roll",
  ]:
    marked Start & text & " 7 hlineto endchar", Kept
  # Numbers that an operator cannot use.
  for text in [
    "1 0 div", "0 0 div", "-4 sqrt", "32767 2 mul", "32767 2 add", "-32767 2 sub",
    "1 32 put", "1 -1 put", "32 get", "-1 get", "0.5 get", "1 2 0.5 index",
    "1 2 -1 1 roll", "1 2 2 0.5 roll", "0.5 callsubr", "0 callsubr", "0 callgsubr",
    "-108 callsubr", "32767 callsubr", "-32768 callgsubr",
  ]:
    marked Start & text & " 7 hlineto endchar", Kept
  # 48 numbers have room, one more does not.
  doAssert shown(Start & "0 ".repeat(48) & "rlineto endchar").incomplete == false
  marked Start & "0 ".repeat(49) & "rlineto endchar", Kept

block surplusOperands:
  # What can be placed is drawn, and the program goes on.
  marked "0 hmoveto 1 2 3 rlineto 7 hlineto endchar", "M 0 0 L 1 2 L 8 2 Z"
  marked "0 hmoveto 1 2 3 4 5 6 7 8 rrcurveto 7 hlineto endchar",
    "M 0 0 C 1 2 4 6 9 12 L 16 12 Z"
  marked "0 hmoveto 1 2 3 4 5 6 7 8 9 rcurveline endchar",
    "M 0 0 C 1 2 4 6 9 12 L 16 20 Z"
  marked "0 hmoveto 1 2 3 1 2 3 4 5 6 rlinecurve endchar",
    "M 0 0 L 1 2 C 4 3 6 6 10 11 Z"
  marked "0 hmoveto 8 8 1 2 3 4 hhcurveto endchar", "M 0 0 C 1 0 3 3 7 3 Z"
  marked "0 hmoveto 8 8 9 1 2 3 4 vvcurveto endchar", "M 0 0 C 9 1 11 4 11 8 Z"
  marked "0 hmoveto 8 8 1 2 3 4 hvcurveto endchar", "M 0 0 C 1 0 3 3 3 7 Z"
  marked "0 hmoveto 8 8 1 2 3 4 9 vhcurveto endchar", "M 0 0 C 0 1 2 4 6 13 Z"
  for text in ["1 hhcurveto", "1 2 3 vhcurveto"]:
    marked "0 hmoveto " & text & " 7 hlineto endchar", "M 0 0 L 7 0 Z"
  marked "0 hmoveto 1 2 3 4 5 6 7 8 hflex endchar",
    "M 0 0 C 1 0 3 3 7 3 C 12 3 18 0 25 0 Z"
  # The size of a flex changes nothing, so it can be missing.
  marked "0 hmoveto 1 2 3 4 5 6 7 8 9 10 11 12 flex endchar",
    "M 0 0 C 1 2 4 6 9 12 C 16 20 25 30 36 42 Z"
  marked "1 2 3 4 rmoveto 5 hlineto endchar", "M 3 4 L 8 4 Z"
  marked "0 hmoveto 5 hlineto 1 2 hmoveto 5 hlineto endchar",
    "M 0 0 L 5 0 Z M 7 0 L 12 0 Z"
  marked "0 hmoveto 5 hlineto 1 2 3 hstem endchar", "M 0 0 L 5 0 Z"
  marked "0 hmoveto 5 hlineto 1 2 3 endchar", "M 0 0 L 5 0 Z"
  marked "0 hmoveto 5 hlineto 1 endchar", "M 0 0 L 5 0 Z"

block reservedOperators:
  # They are passed over with their numbers.
  for code in [
    "x00", "x02", "x09", "x0D", "x0F", "x10", "x11", "x0C01", "x0C11", "x0C26", "x0CFF"
  ]:
    marked "0 hmoveto 5 hlineto 3 " & code & " 6 vlineto endchar", "M 0 0 L 5 0 L 5 6 Z"

block damagedEnds:
  marked "0 hmoveto 5 hlineto", "M 0 0 L 5 0 Z"
  marked "", ""
  doAssert fontWith(programs("")).read.outline(1).advance == 0.5'f32
  marked "0 hmoveto 5 hlineto return 6 vlineto endchar", "M 0 0 L 5 0 Z"
  # Inside a number, an operator of two bytes and a mask.
  for text in ["x1C", "x1C00", "xF7", "xFE", "xFF000000", "x0C"]:
    marked "0 hmoveto 5 hlineto " & text, "M 0 0 L 5 0 Z"
  marked "0 hmoveto 5 hlineto 1 2 hstemhm hintmask", "M 0 0 L 5 0 Z"
  # The same where the program ends the file, and nothing may be read after it.
  for text in ["x1C00", "xF7", "xFE", "xFF000000", "x0C", "1 2 hstemhm hintmask", "5"]:
    var parts = fontWith(programs("0 hmoveto 5 hlineto " & text))
    parts.private = PrivateParts()
    doAssert cffFont(parts).endsWith(parts.charstrings[1])
    doAssert shown(parts) == ("M 0 0 L 5 0 Z", true), text
  # A subroutine without a return goes back at its end.
  marked "0 hmoveto -107 callsubr 6 vlineto endchar",
    "M 0 0 L 5 0 L 5 6 Z", programs("5 hlineto")
  # An empty one returns at once. Before the fix this was missing and the line was dropped.
  doAssert shown("0 hmoveto 5 hlineto -107 callsubr 6 vlineto endchar", programs("")) ==
    ("M 0 0 L 5 0 L 5 6 Z", false)
  doAssert shown(
    "0 hmoveto 5 hlineto -107 callgsubr 6 vlineto endchar", @[], programs("")
  ) == ("M 0 0 L 5 0 L 5 6 Z", false)

proc outlineOf(file: string): Shown =
  let outline = parseCff(file, 100).outline(1)
  result = (drawn(outline.path), outline.incomplete)

proc withDamagedPlace(kind: string): Shown =
  ## A subroutine that is in the list, but whose offsets end before they start.
  let text = "0 hmoveto 5 hlineto -107 " & kind & " 6 vlineto endchar"
  let items = programs("7 hlineto return")
  let subr = cffIndex(items)
  doAssert subr.len > 5 and subr[2] == '\1', kind
  let damaged = subr[0 .. 2] & "\x03\x01" & subr[5 .. ^1]
  let locals =
    if kind == "callsubr":
      items
    else:
      @[]
  let globals =
    if kind == "callgsubr":
      items
    else:
      @[]
  let file = cffFont(fontWith(programs(text), locals, globals))
  doAssert file.count(subr) == 1, kind
  let font = parseCff(file.replace(subr, damaged), 100)
  let place =
    if kind == "callsubr":
      font.localSubr(1, 0)
    else:
      font.globalSubr(0)
  doAssert place.a == 0 and place.len == 0, kind
  result = outlineOf(font.data)

block emptyAndMissingSubroutines:
  # FreeType draws (10, 0) to (30, 0). An empty call returns and marks nothing.
  for kind in ["callsubr", "callgsubr"]:
    let locals =
      if kind == "callsubr":
        programs("")
      else:
        @[]
    let globals =
      if kind == "callgsubr":
        programs("")
      else:
        @[]
    let got = shown("10 hmoveto -107 " & kind & " 20 hlineto endchar", locals, globals)
    doAssert got == ("M 10 0 L 30 0 Z", false), kind & ": " & $got
  # Numbers stay on the stack. Many empty calls are not nesting, and are not damage.
  doAssert shown("0 hmoveto 1 2 -107 callsubr rlineto endchar", programs("")) ==
    ("M 0 0 L 1 2 Z", false)
  doAssert shown(
    "0 hmoveto " & "-107 callsubr ".repeat(20) & "5 hlineto endchar", programs("")
  ) == ("M 0 0 L 5 0 Z", false)
  # One that is missing is still told, local and global.
  doAssert shown("0 hmoveto 5 hlineto -108 callsubr 6 vlineto endchar", programs("")) ==
    ("M 0 0 L 5 0 Z", true)
  doAssert shown(
    "0 hmoveto 5 hlineto -108 callgsubr 6 vlineto endchar", @[], programs("")
  ) == ("M 0 0 L 5 0 Z", true)
  # So is one whose place in the file is damaged. A sound copy of it draws the 7.
  for kind in ["callsubr", "callgsubr"]:
    let text = "0 hmoveto 5 hlineto -107 " & kind & " 6 vlineto endchar"
    let items = programs("7 hlineto return")
    let locals =
      if kind == "callsubr":
        items
      else:
        @[]
    let globals =
      if kind == "callgsubr":
        items
      else:
        @[]
    doAssert shown(text, locals, globals) == ("M 0 0 L 5 0 L 12 0 L 12 6 Z", false),
      kind
    doAssert withDamagedPlace(kind) == ("M 0 0 L 5 0 Z", true), kind

func closed(parts: seq[string]): string =
  if parts.len == 0:
    ""
  else:
    parts.join(" ") & " Z"

func curvePart(x, y: var int, dx1, dy1, dx2, dy2, dx3, dy3: int): string =
  let
    x1 = x + dx1
    y1 = y + dy1
    x2 = x1 + dx2
    y2 = y1 + dy2
    x3 = x2 + dx3
    y3 = y2 + dy3
  x = x3
  y = y3
  result = "C " & $x1 & " " & $y1 & " " & $x2 & " " & $y2 & " " & $x3 & " " & $y3

func linePart(x, y: var int, dx, dy: int): string =
  x += dx
  y += dy
  result = "L " & $x & " " & $y

func foursExpect(count: int, horizontal: bool): Shown =
  ## hhcurveto or vvcurveto. Two numbers are skipped when the count mod 4 is 2 or 3, so
  ## the fourth number of each group is still on the stack.
  var n = newSeq[int](count)
  for i in 0 ..< count:
    n[i] = i + 1
  let skip = if count mod 4 >= 2: 2 else: 0
  var at = skip
  var aside = 0
  if (count - at) mod 4 == 1:
    aside = n[at]
    inc at
  var x = 0
  var y = 0
  var parts: seq[string] = @[]
  while at < count:
    let along = n[at]
    let dx = n[at + 1]
    let dy = n[at + 2]
    let last = n[at + 3]
    let dx1 = if horizontal: along else: aside
    let dy1 = if horizontal: aside else: along
    let dx3 = if horizontal: last else: 0
    let dy3 = if horizontal: 0 else: last
    if parts.len == 0:
      parts.add "M 0 0"
    parts.add curvePart(x, y, dx1, dy1, dx, dy, dx3, dy3)
    aside = 0
    at += 4
  result = (closed(parts), skip > 0 or count < 4)

func curveLineExpect(count: int): Shown =
  ## rcurveline: groups of six, then one line. Too few numbers stop the program.
  if count < 2:
    result = ("", true)
  else:
    let curves = (count - 2) div 6
    var n = newSeq[int](count)
    for i in 0 ..< count:
      n[i] = i + 1
    var x = 0
    var y = 0
    var parts: seq[string] = @[]
    for i in 0 ..< curves:
      let at = 6 * i
      if parts.len == 0:
        parts.add "M 0 0"
      parts.add curvePart(
        x, y, n[at], n[at + 1], n[at + 2], n[at + 3], n[at + 4], n[at + 5]
      )
    if parts.len == 0:
      parts.add "M 0 0"
    parts.add linePart(x, y, n[6 * curves], n[6 * curves + 1])
    result = (closed(parts), 6 * curves + 2 < count)

func lineCurveExpect(count: int): Shown =
  ## rlinecurve: pairs, then one curve. Too few numbers stop the program.
  if count < 6:
    result = ("", true)
  else:
    let lines = (count - 6) div 2
    var n = newSeq[int](count)
    for i in 0 ..< count:
      n[i] = i + 1
    var x = 0
    var y = 0
    var parts: seq[string] = @[]
    for i in 0 ..< lines:
      if parts.len == 0:
        parts.add "M 0 0"
      parts.add linePart(x, y, n[2 * i], n[2 * i + 1])
    let at = 2 * lines
    if parts.len == 0:
      parts.add "M 0 0"
    parts.add curvePart(
      x, y, n[at], n[at + 1], n[at + 2], n[at + 3], n[at + 4], n[at + 5]
    )
    result = (closed(parts), 2 * lines + 6 < count)

func numberList(count: int): string =
  for i in 1 .. count:
    result.add $i & " "

block everyOperandCount:
  # The same result for every count from 0 to 48. A skip of two only when the count mod 4
  # is 2 draws a number that was never pushed for hhcurveto and vvcurveto.
  for count in 0 .. 48:
    let nums = numberList(count)
    let hh = shown("0 hmoveto " & nums & "hhcurveto endchar")
    doAssert hh == foursExpect(count, true), "hhcurveto " & $count & ": " & $hh
    let vv = shown("0 hmoveto " & nums & "vvcurveto endchar")
    doAssert vv == foursExpect(count, false), "vvcurveto " & $count & ": " & $vv
    let curved = shown("0 hmoveto " & nums & "rcurveline endchar")
    doAssert curved == curveLineExpect(count), "rcurveline " & $count & ": " & $curved
    let lined = shown("0 hmoveto " & nums & "rlinecurve endchar")
    doAssert lined == lineCurveExpect(count), "rlinecurve " & $count & ": " & $lined

block accents:
  const Letter = "0 hmoveto 5 hlineto 5 vlineto endchar"
  const Accent = "-50 1 1 rmoveto 2 hlineto 2 vlineto endchar"
  const LetterPath = "M 0 0 L 5 0 L 5 5 Z"
  const AccentPath = "M 11 21 L 13 21 L 13 23 Z"
  proc accented(ending: string, letter = Letter, accent = Accent): Shown =
    shown(fontWith(programs(ending, letter, accent)))

  # B is 66 and the grave accent 193 in the standard encoding.
  doAssert accented("10 20 66 193 endchar") == (AccentPath & " " & LetterPath, false)
  doAssert accented("0 hmoveto 1 hlineto 10 20 66 193 endchar") ==
    ("M 0 0 L 1 0 Z " & AccentPath & " " & LetterPath, false)
  # The width is that of the whole, never that of a part.
  for (text, width) in {"10 20 66 193 endchar": 500.0, "40 10 20 66 193 endchar": 640.0}:
    let outline = fontWith(programs(text, Letter, Accent)).read.outline(1)
    doAssert round(float64(outline.advance) * 1000, 3) == width and
      not outline.incomplete
  # What is missing or damaged does not take the other with it.
  for code in ["66.5", "-190", "322", "0", "67"]:
    doAssert accented("10 20 " & code & " 193 endchar") == (AccentPath, true), code
    doAssert accented("10 20 66 " & code & " endchar") == (LetterPath, true), code
  doAssert accented("10 20 66 193 endchar", accent = "1 1 rmoveto 2 hlineto drop") ==
    ("M 11 21 L 13 21 Z " & LetterPath, true)
  doAssert accented("1 10 20 66 193 endchar", letter = "endchar") == (AccentPath, false)
  doAssert accented("1 2 10 20 66 193 endchar", letter = "endchar") == (
    AccentPath, true
  )
  # A part has no parts, so a glyph that is its own part ends too.
  doAssert accented("10 20 66 193 endchar", letter = "1 hlineto 0 0 193 193 endchar") ==
    (AccentPath & " M 0 0 L 1 0 Z", true)
  doAssert accented("1 hlineto 0 9 65 65 endchar") ==
    ("M 0 0 L 1 0 Z M 0 9 L 1 9 Z M 0 0 L 1 0 Z", true)

block otherPrograms:
  # Programs of type 1 mean other things by the same bytes.
  var parts = fontWith(programs("0 hmoveto 5 hlineto endchar"))
  for (kind, path) in {1: "", 2: "M 0 0 L 5 0 Z", 3: ""}:
    parts.top = number(kind) & OpCharstringType
    doAssert shown(parts) == (path, kind != 2)
    if kind != 2:
      doAssert parts.read.outline(1).advance == 0

block unknownGlyphs:
  let font = fontWith(programs("0 hmoveto 5 hlineto endchar")).read
  for glyph in [2, high(int)]:
    let outline = font.outline(glyph)
    doAssert outline.path.verbs.len == 0 and outline.advance == 0
    doAssert not outline.incomplete

func matrixEntry(numbers: varargs[string]): string =
  for text in numbers:
    result.add real(text)
  result.add OpFontMatrix

block fontMatrices:
  var parts = fontWith(programs("100 10 20 rmoveto 40 hlineto endchar"))
  parts.top = matrixEntry("0.002", "0.001", "0.0005", "0.003", "0.1", "0.2")
  # x is 0.002 x + 0.0005 y + 0.1, and y is 0.001 x + 0.003 y + 0.2, in ems.
  doAssert shown(parts) == ("M 130 270 L 210 310 Z", false), $shown(parts)
  # A width is a distance: the offset of the matrix does not count.
  doAssert abs(parts.read.outline(1).advance - 1.4) < 1e-6

block hugeMatrices:
  # Points past the range of a number are left out, and so is such a width.
  var parts =
    fontWith(programs("0 hmoveto 1 1 rlineto 30000 hlineto 1 vlineto endchar"))
  parts.top = matrixEntry("1E35", "0", "0", "1", "0", "0")
  let outline = parts.read.outline(1)
  doAssert outline.path.points.len == 2 and outline.incomplete
  parts.charstrings[1] = charstring("30000 hmoveto -30000 hlineto endchar")
  doAssert shown(parts) == ("", true)
  parts.charstrings[1] = charstring("30000 0 hmoveto endchar")
  let wide = parts.read.outline(1)
  doAssert wide.advance == 0 and wide.incomplete

block fontByCid:
  # The glyphs 1 and 2 use the first dictionary, 3 and 4 the second with twice the size.
  var parts = cidFont()
  for program in parts.charstrings.mitems:
    program = charstring("100 0 hmoveto -107 callsubr -107 callgsubr endchar")
  parts.globalSubrs = programs("7 vlineto return")
  parts.fontDicts[0].private.subrs = programs("5 hlineto return")
  parts.fontDicts[1].private.subrs = programs("6 hlineto return")
  let font = parts.read
  for (cid, path, advance) in [
    (10, "M 0 0 L 5 0 L 5 7 Z", 0.8'f32),
    (11, "M 0 0 L 5 0 L 5 7 Z", 0.8'f32),
    (12, "M 0 0 L 12 0 L 12 14 Z", 0.2'f32),
    (500, "M 0 0 L 12 0 L 12 14 Z", 0.2'f32),
  ]:
    let outline = font.outline(font.glyphOfCid(cid))
    doAssert drawn(outline.path) == path and outline.advance == advance, $cid
    doAssert not outline.incomplete
  # Its glyphs have no names, so no accent can be found.
  parts.charstrings[1] = charstring("0 hmoveto 5 hlineto 1 2 66 193 endchar")
  doAssert shown(parts) == ("M 0 0 L 5 0 Z", true)

block fontByName:
  let font = fontWith(
    programs("0 hmoveto 5 hlineto endchar", "0 hmoveto 6 hlineto endchar")
  ).read
  doAssert drawn(font.outline(font.glyphOf("B")).path) == "M 0 0 L 6 0 Z"

block fuzzTwin:
  # The same checks as the fuzz target: every seed whole, cut short and with changed bytes.
  var rng = initRand(7)
  for seed in charstringSeeds():
    for size in 0 .. seed.len:
      checkCharstrings(seed.toOpenArrayByte(0, size - 1))
    for _ in 0 ..< 300:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] =
          rng.sample(['\0', '\1', '\x7F', '\x80', '\xFF', char(rng.rand(255))])
      checkCharstrings(damaged.toOpenArrayByte(0, damaged.high))
