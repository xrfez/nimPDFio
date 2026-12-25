## With serialization absent, the public `addPdf` procedure fails to compile.
## Disabling the real check, escaping, token separators, stream checks and length
## replacement or reference checks breaks the corresponding case.
## With six decimals 47.12345678901 and 0.0000001 changed and 1e20 was refused. Without
## the zeros of an exponent, the case for -0.0 or the point from 1e17 on, oddReals fails,
## and without the first two sameBits does as well.
## Refusing a zero byte in a name, in the writer or the lexer, breaks oddNames.
## With `maxNumberBytes` at 64, sameBits stops at the first long number.
## Writing the stream dictionary into the destination breaks rollback.
## Routing top-level streams through nested serialization rejects a valid stream.
## Skipping the stream data loses the body when appending a large stream.
## Without the minus of an exponent, or with a digit of it dropped, checkExponents fails.
## Setting /Length in a copy of the stream dictionary breaks the memory bound.
## Appending /Length although one was written, or not appending a missing one,
## breaks the /Length cases.

import std/[assertions, random, strutils]
import nimPDFio
import nimPDFio/[limits, parser]

proc encoded(o: PdfObject): string =
  result = ""
  result.addPdf(o)

proc expectInvalid(o: PdfObject, message: string) =
  const prefix = "existing\0bytes "
  var dst = prefix
  try:
    dst.addPdf(o)
    doAssert false, "expected PdfValueError: " & message
  except PdfValueError as error:
    doAssert error.msg == message
  doAssert dst == prefix, "partial output must be rolled back"

proc checkStreamDictNotCopied() =
  # Nulls take far more memory than the five bytes each writes, so a copy of the
  # dictionary stands out from the output's own buffers. This runs first: memory
  # freed by an earlier check would hide the copy from the high-water mark.
  when declared(getMaxMem) and not defined(useMalloc):
    var dict: PdfDict
    dict["A"] = toPdf(newSeq[PdfObject](200_000))
    let stream = toPdf(dict, "")
    let dictMem = 200_000 * sizeof(PdfObject)
    var dst = newStringOfCap(2_000_000)
    let before = getMaxMem()
    dst.addPdf(stream)
    let grown = getMaxMem() - before
    doAssert dst.len > 1_000_000
    doAssert grown < dictMem,
      "writing a stream held " & $grown & " more bytes for a dictionary of " & $dictMem

proc checkLengthPlaces() =
  proc written(keys: openArray[string]): string =
    var entries: seq[tuple[key: string, value: PdfObject]]
    for i, key in keys:
      entries.add (key, toPdf(90 + i))
    result = encoded(toPdf(initPdfDict(entries), "abc"))

  const body = ">>\nstream\nabc\nendstream"
  doAssert written([]) == "<</Length 3" & body
  doAssert written(["A", "B"]) == "<</A 90/B 91/Length 3" & body
  doAssert written(["Length", "B"]) == "<</Length 3/B 91" & body
  doAssert written(["A", "Length"]) == "<</A 90/Length 3" & body
  doAssert written(["A", "Length", "B", "Length"]) == "<</A 90/Length 3/B 92" & body

proc checkLargeStream() =
  let data = repeat("\0\xFF\r\n", 250_000)
  let body = "<</Length 1000000>>\nstream\n" & data & "\nendstream"
  let stream = toPdf(PdfDict(), data)
  var dst = "existing\0bytes"
  dst.addPdf(stream)
  doAssert dst == "existing\0bytes" & body, "large stream lost bytes while appending"

  var badDict: PdfDict
  badDict["Valid"] = toPdf(1)
  badDict["Invalid"] = toPdf(PdfRef())
  expectInvalid(toPdf(badDict, data), "PDF reference object number must be positive")

proc parsed(s: string): PdfObject =
  var pos = 0
  result = parseObject(s.toOpenArrayByte(0, s.high), pos)
  doAssert pos == s.len, s

func bits(o: PdfObject): uint64 =
  ## The number as a float64. A whole real is written without a point, and so it is read
  ## as an integer.
  if o.kind == pkInt:
    cast[uint64](float64(o.intVal))
  else:
    cast[uint64](o.realVal)

proc checkOddReals() =
  # What stands in a file, its value and what is written for it. The first column gives
  # qpdf 11.3 and MuPDF 1.21 the same value to the digits they keep, with these exceptions:
  # MuPDF reads the smallest denormal as 1 and wraps numbers outside int32, and
  # `qpdf --qdf` fails for an integer outside int64, but not when it has a point.
  let smallest = "0." & repeat('0', 323) & "5"
  let large = "1" & repeat('0', 308)
  for (spelled, value, written) in [
    ("-0.0", -0.0, "-0.0"),
    ("-0", 0.0, "0"),
    (smallest, 5e-324, smallest),
    (large, 1e308, large & ".0"),
    ("0.30000000000000004", 0.1 + 0.2, "0.30000000000000004"),
    ("5.", 5.0, "5"),
    (".5", 0.5, "0.5"),
    ("+3", 3.0, "3"),
    ("1.2345", 1.2345, "1.2345"),
    ("3.141592653589793238462643", 3.141592653589793, "3.141592653589793"),
    ("47.12345678901", 47.12345678901, "47.12345678901"),
    ("0.0000001", 1e-7, "0.0000001"),
    ("99999999999999999999", 1e20, "100000000000000000000.0"),
  ]:
    let o = parsed(spelled)
    doAssert o.bits == cast[uint64](value), spelled
    doAssert encoded(o) == written, spelled & " was written as " & encoded(o)
    doAssert parsed(written).bits == o.bits, spelled
  # qpdf makes strings of these and MuPDF null. PDF has no exponents.
  for spelled in ["1.2.3", "1e5"]:
    doAssertRaises PdfSyntaxError:
      discard parsed(spelled)

proc checkOddNames() =
  # qpdf refuses the object for `#00` and warns of a `#` without two hex digits. MuPDF
  # takes `#00` for the four characters, and cuts a name after 127 bytes.
  let long = "/" & repeat('n', 128)
  for (spelled, name, written) in [
    ("/", "", "/"),
    ("/#", "#", "/#23"),
    ("/#G1", "#G1", "/#23G1"),
    ("/#20", " ", "/#20"),
    ("/#00", "\0", "/#00"),
    ("/a#00b", "a\0b", "/a#00b"),
    ("/\x80\xFF", "\x80\xFF", "/#80#ff"),
    (long, long[1 ..^ 1], long),
  ]:
    let o = parsed(spelled)
    doAssert o == toPdf(PdfName(name)), spelled
    doAssert encoded(o) == written, spelled
    doAssert parsed(written) == o, spelled

proc checkSameBits() =
  var random = initRand(20261224)
  var checked = 0
  var longest = 0
  while checked < 100_000:
    let value = cast[float64](random.next())
    if abs(value) < Inf:
      let written = encoded(toPdf(value))
      doAssert parsed(written).bits == cast[uint64](value), written
      longest = max(longest, written.len)
      inc checked
  # The longest there is: a sign, "0." and 324 digits.
  doAssert encoded(toPdf(-5e-324)).len == 327
  doAssert longest <= 327 and 327 <= PdfLimits().maxNumberBytes

func spelledOut(shown: string): string =
  ## What `$` shows of a float, such as `-1.5e-09`, without the exponent.
  let
    sign = if shown.startsWith('-'): "-" else: ""
    parts = shown[sign.len .. ^1].split('e')
    digits = parts[0].replace(".", "")
    exponent = parseInt(parts[1])
  if exponent < 0:
    sign & "0." & repeat('0', -exponent - 1) & digits
  else:
    sign & digits & repeat('0', exponent + 1 - digits.len) & ".0"

proc checkExponents() =
  var checked: array[bool, int] # By whether the exponent is negative.
  for power in -324 .. 308:
    for mantissa in ["1", "1.234567", "-1", "-1.234567"]:
      let
        value = parseFloat(mantissa & "e" & $power)
        shown = $value
      if 'e' in shown:
        doAssert encoded(toPdf(value)) == spelledOut(shown), shown
        inc checked["e-" in shown]
  doAssert checked[false] > 500 and checked[true] > 500, $checked

proc main*() =
  checkStreamDictNotCopied()
  checkOddReals()
  checkOddNames()
  checkSameBits()
  checkExponents()
  checkLengthPlaces()
  checkLargeStream()
  block scalars:
    doAssert encoded(toPdf()) == "null"
    doAssert encoded(toPdf(true)) == "true"
    doAssert encoded(toPdf(false)) == "false"
    doAssert encoded(toPdf(low(int64))) == "-9223372036854775808"
    doAssert encoded(toPdf(high(int64))) == "9223372036854775807"
    doAssert encoded(toPdf(PdfRef(num: 17, gen: high(uint16)))) == "17 65535 R"
    expectInvalid(toPdf(PdfRef()), "PDF reference object number must be positive")
    expectInvalid(
      toPdf(PdfRef(num: -1)), "PDF reference object number must be positive"
    )

  block reals:
    doAssert encoded(toPdf(0.25)) == "0.25"
    doAssert encoded(toPdf(-1e-7)) == "-0.0000001"
    doAssert encoded(toPdf(-1.5e-9)) == "-0.0000000015"
    doAssert encoded(toPdf(-0.000001)) == "-0.000001"
    doAssert encoded(toPdf(0.000001)) == "0.000001"
    doAssert encoded(toPdf(1e12)) == "1000000000000"
    doAssert encoded(toPdf(-1e12)) == "-1000000000000"
    doAssert encoded(toPdf(-1e16)) == "-10000000000000000"
    doAssert encoded(toPdf(-1e17)) == "-100000000000000000.0"
    doAssert encoded(toPdf(1.25e18)) == "1250000000000000000.0"
    # Rounded to its shortest digits, this one is outside int64.
    doAssert encoded(toPdf(float64(low(int64)))) == "-9223372036854776000.0"
    for real in [NaN, Inf, NegInf]:
      expectInvalid(toPdf(real), "PDF real must be finite")

  block names:
    doAssert encoded(toPdf(PdfName(""))) == "/"
    var bytes = ""
    var expected = "/"
    for i in 1 .. 255:
      let c = char(i)
      bytes.add c
      if c in {'!' .. '~'} - {'#', '(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}:
        expected.add c
      else:
        expected.add '#' & toHex(i, 2).toLowerAscii
    doAssert encoded(toPdf(PdfName(bytes))) == expected,
      "name bytes must escape as lowercase hex"
    doAssert encoded(toPdf(PdfName("a\0b"))) == "/a#00b"
    var d: PdfDict
    d["a b"] = toPdf(PdfName("c/d"))
    doAssert encoded(toPdf(d)) == "<</a#20b/c#2fd>>"
    d["a\0b"] = toPdf(1)
    doAssert encoded(toPdf(d)) == "<</a#20b/c#2fd/a#00b 1>>"

  block strings:
    doAssert encoded(toPdf("")) == "()"
    doAssert encoded(toPdf("\r")) == "(\\r)", "carriage returns must be escaped"
    doAssert encoded(toPdf(")\\(")) == "(\\)\\\\\\()",
      "parentheses and backslashes must be escaped"
    var bytes = ""
    var expected = "("
    for i in 0 .. 255:
      let c = char(i)
      bytes.add c
      case c
      of '\r':
        expected.add "\\r"
      of '\n':
        expected.add "\\n"
      of '\t':
        expected.add "\\t"
      of '\b':
        expected.add "\\b"
      of '\f':
        expected.add "\\f"
      of '(', ')', '\\':
        expected.add '\\'
        expected.add c
      of ' ' .. '\'', '*' .. '[', ']' .. '~':
        expected.add c
      else:
        expected.add '\\'
        expected.add toOct(i, 3)
    expected.add ')'
    doAssert encoded(toPdf(bytes)) == expected,
      "string escapes must preserve all 256 byte values"
    doAssert encoded(toPdf(")\r\\(")) == "(\\)\\r\\\\\\()"
    doAssert encoded(toPdf("\x0078")) == "(\\00078)"

  block containers:
    doAssert encoded(toPdf(newSeq[PdfObject]())) == "[]"
    doAssert encoded(toPdf(PdfDict())) == "<<>>"
    doAssert encoded(toPdf(@[toPdf(1), toPdf(2)])) == "[1 2]",
      "array numbers need a separator"
    var d: PdfDict
    d["Z"] = toPdf(1)
    doAssert encoded(toPdf(d)) == "<</Z 1>>",
      "integer dictionary values need a separator"
    d["A"] = toPdf(PdfName("B"))
    d["N"] = toPdf()
    d["F"] = toPdf(false)
    d["R"] = toPdf(1.5)
    d["I"] = toPdf(PdfRef(num: 5))
    d["S"] = toPdf("S")
    d["D"] = toPdf(PdfDict())
    let values = @[
      toPdf(),
      toPdf(true),
      toPdf(1),
      toPdf(0.1),
      toPdf(PdfName("X")),
      toPdf("y"),
      toPdf(PdfRef(num: 12)),
      toPdf(d),
    ]
    d["Array"] = toPdf(values)
    let o = toPdf(d)
    let expected =
      "<</Z 1/A/B/N null/F false/R 1.5/I 5 0 R/S(S)/D<<>>" &
      "/Array[null true 1 0.1 /X (y) 12 0 R <</Z 1/A/B/N null/F false/R 1.5/I 5 0 R/S(S)/D<<>>>>]>>"
    doAssert encoded(o) == expected,
      "dictionary order and token boundaries must be preserved"
    doAssert encoded(o) == encoded(o), "serialization must be deterministic"
    var dst = "existing data: "
    dst.addPdf(o)
    doAssert dst == "existing data: " & expected,
      "addPdf must append to the existing bytes"

  block streams:
    let stream = toPdf(PdfDict(), "")
    doAssert encoded(stream) == "<</Length 0>>\nstream\n\nendstream"
    var d: PdfDict
    d["Before"] = toPdf(1)
    d["Length"] = stream
    d["After"] = toPdf(false)
    let data = "\0\r\n\xFFendstream"
    let o = toPdf(d, data)
    doAssert encoded(o) ==
      "<</Before 1/Length 13/After false>>\nstream\n" & data & "\nendstream",
      "the actual stream length must replace the caller's entry once"
    doAssert d["Length"] == stream,
      "serialization must leave the supplied dictionary unchanged"

    expectInvalid(toPdf(@[toPdf(1), stream]), "PDF streams cannot be nested")
    var nested: PdfDict
    nested["Bad"] = stream
    expectInvalid(toPdf(nested), "PDF streams cannot be nested")
    expectInvalid(toPdf(nested, ""), "PDF streams cannot be nested")

    var borrowed = "existing "
    borrowed.addPdf(d, data)
    doAssert borrowed == "existing " & encoded(o), "borrowed data changed the stream"
    doAssertRaises PdfValueError:
      borrowed.addPdf(nested, data)
    doAssert borrowed == "existing " & encoded(o), "partial output must be rolled back"

  block aliasedAppend:
    var o = toPdf("abc")
    o.strVal.addPdf(o)
    doAssert o.strVal == "abc(abc)", "appending must serialize the original value"

  block atomic:
    var d: PdfDict
    d["A"] = toPdf(1)
    d["Bad"] = toPdf(@[toPdf("already written"), toPdf(PdfRef())])
    expectInvalid(toPdf(d), "PDF reference object number must be positive")

when isMainModule:
  main()
