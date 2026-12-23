## Runs alone: the large dictionary test measures parser CPU time.
## Before the parser existed, importing it failed. Removing its nesting, pair count,
## dictionary key, reference range, or unexpected token guards breaks these cases.

import std/[assertions, strutils, times]
import nimPDFio/[limits, objects, parser, serialize]
import ./fuzz/fobject

proc parse(s: string): PdfObject =
  var pos = 0
  result = parseObject(s.toOpenArrayByte(0, s.high), pos)
  doAssert pos == s.len

template syntaxAt(s: string, start, expected: int) =
  block:
    let input = s
    var pos = start
    try:
      discard parseObject(input.toOpenArrayByte(0, input.high), pos)
      doAssert false, "expected object syntax error for " & input.escape
    except PdfSyntaxError as error:
      doAssert error.offset == expected, error.msg
      doAssert pos == start, "parser advanced on syntax error"

template limitIs(s: string, options: PdfLimits, expected: string) =
  block:
    let input = s
    var pos = 0
    try:
      discard parseObject(input.toOpenArrayByte(0, input.high), pos, options)
      doAssert false, "expected object limit " & expected
    except PdfLimitError as error:
      doAssert error.limit == expected, error.msg
      doAssert pos == 0, "parser advanced on limit error"

block invalidObjects:
  syntaxAt("", 0, 0)
  syntaxAt("prefix ]", 7, 7)
  syntaxAt("% only a comment", 0, 16)
  syntaxAt(" falsehood", 0, 1)
  syntaxAt("stream", 0, 0)
  syntaxAt("prefix [1 2", 7, 11)
  syntaxAt("<< /Key >>", 0, 8)
  syntaxAt("<< 5 false >>", 0, 3)
  syntaxAt("<< /Key false", 0, 13)
  syntaxAt("xx <4g>", 3, 5)
  syntaxAt("xx (unclosed", 3, 12)
  syntaxAt("prefix", 6, 6)
  syntaxAt("[-9223372036854775809]", 0, 1)
  syntaxAt("9223372036854775808", 0, 0)
  syntaxAt("0 0 R", 0, 0)
  syntaxAt("-1 0 R", 0, 0)
  syntaxAt("2147483648 0 R", 0, 0)
  syntaxAt("1 -1 R", 0, 2)
  syntaxAt("1 65536 R", 0, 2)
  syntaxAt("1 9223372036854775808 R", 0, 2)
  for pos in [low(int), -1, high(int)]:
    syntaxAt("1", pos, pos)

block writeRead:
  var dict: PdfDict
  dict["String"] = toPdf("\0\r\n\xff")
  dict["/Name"] = toPdf(PdfName("a# /\xff"))
  dict[""] = toPdf()
  let values = [
    toPdf(),
    toPdf(true),
    toPdf(false),
    toPdf(low(int64)),
    toPdf(high(int64)),
    toPdf(-32.125),
    toPdf(0.000001),
    toPdf(999_999_999_999.125),
    toPdf(PdfName("")),
    toPdf(PdfName("one/two#three\xff")),
    toPdf(""),
    toPdf("bytes\0\n\r\t()\\\xff"),
    toPdf(newSeq[PdfObject]()),
    toPdf(@[toPdf(dict), toPdf(42), toPdf(false)]),
    toPdf(PdfDict()),
    toPdf(dict),
    toPdf(PdfRef(num: 1, gen: 0)),
    toPdf(PdfRef(num: high(int32), gen: high(uint16))),
  ]
  for value in values:
    var s = ""
    s.addPdf(value)
    doAssert parse(s) == value, s.escape
    for prefix in ["", "unparsed prefix\0", "unparsed prefix% comment\r\n"]:
      let input = prefix & s & " % trailing\nfalse"
      var pos = prefix.len
      doAssert parseObject(input.toOpenArrayByte(0, input.high), pos) == value, s.escape
      doAssert pos == prefix.len + s.len
    let atEnd = "prefix\n" & s
    var pos = atEnd.len - s.len
    doAssert parseObject(atEnd.toOpenArrayByte(0, atEnd.high), pos) == value
    doAssert pos == atEnd.len

block writerRealRepresentation:
  for value in [0'i64, 5'i64, 1_000_000_000_000'i64]:
    var encoded = ""
    encoded.addPdf(toPdf(float64(value)))
    doAssert parse(encoded) == toPdf(value)

block whitespaceAndValues:
  let value = parse("[\0 +5\t.5\v5.\f--5 % ignored\r\n /a#z <61 a> 1 % gen\n2 R]")
  let expected = toPdf(
    @[
      toPdf(5),
      toPdf(0.5),
      toPdf(5.0),
      toPdf(-5),
      toPdf(PdfName("a#z")),
      toPdf("a\xa0"),
      toPdf(PdfRef(num: 1, gen: 2)),
    ]
  )
  doAssert value == expected
  doAssert parse(r"(x(a)b\n\r\t\b\f\(\)\\\7\77\177)").strVal ==
    "x(a)b\n\r\t\b\f()\\\7?\x7f"
  doAssert parse("(a\rb\nc\r\nd\\\re\\\nf\\\r\ng)").strVal == "a\nb\nc\ndefg"
  doAssert parse("<< /K 1 /Ignored [0] /#4b 2 >>").dictVal["K"] == toPdf(2)
  var expectedDict: PdfDict
  expectedDict["K"] = toPdf(2)
  expectedDict["Ignored"] = toPdf(@[toPdf(0)])
  doAssert parse("<< /K 1 /Ignored [0] /#4b 2 >>") == toPdf(expectedDict)

block oneObject:
  for suffix in [" 2 3", " 2 obj", " 2 Really", " -9223372036854775809 (", " <broken"]:
    let input = "1" & suffix
    var pos = 0
    doAssert parseObject(input.toOpenArrayByte(0, input.high), pos) == toPdf(1)
    doAssert pos == 1
  let stream = "<<>>\nstream\na\nendstream"
  var pos = 0
  doAssert parseObject(stream.toOpenArrayByte(0, stream.high), pos).kind == pkDict
  doAssert pos == 4

block customLimits:
  doAssert parse(repeat('[', 64) & "0" & repeat(']', 64)).kind == pkArray
  let deep = repeat('[', 65) & repeat(']', 65)
  limitIs(deep, PdfLimits(), "maxDepth")
  limitIs(deep, PdfLimits(maxDepth: high(int)), "maxDepth")
  limitIs("[<<>>]", PdfLimits(maxDepth: 1), "maxDepth")
  limitIs("<< /A 0 /A 1 >>", PdfLimits(maxDictEntries: 1), "maxDictEntries")
  limitIs("[/ab]", PdfLimits(maxNameBytes: 1), "maxNameBytes")
  limitIs("[(ab)]", PdfLimits(maxStringBytes: 1), "maxStringBytes")
  limitIs("[+99]", PdfLimits(maxNumberBytes: 2), "maxNumberBytes")
  limitIs("1 000 R", PdfLimits(maxNumberBytes: 2), "maxNumberBytes")

block dictionaryBound:
  var input = "<<"
  for i in 0 ..< 1_000_000:
    input.add "/K" & $i & " 0"
  input.add ">>"
  let started = cpuTime()
  limitIs(input, PdfLimits(maxDictEntries: high(int)), "maxDictEntries")
  doAssert cpuTime() - started < 10.0, "large dictionary took over ten CPU seconds"

block everyPrefix:
  let inputs = [
    "null", "false", "--42", "-.125", "/A#23#", r"(outer(nest)\1\12\123\))", "<0a 1>",
    "[1 /Name (s) 2 3 R]", "<< /Key [(a) <0> /B] /X 8 >>", "42 % comment\r\n0 R",
    "[(broken", "<< /Broken <g>>", "9223372036854775808",
  ]
  for s in inputs:
    let input = "prefix" & s
    for start in [0, 6]:
      let data = if start == 0: s else: input
      for stop in start .. data.len:
        var pos = start
        try:
          discard parseObject(data.toOpenArrayByte(0, stop - 1), pos)
          doAssert pos > start and pos <= stop
        except PdfError:
          doAssert pos == start

block fuzzTwin:
  for seed in objectSeeds():
    for stop in 0 .. seed.len:
      checkObject(seed.toOpenArrayByte(0, stop - 1), 0)
    for start in 0 .. seed.len:
      checkObject(seed.toOpenArrayByte(0, seed.high), start)
