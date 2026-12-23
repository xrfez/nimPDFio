## The names Path and Color were ambiguous beside std/paths and std/colors.
## Transforms were rounded to six places: a far map moved and 1e-7 became 0.
## Leaving out the spelled-out exponent writes 1.5e-9, which PDF cannot read.
## Opacity was missing. Disabling reuse gave repeated names and removing
## resource rollback left unused names behind.
## PdfPath and saved were missing. Removing the current point, scope, number,
## dash or polyline checks separately admits invalid drawing operations.
## Disabling rollback leaves partial operators after an exception.
## Without the target check, saved closed the wrong page. Matching only the
## byte offset also let two pages close each other's blocks. Copying the whole
## drawing through a ref stranded an open block after indexed self-assignment.
## Catching every CatchableError widened the effects and discarded drawings.
## Painting an empty path raised. Removing its no-op check emitted a bare
## paint operator. The number check was missing for magnitudes below 1e-38.
## The old messages did not name the changed saved target or the open saved block.
## Closing on a copy must finish that copy and leave the original unfinished.

import std/[assertions, math, paths, strutils]
from std/colors import Color, `$`
import nimPDFio
from nimPDFio/content import takeBytes

template rejected(target, body: untyped) =
  block:
    let before = target
    doAssertRaises PdfValueError:
      body
    doAssert target == before, "partial drawing"

template rejectsOpenBlock(body: untyped) =
  block:
    var message = ""
    try:
      body
    except PdfValueError as e:
      message = e.msg
    doAssert message == "unfinished PDF graphics state: a saved block is still open",
      "wrong unfinished saved block result: " & message

block namesBesideStd:
  let (file, web) = (Path("plot.pdf"), Color(0xFF0000))
  var path: PdfPath
  path.rect(0, 0, 1, 1)
  let ink: PdfColor = rgb(1, 0, 0)
  var c: Content
  c.saved:
    c.setFill(ink)
    c.fill(path)
  doAssert c.bytes == "q\n1 0 0 rg\n0 0 1 1 re f\nQ\n"
  doAssert file.string == "plot.pdf" and $web == "#FF0000"

block shapes:
  var p: PdfPath
  p.moveTo(1, 2)
  p.lineTo(3, 4)
  p.curveTo(5, 6, 7, 8, 9, 10)
  p.close()
  p.rect(-1, 2, 3, 4)
  var c: Content
  c.stroke(p)
  c.fill(p)
  c.fill(p, frEvenOdd)
  c.fillStroke(p)
  c.fillStroke(p, frEvenOdd)
  const shape = "1 2 m 3 4 l 5 6 7 8 9 10 c h -1 2 3 4 re "
  doAssert c.bytes ==
    shape & "S\n" & shape & "f\n" & shape & "f*\n" & shape & "B\n" & shape & "B*\n"

block drawing:
  var p: PdfPath
  p.rect(0, 0, 30, 40)
  var c: Content
  c.saved:
    c.transform(2, 0, 0, 1, -1, 3.25)
    c.clip(p)
    c.setFill(grey(0.5))
    c.setStroke(rgb(1, 0, 0))
    c.setLine(2, capRound, joinBevel, 3)
    c.setDash([4.5, 0.0, 2.0], 1)
    c.saved:
      c.clip(p, frEvenOdd)
      c.setFill(cmyk(0, 0.25, 0, 1))
      c.setStroke(grey(0))
      c.setLine(1, capSquare, joinRound)
      c.setDash([])
      c.fillStroke(p)
    c.setFill(rgb(0, 1, 0))
    c.setStroke(cmyk(1, 0, 0, 0))
    c.setLine()
    c.polyline([(0.0, 0.0), (0.1, 1.0), (0.2, 0.0)])
  c.stroke(p)
  doAssert c.bytes == """
q
2 0 0 1 -1 3.25 cm
0 0 30 40 re W n
0.5 g
1 0 0 RG
2 w 1 J 2 j 3 M
[4.5 0 2] 1 d
q
0 0 30 40 re W* n
0 0.25 0 1 k
0 G
1 w 2 J 1 j 10 M
[] 0 d
0 0 30 40 re B
Q
0 1 0 rg
1 0 0 0 K
1 w 0 J 0 j 10 M
0 0 m 0.1 1 l 0.2 0 l S
Q
0 0 30 40 re S
"""

proc matrix(a, b, u, v, tx, ty: float64): seq[string] =
  ## The six operands of a transform, as written.
  var c: Content
  c.saved:
    c.transform(a, b, u, v, tx, ty)
  result = c.bytes.splitLines()[1].splitWhitespace()
  doAssert result.pop() == "cm" and result.len == 6

block farMap:
  # A metre at 1:100,000 in points, turned by 30 degrees.
  const
    scale = 72 / 0.0254 / 100_000
    far = 10_000_000.0
  let (a, b) = (scale * cos(PI / 6), scale * sin(PI / 6))
  for (tx, ty) in [(0.0, 0.0), (-far * (a - b), -far * (b + a))]:
    var n: seq[float64]
    for word in matrix(a, b, -b, a, tx, ty):
      n.add parseFloat(word)
    for (x, y) in [(far, 0.0), (0.0, far), (far, far), (-far, far)]:
      doAssert abs(n[0] * x + n[2] * y + n[4] - (a * x - b * y + tx)) < 0.001, "x moved"
      doAssert abs(n[1] * x + n[3] * y + n[5] - (b * x + a * y + ty)) < 0.001, "y moved"

block tinyScale:
  doAssert matrix(1e-7, 0, -0.0, 1e-7, 0, 0) ==
    ["0.0000001", "0", "0", "0.0000001", "0", "0"]
  doAssert matrix(1.5e-9, -2e-10, 1e12, -0.1, 1e-7, 0.1234567) ==
    ["0.0000000015", "-0.0000000002", "1000000000000", "-0.1", "0", "0.123457"]
  for bits in [0x3C00_0000_0000_0001'u64, 0xBE12_3456_789A_BCDE'u64]:
    let n = cast[float64](bits)
    let word = matrix(1, n, 0, 1, 0, 0)[1]
    doAssert parseFloat(word) == n, "not exact"
    doAssert word.allCharsInSet({'-', '.', '0' .. '9'}), "exponent in " & word

block transformLimit:
  for n in [1e-38, 1.1754943508222875e-38, -1.1754943508222875e-38]:
    let word = matrix(1, n, 0, 1, 0, 0)[1]
    doAssert word.len < 64 and parseFloat(word) == n, "small transform lost precision"
  var c: Content
  c.saved:
    for bad in [1e-39, -1e-39, 1e-300]:
      rejected(c):
        c.transform(1, 0, 0, bad, 0, 0)

block invalidPath:
  var p: PdfPath
  var c: Content
  rejected(p):
    p.lineTo(1, 2)
  rejected(p):
    p.curveTo(1, 2, 3, 4, 5, 6)
  rejected(p):
    p.close()
  rejected(p):
    p.moveTo(1, Inf)
  rejected(p):
    p.rect(1, 2, 3, 0)
  rejected(c):
    c.polyline([])
  rejected(c):
    c.polyline([(1.0, 1.0)])
  rejected(c):
    c.polyline([(1.0, 1.0), (2.0, NaN)])
  c.saved:
    rejected(c):
      c.clip(p)
  p.moveTo(0, 0)
  rejected(p):
    p.lineTo(1, -Inf)
  rejected(p):
    p.curveTo(1, 2, 3, 4, 5, 1e13)
  rejected(c):
    c.clip(p)
  rejected(c):
    c.transform(1, 0, 0, 1, 0, 0)
  rejected(c):
    c.setFill(grey(0))
  rejected(c):
    c.setStroke(grey(0))
  rejected(c):
    c.setLine()
  rejected(c):
    c.setDash([])

block invalidStyle:
  var c: Content
  c.saved:
    for bad in [-0.1, 1.1, NaN, Inf]:
      rejected(c):
        c.setStroke(grey(bad))
      rejected(c):
        c.setFill(rgb(0, bad, 1))
      rejected(c):
        c.setStroke(cmyk(0, 0, 0, bad))
    rejected(c):
      c.setLine(-1)
    rejected(c):
      c.setLine(mitreLimit = 0.9)
    rejected(c):
      c.setDash([0.0, 0.0])
    rejected(c):
      c.setDash([0.0000001])
    rejected(c):
      c.setDash([1.0, -1.0])
    rejected(c):
      c.setDash([1.0], -1)
    rejected(c):
      c.transform(1, 2, 3, 4, 5, NaN)
    for bad in [NaN, Inf, -1e13]:
      rejected(c):
        c.transform(1, 2, 3, bad, 5, 6)
    rejectsOpenBlock:
      discard c.bytes.len
    var d = initPdfDocument()
    rejectsOpenBlock:
      d.addPage(PageSize(width: 10, height: 10), c)
  rejected(c):
    c.saved:
      c.text(0, 0, sfCourier, 8, "lost")
      c.setLine(-1)

block earlyExit:
  var c: Content
  block done:
    c.saved:
      c.setLine()
      break done
  doAssert c.bytes == "q\n1 w 0 J 0 j 10 M\nQ\n"
  for _ in 1 .. 1:
    c.saved:
      c.setLine()
      continue
  doAssert c.bytes == repeat("q\n1 w 0 J 0 j 10 M\nQ\n", 2)

proc plot(c: var Content, p: PdfPath) {.raises: [PdfValueError].} =
  ## Every drawing call, in a proc that promises to raise one type.
  c.saved:
    c.transform(1, 0, 0, 1, 0, 0)
    c.clip(p)
    c.setLine()
    c.setDash([1.0])
    c.setFill(grey(0))
    c.setStroke(grey(0))
    c.setOpacity(0.5)
    c.stroke(p)
    c.fill(p)
    c.fillStroke(p)
    c.polyline([(0.0, 0.0), (1.0, 1.0)])
    c.line(0, 0, 1, 1, 1)
    c.fillRect(0, 0, 1, 1, [0.0, 0.0, 0.0])
    c.text(0, 0, sfCourier, 8, "x")

block narrowRaises:
  var p: PdfPath
  p.rect(0, 0, 1, 1)
  var c: Content
  c.plot(p)
  doAssert c.bytes.endsWith("(x) Tj ET\nQ\n")

proc leaveEarly(c: var Content, caught: bool) =
  c.saved:
    c.line(0, 0, 1, 1, 1)
    if caught:
      try:
        c.line(0, 0, 1, 1, NaN)
      except PdfValueError:
        return
    else:
      return
  doAssert false, "did not return"

block otherExits:
  const drawn = "q\nq 0 G 1 w 0 0 m 1 1 l S Q\nQ\n"
  for caught in [false, true]:
    var c: Content
    c.leaveEarly(caught)
    doAssert c.bytes == drawn, "return"
  template keeps(E: typedesc) =
    var c: Content
    doAssertRaises E:
      c.saved:
        c.line(0, 0, 1, 1, 1)
        raise newException(E, "not from drawing")
    doAssert c.bytes == drawn, $E

  keeps(IndexDefect)
  keeps(IOError)

const Line = "q 0 G 1 w 1 2 m 3 4 l S Q\n"

const ChangedTarget =
  "the target of saved changed inside the block: it ended on another Content than it began on"

template rejectsTarget(body: untyped) =
  var message = ""
  try:
    body
  except PdfValueError as error:
    message = error.msg
  doAssert message == ChangedTarget, "wrong saved target result: " & message

block reevaluatesTarget:
  var c: Content
  var calls = 0
  proc target(): var Content =
    inc calls
    c

  target().saved:
    c.setLine()
  doAssert calls == 2, "saved did not evaluate the target at both ends"
  doAssert c.bytes == "q\n1 w 0 J 0 j 10 M\nQ\n"

block growingLastIndex:
  var pages = newSeq[Content](1)
  rejectsTarget:
    pages[^1].saved:
      pages[^1].line(1, 2, 3, 4, 1)
      pages.add Content()
      pages[^1].line(1, 2, 3, 4, 1)
  doAssert pages[1].bytes == Line
  doAssertRaises PdfValueError:
    discard pages[0].bytes

block fixedIndex:
  var pages = newSeq[Content](1)
  pages[0].saved:
    pages[0].line(1, 2, 3, 4, 1)
    for _ in 1 .. 100:
      pages.add Content()
    pages[0].line(1, 2, 3, 4, 1)
  doAssert pages[0].bytes == "q\n" & Line & Line & "Q\n"
  for i in 1 .. pages.high:
    doAssert pages[i] == Content()

block changingIndex:
  var pages = newSeq[Content](2)
  pages[1].line(1, 2, 3, 4, 1)
  var k = 0
  rejectsTarget:
    pages[k].saved:
      pages[k].line(1, 2, 3, 4, 1)
      k = 1
      raise newException(IOError, "leaving the block")
  doAssert pages[1].bytes == Line
  doAssertRaises PdfValueError:
    discard pages[0].bytes

block replacedTarget:
  var c: Content
  rejectsTarget:
    c.saved:
      c.setLine()
      c = Content()
  doAssert c == Content() and c.bytes == ""
  var moved: Content
  rejectsTarget:
    c.saved:
      c.setLine()
      moved = move(c)
  doAssert c.bytes == ""
  doAssertRaises PdfValueError:
    discard moved.bytes

block sameOffset:
  var pages = newSeq[Content](2)
  var k = 1
  pages[0].saved:
    rejectsTarget:
      pages[k].saved:
        pages[k].line(1, 2, 3, 4, 1)
        k = 0
    pages[0].setLine()
  doAssert pages[0].bytes == "q\n1 w 0 J 0 j 10 M\nQ\n"
  doAssertRaises PdfValueError:
    discard pages[1].bytes

block selfAssignment:
  var pages = newSeq[Content](1)
  var j = 0
  pages[0].saved:
    pages[0] = pages[j]
    pages[0].line(1, 2, 3, 4, 1)
  doAssert pages[0].bytes == "q\n" & Line & "Q\n",
    "self-assignment stranded an open block"

block copies:
  var c, inner: Content
  c.saved:
    c.setOpacity(0.5)
    inner = c
  doAssertRaises PdfValueError:
    discard inner.bytes
  var other = c
  other.saved:
    other.setOpacity(0.25)
  other.line(1, 2, 3, 4, 1)
  doAssert c.bytes == "q\n/GS1 gs\nQ\n" and c.opacities.len == 1, "shared drawing"
  doAssert other.bytes == c.bytes & "q\n/GS2 gs\nQ\n" & Line

block endingOnCopy:
  var pages = @[Content()]
  pages[^1].saved:
    pages.add pages[^1]
    pages[^1].line(1, 2, 3, 4, 1)
  doAssert pages[^1].bytes == "q\n" & Line & "Q\n", "copied block did not close"
  rejectsOpenBlock:
    discard pages[0].bytes

block takenBytes:
  var c: Content
  c.saved:
    c.setOpacity(0.5)
    let before = c
    rejectsOpenBlock:
      discard c.takeBytes()
    doAssert c == before, "taking an unfinished stream changed it"
  let at = c.bytes[0].addr
  let bytes = c.takeBytes()
  doAssert bytes == "q\n/GS1 gs\nQ\n" and bytes[0].addr == at, "copied"
  doAssert c.bytes == "" and c.opacities.len == 1
  var unused: Content
  doAssert unused.takeBytes() == ""

block emptyPath:
  let p = PdfPath()
  var c: Content
  c.stroke(p)
  for rule in FillRule:
    c.fill(p, rule)
    c.fillStroke(p, rule)
  doAssert c == Content(), "painted an empty path"

block longTrace:
  var points = newSeq[tuple[x, y: float64]](1_000_000)
  for i in 0 ..< points.len:
    points[i] = (float64(i) * 0.001, float64(i mod 2))
  var c: Content
  c.polyline(points)
  doAssert c.bytes.startsWith("0 0 m 0.001 1 l ")
  doAssert c.bytes.endsWith("999.999 1 l S\n")
  doAssert c.bytes.count(" l ") == points.high

block opacity:
  var c: Content
  rejected(c):
    c.setOpacity()
  rejected(c):
    c.saved:
      c.setOpacity(0.1, 0.9)
      c.setOpacity(0, NaN)
  c.saved:
    for bad in [-0.1, 1.1, NaN, Inf]:
      rejected(c):
        c.setOpacity(bad, 0)
      rejected(c):
        c.setOpacity(0, bad)
    c.setOpacity(fill = 0)
    rejected(c):
      c.saved:
        c.setOpacity(0.1, 0.9)
        c.setLine(-1)
    c.setOpacity(stroke = 0)
    c.setOpacity(0.1, 0.9)
    c.setOpacity(0, 1)
    c.setOpacity()
  doAssert c.bytes == "q\n/GS1 gs\n/GS2 gs\n/GS3 gs\n/GS1 gs\n/GS4 gs\nQ\n",
    "opacity names"
  doAssert c.opacities ==
    @[
      Opacity(fill: 0, stroke: 1),
      Opacity(fill: 1, stroke: 0),
      Opacity(fill: 0.1, stroke: 0.9),
      Opacity(fill: 1, stroke: 1),
    ]
