## With serialization absent, the public `addPdf` procedure fails to compile.
## Disabling real checks and normalization, escaping, token separators, stream
## checks and length replacement or reference checks breaks the corresponding case.
## Writing the stream dictionary into the destination breaks rollback.
## Routing top-level streams through nested serialization rejects a valid stream.
## Skipping the alias check changes the aliased bytes, and copying an aliased
## empty body reads outside the destination.

import std/[assertions, strutils]
import nimPDFio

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

proc checkLargeStream() =
  let data = repeat("\0\xFF\r\n", 250_000)
  let body = "<</Length 1000000>>\nstream\n" & data & "\nendstream"
  let stream = toPdf(PdfDict(), data)
  var dst = "existing\0bytes"
  dst.addPdf(stream)
  doAssert dst == "existing\0bytes" & body, "large stream lost bytes while appending"

  var aliased = toPdf(PdfDict(), data)
  aliased.streamData.addPdf(aliased)
  doAssert aliased.streamData == data & body,
    "aliased stream did not use the original bytes"

  var empty = toPdf(PdfDict(), "")
  empty.streamData.addPdf(empty)
  doAssert empty.streamData == "<</Length 0>>\nstream\n\nendstream",
    "aliased empty stream must stay empty in the output"

  var badDict: PdfDict
  badDict["Valid"] = toPdf(1)
  badDict["Invalid"] = toPdf(PdfRef())
  expectInvalid(toPdf(badDict, data), "PDF reference object number must be positive")

proc main*() =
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
    doAssert encoded(toPdf(0.1 + 0.2)) == "0.3", "reals must trim trailing zeros"
    doAssert encoded(toPdf(-1e-7)) == "0", "rounded zero must lose its negative sign"
    doAssert encoded(toPdf(-0.0)) == "0"
    doAssert encoded(toPdf(-0.000001)) == "-0.000001"
    doAssert encoded(toPdf(0.000001)) == "0.000001"
    doAssert encoded(toPdf(1e12)) == "1000000000000"
    doAssert encoded(toPdf(-1e12)) == "-1000000000000"
    for real in [NaN, Inf, NegInf, 1e12 + 1, -1e12 - 1]:
      expectInvalid(toPdf(real), "PDF real must be finite and within ±1e12")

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
    expectInvalid(toPdf(PdfName("a\0b")), "PDF name contains NUL")
    var d: PdfDict
    d["a b"] = toPdf(PdfName("c/d"))
    doAssert encoded(toPdf(d)) == "<</a#20b/c#2fd>>"
    d["a\0b"] = toPdf(1)
    expectInvalid(toPdf(d), "PDF name contains NUL")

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
