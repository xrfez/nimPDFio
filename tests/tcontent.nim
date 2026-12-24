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
## `text` took no FontFace. Removed one at a time: refusedFontText failed without the rewind
## after an error, without the faces or the glyphs in `rewind`, and without `checkSize`, as a
## size below the least one was written; emptyFontText without the rewind after an empty
## text; sameTextInAnotherFont without `faces` in `==`.
## Characters that share a glyph were all shown with F1. Removed one at a time, each fails
## sharedGlyphText: the change of the font within a text, the rank in the font's name and the
## rank in `faceGlyphs`. Without the check of the point, refusedFontText failed for "".
## There was no turn by an angle. Removed one at a time: the table of quarter turns failed
## quarterTurns; the rule for tiny angles failed tinyTurns; the checks of the angle and of
## the point failed refusedTurns.
## A turn point too far away was refused as "transform tx" and "transform ty". Removing the
## check of either shift failed farTurns.

import std/[assertions, strutils, unicode]
import nimPDFio
import nimPDFio/geometry
from nimPDFio/content import FaceGlyph, faceGlyphs
from nimPDFio/limits import PdfUnsupportedError
import ./fuzz/ffontsfnt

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

let face = triangleFont([(ord(' '), 4), (ord('A'), 1), (ord('B'), 2), (0x1F600, 3)])

block shownFontText:
  # A code is the number of the glyph, in four digits. A copy of a font is the same font.
  let other = triangleFont([(ord('A'), 258)])
  var c: Content
  c.text(12.5, 30, face, 10, "BA\u{1F600}")
  let copied = face
  c.text(0, 0, other, 8, "A")
  c.text(0, 9, copied, 10, "A  ")
  doAssert c.bytes == """
BT /F1 10 Tf 12.5 30 Td <000200010003> Tj ET
BT /F2 8 Tf 0 0 Td <0102> Tj ET
BT /F1 10 Tf 0 9 Td <000100040004> Tj ET
"""
  doAssert c.faces == @[face, other] and c.fonts == {}
  doAssert c.faceGlyphs ==
    @[
      FaceGlyph(face: 0, glyph: 2),
      FaceGlyph(face: 0, glyph: 1),
      FaceGlyph(face: 0, glyph: 3),
      FaceGlyph(face: 1, glyph: 258),
      FaceGlyph(face: 0, glyph: 4),
    ]

block refusedFontText:
  # Each comes after a letter that is new to the page, in a font that is new or known.
  for known in [false, true]:
    var c: Content
    c.text(0, 0, sfCourier, 12, "before")
    if known:
      c.text(0, 0, face, 12, "A")
    let before = c
    try:
      c.text(1, 2, face, 9, "B€")
      doAssert false, "accepted U+20AC"
    except PdfEncodingError as e:
      doAssert e.rune == Rune(0x20AC)
    doAssert c == before
    for (text, name) in [
      ("Bא", "text from right to left"),
      ("Bक", "text whose letters join or change places"),
    ]:
      try:
        c.text(1, 2, face, 9, text)
        doAssert false, "accepted " & text
      except PdfUnsupportedError as e:
        doAssert e.feature == name
      doAssert c == before, text
    for bad in ["B\xFF", "B\xED\xA0\x80"]:
      doAssertRaises PdfValueError:
        c.text(1, 2, face, 9, bad)
    for text in ["", "B"]:
      for bad in [NaN, Inf, -Inf, 0.0, -1.0, 1e-9, 1e13]:
        doAssertRaises PdfValueError:
          c.text(1, 2, face, bad, text)
      for bad in [NaN, Inf, -Inf, 1e13]:
        doAssertRaises PdfValueError:
          c.text(bad, 2, face, 9, text)
        doAssertRaises PdfValueError:
          c.text(1, bad, face, 9, text)
      doAssertRaises PdfValueError:
        c.text(1, 2, FontFace(), 9, text)
    doAssert c == before
    # The font and its letters get the numbers that they would have had.
    c.text(1, 2, face, 9, "B")
    doAssert c.faces == @[face]
    doAssert c.faceGlyphs[^1] == FaceGlyph(face: 0, glyph: 2)

block sharedGlyphText:
  # Three characters of one drawing. The codes are the glyph's, whichever font name is on.
  let shared = triangleFont([(0x2D, 1), (0x35, 2), (0x2010, 1), (0x2212, 1)])
  var c: Content
  c.text(12.5, 30, shared, 10, "5-\u2212\u22125\u2010")
  c.text(1, 2, shared, 9, "\u2212")
  doAssert c.bytes ==
    "BT /F1 10 Tf 12.5 30 Td <00020001> Tj /F1T2 10 Tf <00010001> Tj " &
    "/F1 10 Tf <0002> Tj /F1T1 10 Tf <0001> Tj ET\n" &
    "BT /F1T2 9 Tf 1 2 Td <0001> Tj ET\n", c.bytes
  doAssert c.faces == @[shared]
  doAssert c.faceGlyphs ==
    @[
      FaceGlyph(face: 0, glyph: 2),
      FaceGlyph(face: 0, glyph: 1),
      FaceGlyph(face: 0, glyph: 1, rank: 2),
      FaceGlyph(face: 0, glyph: 1, rank: 1),
    ]
  # The second font of the page has names of its own.
  var second: Content
  second.text(0, 0, face, 9, "A")
  second.text(0, 0, shared, 9, "\u2010")
  doAssert "/F2T1 9 Tf" in second.bytes

block emptyFontText:
  var c: Content
  c.text(1, 2, face, 9, "")
  doAssert c == Content()

block discardedFontText:
  let other = triangleFont([(ord('A'), 1)])
  var c: Content
  c.text(0, 0, face, 12, "A")
  let before = c
  doAssertRaises PdfValueError:
    c.saved:
      c.text(0, 0, face, 12, "B")
      c.text(0, 0, other, 12, "A")
      c.line(0, 0, 1, 1, -1)
  doAssert c == before
  c.text(0, 0, other, 12, "A")
  doAssert c.bytes.endsWith("BT /F2 12 Tf 0 0 Td <0001> Tj ET\n")
  # A refused script is no PdfValueError: what the block drew before it stays.
  var kept: Content
  doAssertRaises PdfUnsupportedError:
    kept.saved:
      kept.text(0, 0, face, 12, "A")
      kept.text(0, 0, face, 12, "Bא")
  doAssert kept.bytes == "q\nBT /F1 12 Tf 0 0 Td <0001> Tj ET\nQ\n"
  doAssert kept.faceGlyphs == @[FaceGlyph(face: 0, glyph: 1)]

block sameTextInAnotherFont:
  let twin = triangleFont([(ord('A'), 1)])
  var one, other: Content
  one.text(0, 0, face, 12, "A")
  other.text(0, 0, twin, 12, "A")
  doAssert one.bytes == other.bytes and one != other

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
  doAssert not declared(nimPDFio.faceGlyphs) and declared(nimPDFio.faces),
    "the facade exported faceGlyphs"
  doAssert not declared(nimPDFio.addFaceName) and not declared(nimPDFio.rankedGlyphs),
    "the facade exported how characters of one glyph are told apart"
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

proc turned(degrees: float64, x = 0.0, y = 0.0): string =
  var c: Content
  c.saved:
    c.rotate(degrees, x, y)
  result = c.bytes

proc matrices(c: Content): seq[Matrix] =
  result = @[]
  for line in c.bytes.splitLines:
    if line.endsWith(" cm"):
      let parts = line.split(' ')
      var m: Matrix
      for i in 0 .. 5:
        m[i] = parseFloat(parts[i])
      result.add m

proc lands(c: Content, x, y: float64): Point =
  # The last matrix written is the first that a point goes through.
  result = Point(x: x, y: y)
  let all = c.matrices
  for i in countdown(all.high, 0):
    result = all[i].apply(result.x, result.y)

proc near(a: Point, x, y: float64): bool =
  abs(a.x - x) < 1e-5 and abs(a.y - y) < 1e-5

block quarterTurns:
  for (degrees, written) in [
    (0.0, "1 0 0 1"),
    (90.0, "0 1 -1 0"),
    (180.0, "-1 0 0 -1"),
    (270.0, "0 -1 1 0"),
    (360.0, "1 0 0 1"),
    (-90.0, "0 -1 1 0"),
    (-0.0, "1 0 0 1"),
    (-360.0, "1 0 0 1"),
    (3600090.0, "0 1 -1 0"),
  ]:
    doAssert turned(degrees) == "q\n" & written & " 0 0 cm\nQ\n", turned(degrees)
  doAssert turned(90, 10, 20) == "q\n0 1 -1 0 30 10 cm\nQ\n"
  doAssert turned(180, 10, 20) == "q\n-1 0 0 -1 20 40 cm\nQ\n"

block farTurns:
  # The turn point is in range, but the shift it asks for is past 1e12.
  var c: Content
  c.saved:
    for (x, y, named) in [(1e12, 0.0, "turn shift x"), (0.0, 1e12, "turn shift y")]:
      try:
        c.rotate(180, x, y)
        doAssert false, "accepted " & named
      except PdfValueError as e:
        doAssert named in e.msg, e.msg
  doAssert c.bytes == "q\nQ\n"

block turnedPoints:
  const
    Cos30 = 0.8660254037844386
    Sin30 = 0.5
  for (degrees, cosine, sine) in [
    (0.0, 1.0, 0.0),
    (90.0, 0.0, 1.0),
    (180.0, -1.0, 0.0),
    (270.0, 0.0, -1.0),
    (360.0, 1.0, 0.0),
    (-90.0, 0.0, -1.0),
    (30.0, Cos30, Sin30),
  ]:
    for (cx, cy) in [(0.0, 0.0), (100.0, 50.0)]:
      var c: Content
      c.saved:
        c.rotate(degrees, cx, cy)
      for (dx, dy) in [(0.0, 0.0), (10.0, 0.0), (3.0, 7.0)]:
        let at = c.lands(cx + dx, cy + dy)
        doAssert at.near(cx + cosine * dx - sine * dy, cy + sine * dx + cosine * dy),
          $degrees & " around " & $(cx, cy) & " gave " & $at

block turnAfterTurn:
  # The second turns around a point of the system that the first has turned.
  var c: Content
  c.saved:
    c.rotate(90)
    c.rotate(90, 10, 0)
  doAssert c.lands(11, 0).near(-1, 10), $c.lands(11, 0)

block tinyTurns:
  for degrees in [1e-40, -1e-40, 5e-324]:
    doAssert turned(degrees) == "q\n1 0 0 1 0 0 cm\nQ\n", turned(degrees)

block refusedTurns:
  var c: Content
  doAssertRaises PdfValueError:
    c.rotate(90)
  doAssert c.bytes == ""
  c.saved:
    for (degrees, x, y, named) in [
      (NaN, 0.0, 0.0, "turn angle"),
      (Inf, 0.0, 0.0, "turn angle"),
      (-Inf, 0.0, 0.0, "turn angle"),
      (30.0, NaN, 0.0, "turn x"),
      (30.0, 0.0, Inf, "turn y"),
    ]:
      try:
        c.rotate(degrees, x, y)
        doAssert false, "accepted " & named
      except PdfValueError as e:
        doAssert named in e.msg, e.msg
  doAssert c.bytes == "q\nQ\n"
