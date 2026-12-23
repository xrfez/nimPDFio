## qpdf caught a shortened /Length. Removing the clip's Q hid the green square,
## and swapping red and blue changed the background in both renderers.
## Swapping the first two cities broke the pdftotext comparison.
import std/[assertions, os, osproc, strutils, tempfiles]
import nimPDFio

const
  Sheet = PageSize(width: 160, height: 128)
  Ticket = PageSize(width: 40, height: 20)
  Count = 3000
  Rows = ["Café", "Zürich", "Málaga"]

proc table(c: var Content) =
  c.text(8, 114, sfCourierBold, 10, "City")
  c.text(108, 114, sfCourierBold, 10, "Index")
  for i, city in Rows:
    let
      y = float64(100 - 14 * i)
      number = $(i + 1)
    c.line(8, y + 10, 148, y + 10, 0.5)
    c.text(8, y, sfCourier, 10, city)
    c.text(138 - sfCourier.textWidth(10, number), y, sfCourier, 10, number)

proc plot(c: var Content) =
  c.fillRect(0, 0, 160, 60, [1.0, 0.0, 0.0])
  var frame, wash, marker, curve: PdfPath
  frame.rect(0, 0, 40, 40)
  wash.rect(-10, -10, 60, 60)
  marker.rect(60, 10, 20, 20)
  curve.moveTo(110, 10)
  curve.lineTo(150, 10)
  curve.curveTo(150, 60, 110, 60, 110, 10)
  curve.close()
  c.saved:
    c.saved:
      c.transform(1, 0, 0, 1, 10, 10)
      c.clip(frame, frEvenOdd)
      c.setFill(rgb(0, 0, 1))
      c.fill(wash)
    # The marker is beyond the clip and must be drawn after restoring it.
    c.setFill(rgb(0, 1, 0))
    c.fill(marker)
    c.setOpacity(fill = 0.5, stroke = 0.75)
    c.setFill(rgb(0, 0, 1))
    c.setStroke(grey(0.25))
    c.fillStroke(curve, frEvenOdd)
    c.setLine(2, capRound, joinRound)
    c.setDash([4.0, 2.0])
    c.setStroke(cmyk(1, 0, 0, 0))
    c.stroke(marker)
    c.polyline([(65.0, 40.0), (80.0, 50.0), (95.0, 40.0)])

proc report(path, title: string, level: range[0 .. 9]) =
  var
    doc = initPdfDocument(title, "D:20261223", level)
    c: Content
  c.table()
  c.plot()
  doc.addPage(Sheet, c)
  doc.finish()
  writeFile(path, doc.take())

proc tickets(path: string) =
  var doc = initPdfDocument(level = 0)
  let file = open(path, fmWrite)
  defer:
    file.close()
  for page in 1 ..< Count:
    var c: Content
    c.fillRect(30, 10, 10, 10, [0.0, 1.0, 0.0])
    c.text(2, 5, sfCourier, 8, $page)
    doc.addPage(Ticket, c)
    file.write(doc.take())
  doc.addPage(Ticket, "0 0 1 rg 0 0 40 20 re f")
  doc.finish()
  file.write(doc.take())

proc run(tool: string, args: varargs[string]) =
  let child = startProcess(tool, args = args, options = {poParentStreams})
  defer:
    child.close()
  doAssert child.waitForExit() == 0, tool & " failed on " & $args

proc checkText(tool, pdf: string, many: bool) =
  let path = pdf & ".txt"
  run(tool, "-raw", "-enc", "UTF-8", pdf, path)
  let words = readFile(path).splitWhitespace()
  if many:
    doAssert words.len == Count - 1, pdf
    for i, word in words:
      doAssert word == $(i + 1), pdf & " page " & $(i + 1) & " gave " & word
  else:
    doAssert words == @["City", "Index", "Café", "1", "Zürich", "2", "Málaga", "3"],
      $words

proc checkPage(path: string, size: PageSize, page: int) =
  # At 72 dpi one point is one pixel. PPM rows start at the top.
  let
    width = int(size.width)
    height = int(size.height)
    header = "P6\n" & $width & " " & $height & "\n255\n"
    data = readFile(path)
  doAssert data.startsWith(header) and data.len == header.len + width * height * 3, path
  proc pixel(x, y: int, expected: array[3, int]) =
    let offset = header.len + 3 * ((height - 1 - y) * width + x)
    for i, value in expected:
      let actual = ord(data[offset + i])
      doAssert abs(actual - value) <= 8,
        path & " at " & $(x, y) & " channel " & $i & " expected " & $value & " got " &
          $actual

  if size == Sheet:
    pixel(55, 25, [255, 0, 0])
    pixel(25, 25, [0, 0, 255])
    pixel(70, 20, [0, 255, 0])
    pixel(130, 25, [128, 0, 128])
  elif page == Count:
    pixel(35, 15, [0, 0, 255])
  else:
    pixel(35, 15, [0, 255, 0])

proc render(tool, pdf: string, pages: int, poppler: bool) =
  let prefix = pdf & (if poppler: ".poppler" else: ".mupdf")
  if poppler:
    run(tool, "-r", "72", pdf, prefix)
  else:
    run(tool, "draw", "-q", "-r", "72", "-o", prefix & "-%d.ppm", pdf)
  let digits =
    if poppler:
      len($pages)
    else:
      1
  for page in 1 .. pages:
    let path = prefix & "-" & align($page, digits, '0') & ".ppm"
    checkPage(path, if pages == 1: Sheet else: Ticket, page)

proc checkDocuments() =
  let dir = createTempDir("pdf-", "")
  defer:
    removeDir(dir)
  report(dir / "plain.pdf", "Cities", 0)
  report(dir / "packed.pdf", "Cités 東京", 1)
  tickets(dir / "tickets.pdf")
  for name in ["qpdf", "pdftotext", "pdftoppm", "mutool"]:
    let tool = findExe(name)
    if tool.len == 0:
      when defined(linux):
        doAssert not existsEnv("CI"), name & " missing on Linux CI"
      echo "Skipping ", name, " (not installed)"
    else:
      for file in ["plain.pdf", "packed.pdf", "tickets.pdf"]:
        let
          pdf = dir / file
          many = file == "tickets.pdf"
        case name
        of "qpdf":
          run(tool, "--check", pdf)
        of "pdftotext":
          checkText(tool, pdf, many)
        else:
          render(tool, pdf, if many: Count else: 1, name == "pdftoppm")

block outside:
  checkDocuments()
