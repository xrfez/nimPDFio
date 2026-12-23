## Content was initially missing. Disabling font size validation, unsupported
## character rejection and literal escaping separately broke these cases.
## Lines and rectangles were absent. Removing the dimension and RGB checks
## separately admitted invalid operands.
## Removing the byte checkpoint broke rollback for text, lines and fills.
## Setting black in line again draws a black line inside a red scope. fillRect took
## only an array, and one that sets the fill colour outside q and Q leaks it.
## The default content used a thread-local value and could not run in the VM.
## Re-exporting takeBytes made the internal transfer part of the facade.

import std/[assertions, strutils, unicode]
import nimPDFio

block shownText:
  var c: Content
  c.text(12.5, 30, sfCourier, 10, "±3°")
  doAssert c.bytes == "BT /Courier 10 Tf 12.5 30 Td (\xB13\xB0) Tj ET\n"
  let before = c
  try:
    c.text(1, 2, sfCourierBold, 9, "abc≤")
    doAssert false, "accepted U+2264"
  except PdfEncodingError as e:
    doAssert e.rune == Rune(0x2264)
    doAssert "U+2264" in e.msg
  doAssert c == before
  doAssert c.fonts == {sfCourier}
  c.text(-0.0, 1e-6, sfCourierBold, 1e12, "(a)\\")
  doAssert c.bytes ==
    before.bytes &
    "BT /Courier-Bold 1000000000000 Tf 0 0.000001 Td (\\(a\\)\\\\) Tj ET\n"
  doAssert c.fonts == {sfCourier, sfCourierBold}

block invalidText:
  var c: Content
  c.text(0, 0, sfCourier, 12, "saved")
  let before = c
  for bad in [NaN, Inf, -Inf, 1e13]:
    doAssertRaises PdfValueError:
      c.text(bad, 2, sfCourierBold, 12, "x")
    doAssertRaises PdfValueError:
      c.text(1, bad, sfCourierBold, 12, "x")
  for bad in [NaN, Inf, -Inf, 0.0, -1.0, 1e-9, 1e13]:
    doAssertRaises PdfValueError:
      c.text(1, 2, sfCourierBold, bad, "x")
  for bad in ["\xC2", "\xFF", "\xE0\x81\x81", "\xED\xA0\x80", "\xF4\x90\x80\x80"]:
    doAssertRaises PdfValueError:
      c.text(1, 2, sfCourierBold, 12, "ok" & bad)
  doAssert c == before

block ruledRow:
  var c: Content
  c.fillRect(-1.5, 0, 1e12, 1e-6, rgb(0, 0.25, 1))
  c.line(-0.0, 1e-6, -1.5, 1e12, 0.5)
  c.text(10, 20, sfCourier, 8, "Row")
  doAssert c.bytes == """
q 0 0.25 1 rg -1.5 0 1000000000000 0.000001 re f Q
q 0.5 w 0 0.000001 m -1.5 1000000000000 l S Q
BT /Courier 8 Tf 10 20 Td (Row) Tj ET
"""

block invalidDrawing:
  var c: Content
  c.line(1, 2, 3, 4, 1)
  let before = c
  const black = grey(0)
  for bad in [0.0, -1.0, 1e-9, 1e13, NaN, Inf, -Inf]:
    doAssertRaises PdfValueError:
      c.line(0, 1, 2, 3, bad)
    doAssertRaises PdfValueError:
      c.fillRect(0, 1, bad, 3, black)
    doAssertRaises PdfValueError:
      c.fillRect(0, 1, 2, bad, black)
  for bad in [NaN, Inf, -Inf, 1e13]:
    doAssertRaises PdfValueError:
      c.line(bad, 1, 2, 3, 1)
    doAssertRaises PdfValueError:
      c.line(0, bad, 2, 3, 1)
    doAssertRaises PdfValueError:
      c.line(0, 1, bad, 3, 1)
    doAssertRaises PdfValueError:
      c.line(0, 1, 2, bad, 1)
    doAssertRaises PdfValueError:
      c.fillRect(bad, 1, 2, 3, black)
    doAssertRaises PdfValueError:
      c.fillRect(0, bad, 2, 3, black)
  for bad in [-0.1, 1.1, Inf, -Inf, NaN]:
    for color in [
      grey(bad),
      rgb(bad, 0, 0),
      rgb(0, bad, 0),
      rgb(0, 0, bad),
      cmyk(bad, 0, 0, 0),
      cmyk(0, 0, 0, bad),
    ]:
      doAssertRaises PdfValueError:
        c.fillRect(0, 1, 2, 3, color)
  doAssert c == before

block decimalOperands:
  var c: Content
  c.line(-0.0000004, 0.9999999, 999999999999.875, -1.2345678, 1.000001)
  doAssert c.bytes == "q 1.000001 w 0 1 m 999999999999.875 -1.234568 l S Q\n"
  c.saved:
    c.setStroke(rgb(0, 1, 0))
    c.line(1, 2, 3, 4, 1)
  doAssert c.bytes.endsWith("q 1 w 1 2 m 3 4 l S Q\nQ\n")

block oneWayToGiveAColour:
  var c: Content
  c.saved:
    c.setStroke(rgb(1, 0, 0))
    c.line(0, 0, 1, 1, 2)
    c.fillRect(0, 0, 1, 1, rgb(1, 0, 0))
    c.fillRect(0, 0, 1, 1, grey(0.5))
    c.fillRect(0, 0, 1, 1, cmyk(0, 0.25, 0.5, 1))
  doAssert c.bytes == """
q
1 0 0 RG
q 2 w 0 0 m 1 1 l S Q
q 1 0 0 rg 0 0 1 1 re f Q
q 0.5 g 0 0 1 1 re f Q
q 0 0.25 0.5 1 k 0 0 1 1 re f Q
Q
"""
  doAssert not compiles(c.fillRect(0, 0, 1, 1, [1.0, 0.0, 0.0])),
    "a second spelling for a colour"

static:
  doAssert not declared(takeBytes), "the facade exported takeBytes"
  var c: Content
  doAssert c.bytes == "" and c.fonts == {} and c.opacities.len == 0
  c.saved:
    c.setLine()
  doAssert c.bytes == "q\n1 w 0 J 0 j 10 M\nQ\n"
  var pages: array[2, Content]
  var k = 1
  pages[0].saved:
    doAssertRaises PdfValueError:
      pages[k].saved:
        k = 0
  doAssert pages[0].bytes == "q\nQ\n"

const savedLine = block:
  var c: Content
  c.saved:
    c.line(1, 2, 3, 4, 1)
  c.bytes

doAssert savedLine == "q\nq 1 w 1 2 m 3 4 l S Q\nQ\n"
