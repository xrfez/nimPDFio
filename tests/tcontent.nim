## Content was initially missing. Disabling font size validation, unsupported
## character rejection and literal escaping separately broke these cases.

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
