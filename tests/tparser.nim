## Runs alone: the large dictionary test measures parser CPU time.
## Before the parser existed, importing it failed. Removing its nesting, pair count,
## dictionary key, reference sign, or unexpected token guards breaks these cases.
## So does inserting dictionary keys one at a time, capping their number below the caller's limit,
## making a reference of a number that no object can have, or reading an integer outside int64 as
## anything but a real.
## Dropping the mark of a dictionary key or of a name value fails namesWithZeroByte.
## Counting the entries of the outer dictionaries for the limit, or leaving those of an inner one
## in the common list, fails nestedDictionaries. Room for eight entries in every dictionary fails
## smallDictionariesTakeLittle.
## Parsing a value inside the pair that already holds its key leaks the key on an error.
##
## Seen to fail, for how work grows, with a look through the earlier keys at every 32nd one: manyDictionaryKeys.

import std/[assertions, strutils, times]
import nimPDFio/[limits, objects, parser, serialize]
import ./fuzz/fobject

proc parse(s: string, options = PdfLimits()): PdfObject =
  var pos = 0
  result = parseObject(s.toOpenArrayByte(0, s.high), pos, options)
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
  syntaxAt("-1 0 R", 0, 0)
  syntaxAt("-99999999999999999999 0 R", 0, 0)
  syntaxAt("1 -1 R", 0, 2)
  syntaxAt("1 -99999999999999999999 R", 0, 2)
  syntaxAt("[99999999999999999999. 0 R]", 0, 25)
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

block namesWithZeroByte:
  for (s, expected) in {
    "/a#00b": true,
    "[1 /A [/#00]]": true,
    "<</K<</#00 1/L 2>>>>": true,
    "<</K/#00/L 2>>": true,
    "[/a#30 (#00) <00> (\0)]": false,
    "1": false,
  }:
    var pos = 0
    var nulInName = not expected
    let value = parseObject(s.toOpenArrayByte(0, s.high), pos, PdfLimits(), nulInName)
    doAssert nulInName == expected, s
    doAssert value == parse(s), s
    var written = ""
    written.addPdf(value)
    doAssert parse(written) == value, s

block writerRealRepresentation:
  for value in [0'i64, 5'i64, 1_000_000_000_000'i64]:
    var encoded = ""
    encoded.addPdf(toPdf(float64(value)))
    doAssert parse(encoded) == toPdf(value)

block whitespaceAndValues:
  let value = parse("[\0 +5\t.5\n5.\f--5 % ignored\r\n /a#z <61 a> 1 % gen\n2 R]")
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

block referencesToNoObject:
  # ISO 32000-1, 7.3.10: a reference to an undefined object is the null object.
  for s in [
    "0 0 R", "0 65535 R", "2147483648 0 R", "9223372036854775807 0 R",
    "99999999999999999999 0 R", "1 65536 R", "1 99999999999999999999 R",
    "99999999999999999999 99999999999999999999 R",
  ]:
    doAssert parse(s) == toPdf(), s
    let input = "prefix " & s & " 7"
    var pos = 7
    doAssert parseObject(input.toOpenArrayByte(0, input.high), pos) == toPdf(), s
    doAssert pos == 7 + s.len, s
    doAssert parse("[" & s & " 7]") == toPdf(@[toPdf(), toPdf(7)]), s
    let dict = parse("<</Prev " & s & "/Count 3>>").dictVal
    doAssert dict.len == 2 and dict["Prev"] == toPdf() and dict["Count"] == toPdf(3), s

block integersOutsideInt64:
  doAssert parse("9223372036854775808") == toPdf(9223372036854775808.0)
  doAssert parse("[-9223372036854775809 0]") ==
    toPdf(@[toPdf(-9223372036854775809.0), toPdf(0)])
  doAssert parse("<</Size 99999999999999999999>>").dictVal["Size"] == toPdf(1e20)
  let input = "99999999999999999999 0 obj"
  var pos = 0
  doAssert parseObject(input.toOpenArrayByte(0, input.high), pos) == toPdf(1e20)
  doAssert pos == 20

block verticalTab:
  doAssert parse("/a\vb") == toPdf(PdfName("a\vb"))
  doAssert parse("<</a\vb 1>>").dictVal["a\vb"] == toPdf(1)
  syntaxAt("[1\v2]", 0, 1)
  syntaxAt("\v1", 0, 0)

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
  doAssert parse("<< /A 0 /A 1 >>", PdfLimits(maxDictEntries: 2)).dictVal["A"] ==
    toPdf(1)
  limitIs("[/ab]", PdfLimits(maxNameBytes: 1), "maxNameBytes")
  limitIs("[(ab)]", PdfLimits(maxStringBytes: 1), "maxStringBytes")
  limitIs("[+99]", PdfLimits(maxNumberBytes: 2), "maxNumberBytes")
  limitIs("1 000 R", PdfLimits(maxNumberBytes: 2), "maxNumberBytes")

proc numberedKeys(count: int): string =
  result = "<<"
  for i in 1 .. count:
    result.add "/K" & $i & " " & $i
  result.add ">>"

block nestedDictionaries:
  # Entries are collected in one list for all dictionaries that are still open.
  let outer = parse("<</A 1/B<</A 2/C[<</D 3>> <<>>]/A 4>>/E 5>>").dictVal
  doAssert outer.len == 3 and outer["A"] == toPdf(1) and outer["E"] == toPdf(5)
  let inner = outer["B"].dictVal
  doAssert inner.len == 2 and inner["A"] == toPdf(4)
  doAssert inner["C"].arrayVal[0].dictVal["D"] == toPdf(3)
  doAssert inner["C"].arrayVal[1].dictVal.len == 0
  # The limit is for one dictionary, not for those around it.
  let options = PdfLimits(maxDictEntries: 2)
  doAssert parse("<</A 0/B<</C 1/D 2>>>>", options).dictVal["B"].dictVal.len == 2
  limitIs("<</A 0/B<</C 1/D 2/E 3>>>>", options, "maxDictEntries")

block smallDictionariesTakeLittle:
  # Room for more entries than there are would multiply the memory of a hostile file.
  const Count = 10_000
  for (one, bound) in {"<<>>": 100, "<</A 1>>": 250}:
    let input = "[" & one.repeat(Count) & "]"
    let before = getOccupiedMem()
    let parsed = parse(input)
    let each = (getOccupiedMem() - before) div Count
    doAssert parsed.arrayVal.len == Count
    doAssert each < bound, one & " takes " & $each & " bytes"

block manyDictionaryKeys:
  let ordinary = parse(numberedKeys(5_000)).dictVal
  doAssert ordinary.len == 5_000 and ordinary["K5000"] == toPdf(5_000)

  # Inserting these keys one at a time would take over a hundred billion comparisons. On
  # the clock, as the comparing of keys is the hot loop, with ten times the room.
  let many = numberedKeys(500_000)
  let started = cpuTime()
  doAssert parse(many).dictVal.len == 500_000
  let elapsed = cpuTime() - started
  doAssert elapsed < 50.0, "500,000 keys took " & $elapsed & " CPU seconds"

  let input = numberedKeys(1_000_001)
  limitIs(input, PdfLimits(), "maxDictEntries")
  let large = parse(input, PdfLimits(maxDictEntries: high(int))).dictVal
  doAssert large.len == 1_000_001 and large["K1000001"] == toPdf(1_000_001)

block everyPrefix:
  let inputs = [
    "null", "false", "--42", "-.125", "/A#23#", r"(outer(nest)\1\12\123\))", "<0a 1>",
    "[1 /Name (s) 2 3 R]", "<< /Key [(a) <0> /B] /X 8 >>", "42 % comment\r\n0 R",
    "[(broken", "<< /Broken <g>>", "9223372036854775808",
    "<</Prev 0 0 R/Size 99999999999999999999 0 R>>",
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

block failedParsesFreeMemory:
  let input = "<</First 1/A#20key#20of#20some#20length [1 2 <</Inner broken>>]>>"
  var occupied = 0
  for round in 1 .. 200:
    var pos = 0
    doAssertRaises PdfSyntaxError:
      discard parseObject(input.toOpenArrayByte(0, input.high), pos)
    # The first rounds may still set up the allocator.
    if round == 100:
      occupied = getOccupiedMem()
  doAssert getOccupiedMem() == occupied, "failed parses leave memory behind"

block fuzzTwin:
  for seed in objectSeeds():
    for stop in 0 .. seed.len:
      checkObject(seed.toOpenArrayByte(0, stop - 1), 0)
    for start in 0 .. seed.len:
      checkObject(seed.toOpenArrayByte(0, seed.high), start)
