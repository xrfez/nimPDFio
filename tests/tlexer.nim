## Before the lexer existed, importing it failed. Removing its cursor, token length,
## numeric conversion, delimiter, string termination, or byte validation checks breaks these cases.
## So does counting the vertical tab as white space, raising for an integer outside int64, or
## leaving its token unmarked. A name with `#00` was refused, and its token must be marked.

import std/[assertions, strutils]
import nimPDFio/[lexer, limits, objects]

proc token(s: string, options = PdfLimits()): PdfToken =
  var pos = 0
  result = nextToken(s.toOpenArrayByte(0, s.high), pos, options)
  doAssert pos == s.len

template syntaxAt(s: string, expected: int) =
  block:
    let input = s
    var pos = 0
    try:
      discard nextToken(input.toOpenArrayByte(0, input.high), pos)
      doAssert false, "expected lexer syntax error for " & input.escape
    except PdfSyntaxError as error:
      doAssert error.offset == expected, error.msg
      doAssert pos == 0

template limitIs(s: string, options: PdfLimits, expected: string) =
  block:
    let input = s
    var pos = 0
    try:
      discard nextToken(input.toOpenArrayByte(0, input.high), pos, options)
      doAssert false, "expected lexer limit " & expected
    except PdfLimitError as error:
      doAssert error.limit == expected, error.msg
      doAssert pos == 0

block triviaAndOffsets:
  let s = "x\0\t\f \r\n% ignored\r% ignored\n% ignored\r\n+5 obj% end"
  var pos = 1
  let number = nextToken(s.toOpenArrayByte(0, s.high), pos)
  doAssert number.kind == tkInteger and number.intVal == 5
  doAssert number.offset == s.find("+5") and pos == number.offset + 2
  let keyword = nextToken(s.toOpenArrayByte(0, s.high), pos)
  doAssert keyword.kind == tkKeyword and keyword.text == "obj"
  doAssert nextToken(s.toOpenArrayByte(0, s.high), pos).kind == tkEof
  doAssert pos == s.len

block numbers:
  doAssert token("--5").intVal == -5
  doAssert token(".5").realVal == 0.5
  doAssert token("5.").realVal == 5.0
  doAssert token("-9223372036854775808").intVal == low(int64)
  doAssert token("9223372036854775807").intVal == high(int64)
  for s in ["1e3", "1_2", ".", "++5", "--"]:
    syntaxAt(s, 0)

block integersOutsideInt64:
  for (s, expected) in {
    "9223372036854775808": 9223372036854775808.0,
    "-9223372036854775809": -9223372036854775809.0,
    "--99999999999999999999": -1e20,
    "+99999999999999999999": 1e20,
  }:
    let number = token(s)
    doAssert number.kind == tkReal and number.realVal == expected, s
    doAssert number.beyondInt64, s
  for s in ["99999999999999999999.", "9223372036854775807", "0.5"]:
    doAssert not token(s).beyondInt64, s

block verticalTab:
  # ISO 32000-1, table 1, does not list it as white space.
  doAssert token("/a\vb").text == "a\vb"
  doAssert token("null\v").text == "null\v"
  syntaxAt("1\v", 0)
  syntaxAt("<4\v1>", 2)

block stringsAndNames:
  doAssert token(r"(\n\r\t\b\f\(\)\\\q\1\12\123\400)").text == "\n\r\t\b\f()\\q\1\10S\0"
  doAssert token("(a\rb\nc\r\nd\\\re\\\nf\\\r\ng(h)i)").text == "a\nb\nc\ndefg(h)i"
  doAssert token("<4\t1 \r\n4>").text == "A@"
  doAssert token("<>").text == ""
  doAssert token("/a#23#2f#FF#xx#7#").text == "a#/\xFF#xx#7#"
  doAssert token("/").text == ""
  doAssert token("/#F").text == "#F"
  doAssert token("/#1x").text == "#1x"
  for (s, name, hasNul) in [
    ("/x#00", "x\0", true),
    ("/#00#41", "\0A", true),
    ("/x#0", "x#0", false),
    ("/x#30", "x0", false),
  ]:
    doAssert token(s).text == name and token(s).nulInName == hasNul, s
  syntaxAt("<4z>", 2)
  syntaxAt("<1", 2)
  syntaxAt("(a(b)", 5)
  syntaxAt("(\\", 2)
  for s in [">", ")", "{", "}"]:
    syntaxAt(s, 0)

block limits:
  doAssert token("/#41", PdfLimits(maxNameBytes: 1)).text == "A"
  doAssert token("(\\123)", PdfLimits(maxStringBytes: 1)).text == "S"
  doAssert token("<A>", PdfLimits(maxStringBytes: 1)).text == "\xA0"
  doAssert token("99", PdfLimits(maxNumberBytes: 2)).intVal == 99
  limitIs("/ab", PdfLimits(maxNameBytes: 1), "maxNameBytes")
  limitIs("(ab)", PdfLimits(maxStringBytes: 1), "maxStringBytes")
  limitIs("<AB0>", PdfLimits(maxStringBytes: 1), "maxStringBytes")
  limitIs("+99", PdfLimits(maxNumberBytes: 2), "maxNumberBytes")
  let wide = repeat('9', 309) & "."
  try:
    discard token(wide, PdfLimits(maxNumberBytes: wide.len))
    doAssert false, "expected finite PDF real"
  except PdfSyntaxError as error:
    doAssert error.offset == 0

block invalidCursor:
  for start in [low(int), -1, 2, high(int)]:
    for operation in [nextToken, referenceTail]:
      var pos = start
      try:
        discard operation([byte '1'], pos, PdfLimits())
        doAssert false, "expected lexer cursor error"
      except PdfSyntaxError as error:
        doAssert error.offset == start
        doAssert pos == start

block errorHierarchy:
  let error = newException(PdfUnsupportedError, "unsupported feature")
  error.feature = "example"
  let base: ref PdfError = error
  doAssert base of PdfUnsupportedError and error.feature == "example"

block referenceLookahead:
  let s = "1 % middle\r+2 R]"
  var pos = 1
  let generation = referenceTail(s.toOpenArrayByte(0, s.high), pos)
  doAssert generation.kind == tkInteger and generation.intVal == 2
  doAssert generation.offset == s.find("+2") and pos == s.high
  doAssert nextToken(s.toOpenArrayByte(0, s.high), pos).kind == tkArrayEnd
  let wide = " 9223372036854775808 R"
  pos = 0
  let outside = referenceTail(wide.toOpenArrayByte(0, wide.high), pos)
  doAssert outside.kind == tkReal and outside.beyondInt64 and pos == wide.len
  for text in [" 2", " 2 Real", " .2 R", " 9223372036854775808 obj", " (unclosed"]:
    pos = 0
    doAssert referenceTail(text.toOpenArrayByte(0, text.high), pos).kind == tkEof
    doAssert pos == 0
