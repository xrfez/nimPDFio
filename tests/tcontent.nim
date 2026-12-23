## Content was initially missing. Disabling font size validation, unsupported
## character rejection and literal escaping separately broke these cases.
## Lines and rectangles were absent. Removing the dimension and RGB checks
## separately admitted invalid operands.
## Removing the byte checkpoint broke rollback for text, lines and fills.
## Setting black in line again draws a black line inside a red scope. fillRect took
## only an array, and one that sets the fill colour outside q and Q leaks it.
## The default content used a thread-local value and could not run in the VM.
## A refused number was only "PDF operand", without saying which one it was.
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

template refuses(expected: string, body: untyped) =
  block:
    var message = ""
    try:
      body
    except PdfValueError as e:
      message = e.msg
    doAssert message.startsWith("PDF " & expected & " outside ") or
      message == "PDF " & expected, "expected " & expected & ", got: " & message

block refusedNumbersAreNamed:
  var c: Content
  var p: PdfPath
  p.moveTo(0, 0)
  refuses("line width outside 0.000001..1000000000000.0: 0.0"):
    c.line(0, 0, 1, 1, 0)
  refuses("x of the line's start"):
    c.line(NaN, 0, 1, 1, 1)
  refuses("y of the line's start"):
    c.line(0, NaN, 1, 1, 1)
  refuses("x of the line's end"):
    c.line(0, 0, NaN, 1, 1)
  refuses("y of the line's end"):
    c.line(0, 0, 1, NaN, 1)
  refuses("x of the text"):
    c.text(Inf, 0, sfCourier, 8, "x")
  refuses("y of the text"):
    c.text(0, Inf, sfCourier, 8, "x")
  refuses("x of the rectangle's corner"):
    c.fillRect(NaN, 0, 1, 1, grey(0))
  refuses("y of the rectangle's corner"):
    p.rect(0, NaN, 1, 1)
  refuses("rectangle width"):
    c.fillRect(0, 0, 0, 1, grey(0))
  refuses("rectangle height"):
    p.rect(0, 0, 1, -1)
  refuses("y of moveTo"):
    p.moveTo(0, 1e13)
  refuses("x of lineTo"):
    p.lineTo(1e13, 0)
  refuses("y of curveTo's first control point"):
    p.curveTo(0, NaN, 0, 0, 0, 0)
  refuses("x of curveTo's second control point"):
    p.curveTo(0, 0, NaN, 0, 0, 0)
  refuses("y of curveTo's end"):
    p.curveTo(0, 0, 0, 0, 0, NaN)
  refuses("x of polyline point 1"):
    c.polyline([(NaN, 0.0), (0.0, 0.0)])
  refuses("y of polyline point 3"):
    c.polyline([(0.0, 0.0), (0.0, 0.0), (0.0, NaN)])
  c.saved:
    refuses("line width"):
      c.setLine(-1)
    refuses("mitre limit"):
      c.setLine(mitreLimit = 0.5)
    refuses("dash length 3 outside 0.0..1000000000000.0: -1.0"):
      c.setDash([1.0, 2.0, -1.0])
    refuses("dash phase"):
      c.setDash([1.0], -1)
    refuses("transform a"):
      c.transform(NaN, 0, 0, 1, 0, 0)
    refuses("transform b"):
      c.transform(1, NaN, 0, 1, 0, 0)
    refuses("transform u"):
      c.transform(1, 0, NaN, 1, 0, 0)
    refuses("transform v magnitude below 1e-38: 1e-39"):
      c.transform(1, 0, 0, 1e-39, 0, 0)
    refuses("transform tx"):
      c.transform(1, 0, 0, 1, NaN, 0)
    refuses("transform ty"):
      c.transform(1, 0, 0, 1, 0, NaN)
    refuses("grey component"):
      c.setFill(grey(2))
    refuses("red component"):
      c.setStroke(rgb(-1, 0, 0))
    refuses("green component"):
      c.setFill(rgb(0, 2, 0))
    refuses("blue component"):
      c.fillRect(0, 0, 1, 1, rgb(0, 0, 2))
    refuses("cyan component"):
      c.setFill(cmyk(2, 0, 0, 0))
    refuses("magenta component"):
      c.setFill(cmyk(0, 2, 0, 0))
    refuses("yellow component"):
      c.setFill(cmyk(0, 0, 2, 0))
    refuses("black component"):
      c.setFill(cmyk(0, 0, 0, 2))
    refuses("fill opacity"):
      c.setOpacity(fill = 2)
    refuses("stroke opacity"):
      c.setOpacity(stroke = NaN)
  doAssert c.bytes == "q\nQ\n"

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
