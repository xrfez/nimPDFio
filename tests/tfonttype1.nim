## Reads Type 1 fonts that the test builds, sound ones and a table of odd ones.
## Before the module existed, importing it failed. Removing any one check of the modules type1
## and type1scan breaks a case below.
##
## Taking `currentfile eexec` inside a string or a procedure for the real one refused a sound
## font (no glyphs). Taking a name out of a string or a procedure in an encoding array stored
## it as a code: `(see /Euro)` made code 1 Euro, not B.
##
## Taking a `%` inside a string for a comment, in the search for the last eexec, refused a
## sound font. Passing over a `(` or `{` that never ends without a word left the damaged
## encoding untold.
##
## With `parseFloat` in the place of `parseDecimal`, an exponent of 2^64 and more counted as a
## small one: the cases of /FontMatrix fail.
##
## Where Poppler and MuPDF both draw a glyph for an odd font, the case expects that glyph.
## Where both give the font up, it expects what the font still says, and that it is told.

import std/[assertions, random, strutils]
import nimPDFio/[geometry, limits]
import nimPDFio/fonts/type1
import ./fuzz/ffonttype1

const
  NoLimit = 0xFFFF
  Thousandth: Matrix = [0.001, 0, 0, 0.001, 0, 0]
  Codes = "ABCD"
  Filled = "/Encoding 256 array\n0 1 255 {1 index exch /.notdef put} for\n"
  Small = smallFont()

func shown(font: Type1Font): string =
  ## The first letters of the programs at the codes of A to D: "-" when a code has no glyph,
  ## "." when its glyph has no program.
  for code in Codes:
    let program = font.charstring(font.glyphOf(byte(code)))
    result.add if program.len > 0:
      program[0]
    else:
      '.'

func subrs(font: Type1Font): string =
  ## The last letters of the subroutines 0 to 5, "." for none.
  for index in 0 .. 5:
    let program = font.subr(index)
    result.add if program.len > 0:
      program[^1]
    else:
      '.'

proc check(
    row, file, glyphs: string, damaged: openArray[string] = [], subrs = "0123.."
) =
  try:
    let font = parseType1(file, NoLimit)
    doAssert font.shown == glyphs, row & ": glyphs " & font.shown
    doAssert font.subrs == subrs, row & ": subroutines " & font.subrs
    doAssert font.damagedParts == @damaged, row & ": damaged " & $font.damagedParts
  except PdfSyntaxError as error:
    doAssert false, row & ": " & error.msg

proc refused(row, file: string, message = "without CharStrings") =
  var told = "nothing"
  try:
    discard parseType1(file, NoLimit)
  except PdfSyntaxError as error:
    told = error.msg
  doAssert message in told, row & ": refused with " & told

func withPrivate(private: string): string =
  Small.clearText & secondPart(private) & Trailer

func edited(changes: varargs[(string, string)]): string =
  ## The small font with changes in its encrypted part.
  var private = Small.privateText
  for (sub, by) in changes:
    doAssert sub in private, sub
    private = private.replace(sub, by)
  withPrivate(private)

func withEncoding(encoding: string): string =
  var parts = Small
  parts.encoding = encoding
  type1Font(parts)

func bytesOf(program: string): string =
  "6 RD " & programBytes(program)

block soundFont:
  let font = parseType1(type1Font(Small), 5)
  doAssert font.damagedParts.len == 0, $font.damagedParts
  doAssert font.fontName == "Ann" and font.fontMatrix == Thousandth
  doAssert [font.xMin, font.yMin, font.xMax, font.yMax] == [-50.0, -200, 1000, 900.5]
  doAssert font.glyphCount == 5
  for glyph, name in [".notdef", "A", "B", "C", "D"]:
    doAssert font.glyphName(glyph) == name and font.glyphOf(name) == glyph
  doAssert font.charstring(0) == "--" and font.charstring(2) == "BB"
  doAssert font.subr(3) == "s3"
  doAssert font.glyphOf(byte('C')) == 3 and font.glyphOf(byte('E')) == 0
  for name in ["", "AA", "E", ".notde"]:
    doAssert font.glyphOf(name) == 0
  for glyph in [5, high(int)]:
    doAssert font.glyphName(glyph) == "" and font.charstring(glyph) == ""
  for index in [-1, 4, high(int), low(int)]:
    doAssert font.subr(index) == ""

block glyphLimit:
  proc isLimited(parts: Type1Parts, limit: int): bool =
    try:
      discard parseType1(type1Font(parts), limit)
    except PdfLimitError as error:
      result = error.limit == "maxGlyphs"

  doAssert Small.isLimited(4) and not Small.isLimited(5)
  var parts = Small
  parts.glyphs.setLen 1 # Only .notdef.
  doAssert parts.isLimited(0) and not parts.isLimited(1)

block numberOfNotdef:
  var parts = Small
  parts.glyphs = parts.glyphs[1 .. ^1] & parts.glyphs[0]
  let last = parseType1(type1Font(parts), NoLimit)
  doAssert last.glyphName(0) == ".notdef" and last.charstring(0) == "--"
  doAssert last.glyphCount == 5 and last.damagedParts.len == 0
  parts.glyphs.setLen 4
  let none = parseType1(type1Font(parts), NoLimit)
  doAssert none.glyphName(0) == ".notdef" and none.charstring(0) == ""
  doAssert none.glyphCount == 5 and none.damagedParts == @["CharStrings"]

block formsOfTheFile:
  let clear = Small.clearText
  let second = secondPart(Small.privateText)
  let hex = hexLines(second)
  check "no trailer", clear & second, "ABCD"
  check "zeros missing", clear & second & "000\ncleartomark\n", "ABCD"
  check "no cleartomark", clear & second & repeat('0', 512), "ABCD"
  check "hexadecimal", clear & hex & Trailer, "ABCD"
  check "hexadecimal, small letters", clear & hex.toLowerAscii & Trailer, "ABCD"
  check "hexadecimal, no trailer", clear & hex, "ABCD"
  check "hexadecimal in odd lines",
    clear & hex[0 .. 7] & " \t\r\n" & hex[8 .. ^1].replace("\n", "\r\n "), "ABCD"
  # The second part has four bytes before its text.
  let cut = Small.privateText.find("/C ") + 4
  check "hexadecimal with a wrong digit",
    clear & hexLines(second[0 ..< cut]) & "x" & hexLines(second[cut .. ^1]),
    "AB--",
    ["CharStrings"]
  for blanks in [" ", "\r", "\r\n", "\n\n", "   \n", " \r", "\t"]:
    check "blanks after eexec: " & escape(blanks),
      clear[0 .. ^2] & blanks & second & Trailer, "ABCD"
  check "blank before eexec",
    clear.replace("currentfile eexec", "currentfile\r\n eexec") & second, "ABCD"
  check "eexec in a comment and a string",
    "% currentfile eexec here\n/N (or eexec here) def\n" & clear & second, "ABCD"
  check "string before eexec",
    "/Notice (see currentfile eexec below) readonly def\n" & clear & second, "ABCD"
  check "procedure before eexec",
    "/P {currentfile eexec} def\n" & clear & second, "ABCD"
  check "nested parentheses before eexec",
    "/Notice ((see currentfile eexec below)) readonly def\n" & clear & second, "ABCD"
  check "procedure around a string before eexec",
    "/P {(currentfile eexec)} def\n" & clear & second, "ABCD"
  # A group that never ends must not hide the real pair: the search goes on.
  check "unclosed string before eexec", "(see below\n" & clear & second, "ABCD"
  check "unclosed procedure before eexec", "{see below\n" & clear & second, "ABCD"
  # The rest of the line is no comment.
  for entry in ["/N (100% sure) def ", "/P {(100% sure) pop} def "]:
    check "percent sign in " & entry,
      clear.replace(Eexec, entry & Eexec) & second, "ABCD"
  check "no first line", clear.substr(clear.find('\n') + 1) & second, "ABCD"
  refused "no blank after eexec", clear[0 .. ^2] & second, "without eexec"
  refused "second part not encrypted", clear & Small.privateText
  refused "no eexec", clear.replace("eexec", "") & second, "without eexec"
  refused "eexec alone", clear.replace("currentfile", "") & second, "without eexec"
  refused "empty", "", "without eexec"
  refused "nothing after eexec", clear
  refused "three digits after eexec", clear & "ABC"

block segments:
  let clear = Small.clearText
  let second = secondPart(Small.privateText)
  let last = segment('\1', Trailer) & "\x80\3"
  let sound = segment('\1', clear) & segment('\2', second) & last
  check "segments", sound, "ABCD"
  check "bytes after the last segment", sound & "more", "ABCD"
  check "no end", sound[0 .. ^3], "ABCD"
  check "no last segment", segment('\1', clear) & segment('\2', second), "ABCD"
  check "second part in two segments",
    segment('\1', clear) & segment('\2', second[0 .. 99]) &
      segment('\2', second[100 .. ^1]) & last,
    "ABCD"
  check "hexadecimal segment",
    segment('\1', clear & hexLines(second) & Trailer) & "\x80\3", "ABCD"
  for off in [-10, 10]:
    check "first length off by " & $off,
      segment('\1', clear, clear.len + off) & segment('\2', second) & last,
      "ABCD",
      ["segments"]
  for length in [100, second.len + 100, 0xFFFFFFFF]:
    check "second length " & $length,
      segment('\1', clear) & segment('\2', second, length) & last, "ABCD", ["segments"]
  check "a header cut short",
    segment('\1', clear) & segment('\2', second) & "\x80\1\5", "ABCD", ["segments"]
  # In a file without segments the bytes 80 01 after eexec belong to the font.
  let plain = encrypted("\x59\x13ab" & Small.privateText, 55665)
  doAssert plain.startsWith("\x80\1")
  check "no segments", clear & plain, "ABCD"

block leadBytes:
  for (stated, lead) in [(0, 0), (1, 1), (4, 4), (9, 9), (-1, -1), (-3, -1)]:
    var parts = Small
    parts.privateStart = "/lenIV " & $stated & " def\n"
    parts.leadBytes = lead
    check "lenIV " & $stated, type1Font(parts), "ABCD"
    parts.privateStart = "/lenIV 7 def\n" & parts.privateStart
    check "lenIV twice, then " & $stated, type1Font(parts), "ABCD"
  check "lenIV 4.0", edited(("/password", "/lenIV 4.0 def /password")), "ABCD"
  check "lenIV is no number",
    edited(("/password", "/lenIV x def /password")), "ABCD", ["lenIV"]
  for number in ["99999999999", repeat('9', 40), "1e300"]:
    refused "lenIV " & number,
      edited(("/password", "/lenIV " & number & " def /password"))
  check "a program shorter than lenIV",
    edited(("/B " & bytesOf("BB"), "/B 3 RD abc")), "A.CD", ["CharStrings"]
  check "a program with nothing in it",
    edited(("/B " & bytesOf("BB"), "/B 4 RD abcd")), "A.CD", ["CharStrings"]
  check "a subroutine shorter than lenIV",
    edited(("dup 1 " & bytesOf("s1"), "dup 1 3 RD abc")), "ABCD", ["Subrs"], "0.23.."
  check "a subroutine with nothing in it",
    edited(("dup 1 " & bytesOf("s1"), "dup 1 4 RD abcd")), "ABCD", [], "0.23.."

block wordsAroundPrograms:
  for (rd, nd, np) in [
    ("-|", "|-", "|"),
    ("xx", "yy", "zz"),
    ("RD", "noaccess def", "noaccess put"),
    ("RD", "def", "put"),
    ("RD", "readonly def", "readonly put"),
  ]:
    var parts = Small
    (parts.rd, parts.nd, parts.np) = (rd, nd, np)
    check rd & " " & nd, type1Font(parts), "ABCD"
  check "line end after RD", edited((" RD ", " RD\n")), "ABCD"
  check "odd blanks and a comment",
    edited(("/B 6", "% /X 6 RD ab\r/B\n  6"), ("dup 1 6", "dup\t1\r\n6")), "ABCD"
  var parts = Small
  parts.np = ""
  check "no NP", type1Font(parts), "ABCD", ["Subrs"]
  parts = Small
  parts.nd = ""
  check "no ND", type1Font(parts), "ABCD", ["CharStrings"]
  parts.glyphs.setLen 1
  check "no ND after the only glyph", type1Font(parts), "----", ["CharStrings"]

block subroutines:
  func withSubrs(subrs: openArray[(int, string)], head = "/Subrs 4 array\n"): string =
    var parts = Small
    parts.subrs.setLen 0
    for (index, program) in subrs:
      parts.subrs.add (index, program)
    parts.subrsHead = head
    type1Font(parts)

  let some = @[(0, "s0"), (3, "s3")]
  check "gaps", withSubrs(some), "ABCD", [], "0..3.."
  for count in ["9", "1000000", "1099511627776"]:
    check "count " & count,
      withSubrs(some, "/Subrs " & count & " array\n"), "ABCD", [], "0..3.."
  for count in ["3", "0", "-1"]:
    check "count " & count,
      withSubrs(some, "/Subrs " & count & " array\n"), "ABCD", ["Subrs"], "0..3.."
  check "a number twice", withSubrs({1: "s1", 1: "s2"}), "ABCD", [], ".2...."
  check "numbers out of order", withSubrs({3: "s3", 0: "s0"}), "ABCD", [], "0..3.."
  check "a negative number", withSubrs({-1: "s1", 0: "s0"}), "ABCD", ["Subrs"], "0....."
  let far =
    parseType1(withSubrs({65535: "s1", 65536: "s2"}, "/Subrs 99999 array\n"), NoLimit)
  doAssert far.subr(65535) == "s1" and far.subr(65536) == ""
  check "none", withSubrs([], "/Subrs [] def\n"), "ABCD", [], "......"
  check "a number with a base", edited(("dup 3 6", "dup 8#3 6")), "ABCD"

  var other = Small
  other.subrs = @[(0, "t5"), (3, "t4")]
  let private = Small.privateText
  let place = "2 index /CharStrings"
  check "two lists", edited((place, other.subrsText & place)), "ABCD", ["Subrs"]
  check "a list after the glyphs",
    withPrivate(private.replace(Small.subrsText, "") & Small.subrsText), "ABCD"
  check "an empty list after the first",
    edited((place, "/Subrs 0 array ND " & place)), "ABCD"
  let program = "dup 5 " & bytesOf("s5")
  check "in a procedure and a string",
    edited(
      (
        "/password",
        "/X {/Subrs 9 array " & program & "} def (/Subrs 9 array " & program &
          ") pop /password",
      )
    ),
    "ABCD"
  check "asked for",
    edited(("/password", "dup /Subrs known pop dup /Subrs 1 get dup pop pop /password")),
    "ABCD"

  # Damage loses the subroutine that has it, and tells.
  check "no dup", edited(("dup 1 6", "1 6")), "ABCD", ["Subrs"], "0.23.."
  check "no number", edited(("dup 1 6", "dup x 6")), "ABCD", ["Subrs"], "0.23.."
  for length in ["99999", "-6", "-60", "x"]:
    check "length " & length,
      edited(("dup 1 6", "dup 1 " & length)), "ABCD", ["Subrs"], "0.23.."
  check "a number twice, the second time cut",
    edited(("dup 2 6", "dup 1 99999")), "ABCD", ["Subrs"], "01.3.."
  check "a list cut at its end",
    Small.clearText &
      secondPart(
        private.replace(Small.subrsText, "") & Small.subrsText[0 .. ^(1 + "ND\n".len)]
      ),
    "ABCD",
    ["Subrs"]
  let short = parseType1(edited(("dup 1 6", "dup 1 5")), NoLimit)
  doAssert short.subr(1) == "s" and short.subr(2) == "s2" and short.subr(3) == "s3"
  doAssert short.damagedParts == @["Subrs"]
  let long = parseType1(edited(("dup 1 6", "dup 1 9")), NoLimit)
  doAssert long.subr(1).startsWith("s1") and long.subr(2) == "s2"
  doAssert long.damagedParts == @["Subrs"] and long.shown == "ABCD"

block glyphs:
  for count in ["9", "1000000", "1099511627776"]:
    check "count " & count, edited(("5 dict", count & " dict")), "ABCD"
  for count in ["4", "0", "-1"]:
    check "count " & count, edited(("5 dict", count & " dict")), "ABCD", ["CharStrings"]
  refused "no count", edited(("5 dict", "dict"))
  check "another way to begin",
    edited(("5 dict dup begin", "5 dict def Private begin CharStrings begin")), "ABCD"
  block glyphTwice:
    var parts = Small
    parts.charstringsHead = "/CharStrings 7 dict dup begin\n"
    parts.glyphs.add ("A", "XX")
    check "a glyph twice", type1Font(parts), "ABCD", ["CharStrings"]
    let font = parseType1(type1Font(parts), NoLimit)
    doAssert font.glyphCount == 6 and font.glyphName(5) == "A"
    doAssert font.charstring(5) == "XX"
    parts.glyphs[^1].name = ".notdef"
    let other = parseType1(type1Font(parts), NoLimit)
    doAssert other.charstring(0) == "--" and other.charstring(5) == "XX"
    doAssert other.damagedParts == @["CharStrings"]
  var other = Small
  for glyph in other.glyphs.mitems:
    glyph.program = "XX"
  other.subrsHead = ""
  other.subrs.setLen 0
  let private = Small.privateText
  check "two lists", withPrivate(private & other.privateText), "ABCD", ["CharStrings"]
  doAssert parseType1(withPrivate(private & other.privateText), NoLimit).glyphCount == 5
  other.glyphs.setLen 0
  check "an empty list first",
    edited(("2 index /CharStrings", other.charstringsText & "/CharStrings")), "ABCD"
  check "an empty list last", withPrivate(private & other.charstringsText), "ABCD"
  check "asked for",
    edited(
      (
        "/password",
        "dup /CharStrings get dup /CharStrings 9 get pop /X {/CharStrings 3 dict} def /password",
      )
    ),
    "ABCD"
  check "a glyph named end", edited(("/B 6", "/end 6")), "A-CD"
  check "a key among the glyphs",
    edited(("/B 6", "/B 0 def /B 6")), "ABCD", ["CharStrings"]
  check "no end",
    withPrivate(private[0 ..< private.find("end\nend\n")]), "ABCD", ["CharStrings"]
  refused "none at all", edited(("/CharStrings", "/Others"))

  # Damage loses the glyph that has it, and tells.
  check "no length", edited(("/B 6", "/B x")), "A-CD", ["CharStrings"]
  check "no program after a length",
    edited(("/B 6", "/X 6 /B 6")), "ABCD", ["CharStrings"]
  for length in ["99999", "-6", "-60"]:
    check "length " & length, edited(("/B 6", "/B " & length)), "A.CD", ["CharStrings"]
  check "length too long", edited(("/B 6", "/B 9")), "ABCD", ["CharStrings"]
  check "length too short", edited(("/B 6", "/B 5")), "ABCD", ["CharStrings"]

block builtInEncoding:
  for (codes, glyphs) in [
    ("dup 65 /B put dup 66 /A put\nreadonly def", "BA--"),
    ("dup  65/B  put dup\n66\n/A\nput\tdup 68 /C put def", "BA-C"),
    ("dup 8#101 /B put dup 16#42 /A put dup 36#1V /C put def", "BAC-"),
    ("dup 0065 /B put dup +66 /A put def", "BA--"),
    ("dup 65 /B put dup 65 /A put def", "A---"),
    ("dup 65 /B put % dup 66 /A put\ndup 67 /A put def", "B-A-"),
    ("dup 65 /Q put dup 66 /A put def", "-A--"),
    ("def", "----"),
  ]:
    check codes, withEncoding(Filled & codes & "\n"), glyphs
  for (codes, glyphs) in [
    ("dup 8#9 /A put dup 40#1 /A put dup 8#1#1 /A put dup 65 /B put def", "B---"),
    ("dup 256 /B put dup -1 /A put dup 65 /B put def", "B---"),
    ("dup 65.0 /B put dup 66 /A put def", "-A--"),
    ("dup /B put dup 66 put dup 67 /A put def", "--A-"),
    ("dup 65 (B) put dup <42> /A put dup 67 /A put def", "--A-"),
    ("dup 65 /B dup 66 /A put def", "BA--"),
    ("dup65 /B put dup 66 /A put def", "-A--"),
    ("dup dup 65 /B put def", "B---"),
    ("dup 40#1P /A put dup 66 /B put def", "-B--"),
    ("dup 8#2#1000001 /A put dup +8#101 /A put dup 66 /B put def", "-B--"),
    ("dup 65 dup 66 /A put def", "-A--"),
    ("] dup 65 /B put def", "B---"),
    ("(x) dup 65 /B put def", "B---"),
    ("dup 65 /B put", "B---"),
  ]:
    check codes, withEncoding(Filled & codes & "\n"), glyphs, ["Encoding"]
  check "a short array",
    withEncoding("/Encoding 66 array dup 65 /B put dup 66 /A put def\n"),
    "B---",
    ["Encoding"]
  check "a long array", withEncoding("/Encoding 999 array dup 65 /B put def\n"), "B---"
  check "a code past the bytes",
    withEncoding("/Encoding 999 array dup 500 /A put dup 65 /B put def\n"),
    "B---",
    ["Encoding"]

  let empty = repeat("/.notdef", 65)
  check "list", withEncoding("/Encoding [" & empty & " /B /A ] readonly def\n"), "BA--"
  check "list without blanks", withEncoding("/Encoding[" & empty & "/B/A]def\n"), "BA--"
  check "list with too many names",
    withEncoding("/Encoding[" & empty & "/B" & repeat("/A", 300) & "]def\n"),
    "BAAA",
    ["Encoding"]
  check "list with a number",
    withEncoding("/Encoding[" & empty & "/B 1 /A]def\n"), "BA--", ["Encoding"]
  check "list without an end",
    withEncoding("/Encoding[" & empty & "/B def /X /A def\n"), "B---", ["Encoding"]
  check "a brace that never ends",
    withEncoding(Filled & "{ dup 65 /B put dup 66 /A put def\n"), "BA--", ["Encoding"]
  check "list in braces",
    withEncoding("/Encoding {" & empty & "/B/A} def\n"), "ABCD", ["Encoding"]
  check "none", withEncoding(""), "ABCD", ["Encoding"]
  check "unknown", withEncoding("/Encoding OwnEncoding def\n"), "ABCD", ["Encoding"]
  check "Expert", withEncoding("/Encoding ExpertEncoding def\n"), "----"

  let own = Filled & "dup 65 /B put def\n"
  let standard = "/Encoding StandardEncoding def\n"
  check "own, then standard", withEncoding(own & standard), "ABCD"
  check "standard, then own", withEncoding(standard & own), "B---"
  check "own twice", withEncoding(own & Filled & "dup 66 /A put def\n"), "-A--"
  check "list after own", withEncoding(own & "/Encoding[/A]def\n"), "----"
  for text in ["", "\\) ", "() ", "(\\() "]:
    check "in a string after " & text,
      withEncoding(own & "/N (" & text & "/Encoding StandardEncoding def) def\n"),
      "B---"
  check "in a comment", withEncoding(own & "% /Encoding StandardEncoding def\n"), "B---"
  check "in a procedure",
    withEncoding(own & "/P {{} (}) /Encoding StandardEncoding def} def\n"), "B---"
  check "in nested parentheses",
    withEncoding(own & "/N ((/Encoding StandardEncoding def)) def\n"), "B---"

  # A name inside a string or a procedure is not a code. Code 1 is B, not Euro.
  proc nameAt(
      encoding: string, code: int, want: string, damaged: openArray[string] = []
  ) =
    var parts = Small
    parts.glyphs.add ("Euro", "EE")
    parts.charstringsHead = parts.charstringsHead.replace("5 dict", "6 dict")
    parts.encoding = encoding
    let font = parseType1(type1Font(parts), NoLimit)
    let got = font.glyphName(font.glyphOf(byte(code)))
    doAssert got == want, encoding & ": code " & $code & " is " & got
    doAssert font.damagedParts == @damaged, encoding & ": " & $font.damagedParts

  let listed = "/Encoding [/.notdef "
  nameAt(listed & "(see /Euro) /B] def\n", 1, "B")
  nameAt(listed & "{/Euro} /B] def\n", 1, "B")
  nameAt(listed & "(see (/Euro)) /B] def\n", 1, "B")
  nameAt(listed & "(see \\) /Euro) /B] def\n", 1, "B")
  nameAt(listed & "(see ]) /B] def\n", 1, "B")
  nameAt(listed & "{]} /B] def\n", 1, "B")
  nameAt(listed & "% /Euro\n/B] def\n", 1, "B")
  # One that never ends hides no name, and is told.
  nameAt(listed & "{/Euro /B] def\n", 1, "Euro", ["Encoding"])
  nameAt(listed & "{/Euro /B] def\n", 2, "B", ["Encoding"])
  nameAt(listed & "( /B] def\n", 1, "B", ["Encoding"])

block namesOfKnownEncodings:
  func has(encoding: string, code: int, name: string): bool =
    var parts = Small
    parts.encoding = "/Encoding " & encoding & " def\n"
    parts.glyphs.add (name, "XX")
    parseType1(type1Font(parts), NoLimit).glyphOf(byte(code)) == 5

  doAssert has("StandardEncoding", 0xE9, "Oslash")
  doAssert has("StandardEncoding", 0x2D, "hyphen")
  doAssert has("ISOLatin1Encoding", 0xE9, "eacute")
  doAssert has("ISOLatin1Encoding", 0x2D, "minus")
  doAssert has("ISOLatin1Encoding", 0xAD, "hyphen")
  doAssert has("ISOLatin1Encoding", 0x9A, "ring")
  doAssert not has("ISOLatin1Encoding", 0x80, "Euro")
  doAssert has("ExpertEncoding", 0x30, "zerooldstyle")

block codeNames:
  # Taking the name from the glyph lost those that the font has no glyph for.
  let own = parseType1(
    withEncoding(Filled & "dup 65 /Q put dup 66 /A put\nreadonly def\n"), NoLimit
  )
  doAssert own.codeName(65) == "Q" and own.codeName(66) == "A"
  doAssert own.codeName(67) == "" and own.codeName(255) == ""
  let standard = parseType1(type1Font(Small), NoLimit)
  doAssert standard.codeName(32) == "space" and standard.codeName(0) == ""

block cutPrograms:
  let file = type1Font(Small)
  let clear = Small.clearText
  let lastProgram = bytesOf("DD")
  let past = clear.len + 4 + Small.privateText.rfind(lastProgram) + lastProgram.len
    # 4 lead bytes
  var told = 0
  for length in clear.len ..< past:
    try:
      doAssert parseType1(file[0 ..< length], NoLimit).isCut, $length
      inc told
    except PdfSyntaxError:
      discard # nothing is left of the programs
  doAssert told > 0
  for length in past .. file.len:
    doAssert not parseType1(file[0 ..< length], NoLimit).isCut, $length
  # A dictionary with more room than glyphs is no sign of a cut.
  doAssert not parseType1(edited(("/CharStrings 5", "/CharStrings 9")), NoLimit).isCut
  # The first list counts, and is whole.
  let twice = Small.privateText & Small.charstringsText[0 .. ^60]
  doAssert not parseType1(withPrivate(twice)[0 .. ^Trailer.len], NoLimit).isCut

block clearKeys:
  proc read(sub, by: string, damaged: varargs[string]): Type1Font =
    doAssert sub in Small.clearText, sub
    let clear = Small.clearText.replace(sub, by)
    result = parseType1(clear & secondPart(Small.privateText), NoLimit)
    doAssert result.damagedParts == @damaged, by & ": " & $result.damagedParts

  for (text, matrix) in [
    ("[0.002 0 0.0003 -.002 1 2.]", [0.002, 0, 0.0003, -0.002, 1, 2]),
    ("{1e-3 0 0 1E-3 0 0}", Thousandth),
    ("[1 0 0 1 0 0]", IdentityMatrix),
    # In 64 bits the exponents are 1, 2 and 2.
    (
      "[1 1e-18446744073709551617 0E18446744073709551618 1 1e0000000000000000000002 0]",
      [1.0, 0, 0, 1, 100, 0],
    ),
  ]:
    doAssert read(Small.matrix, "/FontMatrix" & text & "def\n").fontMatrix == matrix,
      text
  for text in [
    "", "[0.002 0 0 0.002 0]", "[0 0 0 0.002 0 0]", "[a 0 0 0.002 0 0]",
    "[0.002 0 0 0.002 0 0", "[0.002 0 0 0.002 nan 0]", "[2 0 0 2 1e999 0]", "[]", "get",
    "[2 0 0 2 1e18446744073709551618 0]", "[2 0 0 2 1e999999999999999999999999999999 0]",
  ]:
    let font = read(Small.matrix, "/FontMatrix " & text & " def\n", "FontMatrix")
    doAssert font.fontMatrix == Thousandth, text
  let twice = Small.matrix.replace("0.001", "0.002")
  for text in [
    twice.replace("0 0]", "0 0 7]"),
    Small.matrix & twice,
    twice & "/FontMatrix [0 0 0 0 0 0] def\n",
  ]:
    doAssert read(Small.matrix, text, "FontMatrix").fontMatrix[0] == 0.002, text

  for text in [
    "", "/FontBBox {1 2 3} def\n", "/FontBBox {1 2 3 x} def\n",
    "/FontBBox {1 2 3 1e999} def\n", "/FontBBox {1 2 3 nan} def\n",
    "/FontBBox {1 2 3 4.5.6} def\n",
  ]:
    let font = read(Small.box, text, "FontBBox")
    doAssert [font.xMin, font.yMin, font.xMax, font.yMax] == [0.0, 0, 0, 0], text
  doAssert read(Small.box, "/FontBBox [1 2 3 4 5] def\n", "FontBBox").yMax == 4
  let blend = "/Blend 3 dict dup begin /FontBBox{{1 2}{3 4}{5 6}{7 8}}def end def\n"
  doAssert read(Small.box, Small.box & blend).yMax == 900.5
  # A key in a string, nested parentheses, a procedure or a comment is not the font's.
  for hidden in [
    "/N (/FontMatrix [2 0 0 2 0 0] def) def\n",
    "/N ((/FontMatrix [2 0 0 2 0 0] def)) def\n",
    "/N {/FontMatrix [2 0 0 2 0 0] def} def\n", "% /FontMatrix [2 0 0 2 0 0] def\n",
  ]:
    doAssert read(Small.matrix, Small.matrix & hidden).fontMatrix[0] == 0.001, hidden
  for hidden in [
    "/N (/FontBBox [1 2 3 4] def) def\n", "/N ((/FontBBox [1 2 3 4] def)) def\n",
    "/N {/FontBBox [1 2 3 4] def} def\n", "% /FontBBox [1 2 3 4] def\n",
  ]:
    doAssert read(Small.box, Small.box & hidden).yMax == 900.5, hidden

  for text in ["", "/FontName (Ann) def\n", "/FontName / def\n"]:
    doAssert read(Small.fontName, text, "FontName").fontName == "", text
  # A string or a procedure without an end hides nothing.
  for text in ["/N (a ", "/N {a ", "/N {(a "]:
    let font = read(Small.fontName, text & Small.fontName)
    doAssert font.fontName == "Ann", text
    # Nor does an end that stands in the second part, and procedures there are passed over.
    let clear = Small.clearText.replace(Small.fontName, text & Small.fontName)
    let procedure = "/X {/Subrs 9 array dup 5 " & bytesOf("s5") & "} def /password"
    let private = Small.privateText.replace("/password", procedure)
    check text,
      clear & secondPart(private) & repeat(')', 900) & repeat('}', 900), "ABCD"

block cutFonts:
  # Whatever is cut off, the font is refused or tells of what it lost.
  let private = Small.privateText
  let clear = Small.clearText
  proc past(name: string): int =
    ## Where the program of a glyph ends.
    let head = "/" & name & " 6 RD "
    private.find(head) + head.len + 6

  let whole = private.find("end\nend\n") + 3
  for size in 0 .. private.len:
    let file = clear & secondPart(private[0 ..< size])
    if size < past(".notdef"):
      refused "cut at " & $size, file
    elif size < whole:
      let font = parseType1(file, NoLimit)
      doAssert font.damagedParts == @["CharStrings"], $size
      for i, name in Codes:
        doAssert (font.shown[i] == name) == (size >= past($name)), $size
    else:
      check "cut at " & $size, file, "ABCD"
  for size in 0 ..< clear.len - 1:
    refused "cut at " & $size, clear[0 ..< size], "without eexec"

block timeInStepWithTheData:
  # Every byte is looked at a fixed number of times. Otherwise this takes many minutes.
  for opening in [
    "(", "{", "[", "<", "{(", "/", "/a % ", "/Subrs 9 array ", "/CharStrings 9 dict ",
    "/Encoding 9 array ", "/FontBBox {",
  ]:
    let much = repeat(opening, 400_000 div opening.len) & "\n"
    let clear = Small.clearText.replace(Eexec, much & Eexec)
    let private = Small.privateText.replace("/password", much & "/password")
    try:
      discard parseType1(clear & secondPart(private), NoLimit)
    except PdfSyntaxError:
      discard

block changedBytes:
  # Any bytes are refused with an error of the library, or answer all questions.
  var random = initRand(7)
  for seed in type1Seeds():
    checkType1Font(seed.toOpenArrayByte(0, seed.high))
    for _ in 1 .. 300:
      var file = seed
      for _ in 0 .. random.rand(3):
        file[random.rand(file.high)] = char(random.rand(255))
      if random.rand(3) == 0:
        file.setLen random.rand(file.len)
      checkType1Font(file.toOpenArrayByte(0, file.high))
