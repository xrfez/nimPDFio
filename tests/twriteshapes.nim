## Opacity was missing. Disabling reuse gave repeated names and removing
## resource rollback left unused names behind.
## Path and saved were missing. Removing the current point, scope, number,
## dash or polyline checks separately admits invalid drawing operations.
## Disabling rollback leaves partial operators after an exception.

import std/[assertions, strutils]
import nimPDFio

template rejected(target, body: untyped) =
  block:
    let before = target
    doAssertRaises PdfValueError:
      body
    doAssert target == before, "partial drawing"

block paths:
  var p: Path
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
  var p: Path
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

block invalidPath:
  var p: Path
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
    c.stroke(p)
  rejected(c):
    c.fill(p)
  rejected(c):
    c.fillStroke(p)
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
    doAssertRaises PdfValueError:
      discard c.bytes.len
    var d = initPdfDocument()
    doAssertRaises PdfValueError:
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
