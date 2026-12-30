## Writes documents and has qpdf, Poppler and MuPDF check, read and draw them; a
## program that is absent is skipped, except on Linux with CI set, where that
## fails. Another program of the same name counts as absent. What pdftoppm draws
## for Symbol and ZapfDingbats is checked where fontconfig has fonts with their
## signs, which Linux CI must have.
##
## qpdf caught a shortened /Length. Removing the clip's Q hid the green square,
## and swapping red and blue changed the background in both renderers.
## Swapping the first two cities broke the pdftotext comparison.
## pdfinfo caught a missing /Info and a title with its byte pairs swapped.
## The sampled points caught `stroke`, `polyline` or `line` painting nothing, a
## line width of 0, a CMYK stroke written as `k`, `B*` written as `f*`, each
## even-odd operator swapped with its non-zero one, a curve's control points
## swapped, `close` doing nothing, a lost dash phase, wrong caps and joins, and a
## transform with its scale or turn changed.
## The date check caught writing the local clock and offset in place of UTC.
## Each of these passed until a point was added for it: invisible text (`3 Tr`),
## a clip without its non-zero `W`, a cap's number written for the join, a rule
## of twice its width, and `line` drawing in black whatever the stroke colour.
## The pictures' points caught a CMYK JPEG without its /Decode, a missing soft mask,
## and a picture's x and y swapped.
## The PNGs' pixels caught a plain one with the wrong /Colors, without /DecodeParms, and
## with a palette said to be one colour shorter.
## The fonts' check caught Poppler giving no width to the euro and ornaments of
## the symbolic fonts, and MuPDF copying ZapfDingbats as its codes.
## Without the named differences, pdftoppm draws ✓ and leaves € and ❨❩ blank.
## The letters of DejaVu Sans, skipped where the font is not installed: pdftotext caught
## /ToUnicode with one half of a character past U+FFFF and /W left out, pdffonts a font
## without /FontFile2, and the pictures widths a tenth too small.
## Characters that share a glyph: with one font entry for all, both readers of text gave a
## hyphen for the minus sign.
## A page that mixes both kinds of font: with `fontResources` building the dictionary
## of a standard font itself, not by `fontObject`, pdftotext lost the Ω of Symbol.
## The layers: pdftoppm drew the hidden one over the page when /OFF was left out.
## The scanned page: pdfimages showed other pixels when a movable pixel or the place of the
## second region was wrong.
## The subsets of CFF fonts, with installed fonts where they are there: a page with the subset
## differed from that with the whole font when the accent of an accented letter was left out,
## when a subroutine that is called became empty, and with every offset one too large.
## The links: mutool gave other boxes when their corners were not put in order.
## Links that this library writes: pdfinfo tore an address with a blank that was not `%20`.
## A named place: mutool 1.27 prints `#nameddest=first` where 1.21 prints `#page=1`.
## Raw pages have no resources. qpdf and the blue ticket check that page.
## Six certificates, beside what openssl says of them: each fact that is compared failed when
## the reader gave another one, such as a path one longer or a key usage beside the right one.
## Signers that openssl believes or not: it caught names compared by their bytes, only the first
## issuer of a name tried, and each date, right, hash and key that was not looked at.
## Not asking a program what it is fails with another one first in PATH: Xpdf's
## pdftotext, or a qpdf that only exits 99. Not asking fontconfig fails with a
## FONTCONFIG_FILE that has DejaVu and no URW fonts: ZapfDingbats is blank in
## pdftoppm.
## qpdf names the version of each file: it caught a header that always says 1.7. It
## prints the trailer: it caught an /ID that was left out.
## qpdf protects files too: reading them caught strings and streams left encrypted, and
## what lies in an object stream decrypted a second time. qpdf --linearize --encrypt caught
## a one-writing file noted as an update that added /Encrypt.
## The documents of the guides, saved whole, are drawn as before: this caught arrays that
## were written backwards, and streams without their first byte.
import
  std/[
    algorithm, assertions, base64, options, os, osproc, sequtils, sets, strutils,
    tables, tempfiles, times,
  ]
from std/unicode import Rune, runes, `$`, `==`
import nimPDFio
import nimPDFio/crypto/[chain, cms, x509]
import nimPDFio/edit/[edit, whole]
import nimPDFio/images/jbig2
import nimPDFio/fonts/[cff, cffsubset, sfnt]
import ./fuzz/[ffontsfnt, fpng, fsignchain]
import ./[compilerpaths, mutoolplaces]
import ./makex509 except name
from ./timagejbig2generic import jbig2Page
from ./fuzz/fdocpages import fileOf
from ./fuzz/ffontcff import cffFont
from ./fuzz/ffontcffsubset import InstalledFonts, subsetParts
from ./fuzz/ffontcharstring import charstring

const
  Sheet = PageSize(width: 160, height: 128)
  Shapes = PageSize(width: 300, height: 220)
  Ticket = PageSize(width: 40, height: 20)
  Album = PageSize(width: 280, height: 120)
  Kinds = PageSize(width: 890, height: 340)
  KindsInRow = 10
  Dot = 4 # Points a pixel of a PNG. Poppler blends neighbours below four.
  Jpegs = currentSourcePath().parentDir / "data" / "jpeg"
  Count = 3000
  Rows = ["Café", "Zürich", "Málaga"]
  Created = "D:20261223202009Z" # What `creationDate` is in a file.
  Banner = PageSize(width: 620, height: 60)
  Cell = 5 # Pixels a side of the squares that two pictures of a text are compared by.
  Greeting = "Größe in µm, Ωμέγα, Русский текст 😀"
  DejaVu = [
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", # Debian, Ubuntu
    "/usr/share/fonts/TTF/DejaVuSans.ttf", # Arch
    "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf", # Fedora
  ]
  Black = [0, 0, 0]
  White = [255, 255, 255]
  Magenta = [255, 0, 255]

type Picture = object ## A rendered page. At 72 dpi one point is one pixel.
  path, data: string
  width, height, start: int

proc creationDate(): DateTime =
  # The zone has a fixed offset, whatever zone the machine is in. It is still the
  # day before in UTC.
  const East = initDuration(hours = 5, minutes = 45)

  proc fromTime(time: Time): ZonedTime {.tags: [], raises: [], gcsafe.} =
    ZonedTime(time: time, utcOffset: -int(East.inSeconds), isDst: false)

  proc fromClock(clock: Time): ZonedTime {.tags: [], raises: [], gcsafe.} =
    fromTime(clock - East)

  let zone = newTimezone("five and three quarter hours east", fromTime, fromClock)
  result = dateTime(2026, mDec, 24, 2, 5, 9, zone = zone)

proc table(c: var Content) =
  c.text(8, 114, sfCourierBold, 10, "City")
  c.text(108, 114, sfCourierBold, 10, "Index")
  for i, city in Rows:
    let
      y = float64(100 - 14 * i)
      number = $(i + 1)
    c.saved:
      if i == 1:
        c.setStroke(rgb(1, 0, 1))
      c.line(8, y + 10, 148, y + 10, 8)
    c.text(8, y, sfCourier, 10, city)
    c.text(138 - sfCourier.textWidth(10, number), y, sfCourier, 10, number)

proc plot(c: var Content) =
  c.fillRect(0, 0, 160, 60, rgb(1, 0, 0))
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
    c.setLine(12)
    c.fillStroke(curve, frEvenOdd)

proc ring(x: float64): PdfPath =
  # Both rectangles run the same way round: only the even-odd rule leaves a hole.
  result = PdfPath()
  result.rect(x, 6, 40, 40)
  result.rect(x + 14, 20, 12, 12)

proc rings(c: var Content) =
  var x = 6.0
  for rule in FillRule:
    var wash: PdfPath
    wash.rect(x + 96, 6, 40, 50) # Reaches above the clip.
    c.fill(ring(x), rule)
    c.saved:
      c.setLine(6)
      c.setStroke(grey(0.5))
      c.fillStroke(ring(x + 48), rule)
    c.saved:
      c.clip(ring(x + 96), rule)
      c.fill(wash)
    x += 144

proc shapes(c: var Content) =
  c.rings()
  for i, (cap, join) in [
    (capButt, joinMitre), (capRound, joinBevel), (capSquare, joinRound)
  ]:
    let x = float64(24 + 72 * i)
    c.saved:
      c.setLine(40, cap, join)
      c.polyline([(x, 70.0), (x, 100.0), (x + 30, 100.0)])
  var dashes, curve, tile: PdfPath
  dashes.moveTo(10, 135)
  dashes.lineTo(230, 135)
  curve.moveTo(20, 155)
  curve.curveTo(20, 275, 50, 155, 110, 155)
  curve.close()
  tile.rect(0, 0, 20, 10)
  c.saved:
    c.setLine(10)
    c.stroke(curve)
    c.setDash([20.0, 10.0], phase = 10)
    c.setStroke(cmyk(1, 0, 0, 0))
    c.stroke(dashes)
    # Twice as long, three times as high, turned by the angle of a 3-4-5 triangle.
    c.transform(1.6, 1.2, -1.8, 2.4, 170, 165)
    c.fill(tile)

proc report(path, title: string, level: range[0 .. 9]) =
  var
    doc = initPdfDocument(title, creationDate(), level)
    sheet, drawing: Content
  sheet.table()
  sheet.plot()
  doc.addPage(Sheet, sheet)
  drawing.shapes()
  doc.addPage(Shapes, drawing)
  doc.finish()
  writeFile(path, doc.take())

proc tickets(path: string) =
  var doc = initPdfDocument(compressionLevel = 0)
  let file = open(path, fmWrite)
  defer:
    file.close()
  for page in 1 ..< Count:
    var c: Content
    c.fillRect(30, 10, 10, 10, rgb(0, 1, 0))
    c.text(2, 5, sfCourier, 8, $page)
    doc.addPage(Ticket, c)
    file.write(doc.take())
  doc.addPage(Ticket, "0 0 1 rg 0 0 40 20 re f")
  doc.finish()
  file.write(doc.take())

proc quarters(colors: array[4, string]): string =
  ## Pixels of a 40 x 40 picture: top left, top right, bottom left, bottom right.
  result = ""
  for y in 0 ..< 40:
    for x in 0 ..< 40:
      result.add colors[2 * (y div 20) + x div 20]

proc pictures(path: string) =
  var doc = initPdfDocument()

  proc jpeg(name: string): ImageHandle =
    doc.addJpeg(readFile(Jpegs / name & ".jpg"))

  let
    greys = quarters(["\x00", "\x50", "\xA0", "\xF0"])
    colors = quarters(["\xFF\x00\x00", "\x00\xFF\x00", "\x00\x00\xFF", "\xFF\xFF\x00"])
    alpha = quarters(["\xFF", "\x80", "\x00", "\x40"])
    grey = doc.addImage(40, 40, 1, greys)
    color = doc.addImage(40, 40, 3, colors)
    greyMasked = doc.addImage(40, 40, 1, greys, alpha)
    colorMasked = doc.addImage(40, 40, 3, colors, alpha)
  var c: Content
  c.fillRect(100, 60, 100, 50, rgb(0, 0, 1)) # Shows through the masks.
  c.image(grey, 10, 65, 40, 40)
  c.image(color, 55, 65, 40, 40)
  c.image(greyMasked, 105, 65, 40, 40)
  c.image(colorMasked, 150, 65, 40, 40)
  c.saved:
    # A quarter turn to the left at half the size.
    c.transform(0, 0.5, -0.5, 0, 230, 65)
    c.image(color, 0, 0, 40, 40)
  c.saved:
    c.setOpacity(fill = 0.5)
    c.image(grey, 235, 65, 40, 40)
  c.image(jpeg("grey_64x48_q75"), 5, 5, 64, 48)
  c.image(jpeg("ycc444_64x48_q95"), 74, 5, 64, 48)
  c.image(jpeg("rgb_64x48_q95"), 143, 5, 64, 48)
  c.image(jpeg("cmyk_32x24_q90"), 212, 5, 32, 24)
  c.image(jpeg("ycck_32x24_q90"), 212, 32, 32, 24)
  c.image(jpeg("enc_cmyk_jfif_24x16"), 249, 5, 24, 16)
  doc.addPage(Album, c)
  doc.finish()
  writeFile(path, doc.take())

func corner(i: int): tuple[x, y: int] =
  ## Where the picture of the PNG kind at place `i` has its lower left corner.
  (3 + 88 * (i mod KindsInRow), 3 + 56 * (i div KindsInRow))

proc pngs(path: string) =
  ## One picture of each kind of PNG on white.
  var doc = initPdfDocument()
  var c: Content
  for i, kind in pngKinds():
    let
      s = kind.source
      (x, y) = corner(i)
    let picture = doc.addPng(encode(s, 2))
    c.image(picture, float(x), float(y), float(Dot * s.width), float(Dot * s.height))
  doc.addPage(Kinds, c)
  doc.finish()
  writeFile(path, doc.take())

proc run(tool: string, args: varargs[string]) =
  let child = startProcess(tool, args = args, options = {poParentStreams})
  defer:
    child.close()
  doAssert child.waitForExit() == 0, tool & " failed on " & $args

proc findPrograms(): Table[string, string] =
  ## Where each program is, and "" for one that is absent: not in PATH, or not
  ## the one meant. Git for Windows, for one, has Xpdf's pdftotext.
  result = initTable[string, string]()
  for (name, flag, answer, title) in [
    ("qpdf", "--version", "qpdf version", "qpdf"),
    ("pdfinfo", "-v", "Poppler", "Poppler's pdfinfo"),
    ("pdftotext", "-v", "Poppler", "Poppler's pdftotext"),
    ("pdftoppm", "-v", "Poppler", "Poppler's pdftoppm"),
    ("pdfimages", "-v", "Poppler", "Poppler's pdfimages"),
    ("mutool", "-v", "mutool version", "MuPDF's mutool"),
    ("openssl", "version", "OpenSSL 3", "OpenSSL 3"),
  ]:
    var tool = findExe(name)
    # Xpdf exits 99 after telling its version: only the words count.
    if tool.len > 0 and answer notin execCmdEx(quoteShellCommand([tool, flag])).output:
      tool = ""
    if tool.len == 0:
      when defined(linux):
        doAssert not existsEnv("CI"), title & " is absent on Linux CI"
      echo "Skipping ", title, " (absent)"
    result[name] = tool

proc hasSignFonts(): bool =
  ## True when fontconfig, which Poppler asks for a font that a file does not
  ## hold, names fonts with the signs of ZapfDingbats and Symbol.
  result = false
  let tool = findExe("fc-match")
  if tool.len > 0:
    let
      dingbats = execCmdEx(quoteShellCommand([tool, "ZapfDingbats"])).output
      symbols = execCmdEx(quoteShellCommand([tool, "Symbol"])).output
    result = "D050000L" in dingbats and "Standard Symbols" in symbols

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

proc checkInfo(tool, pdf, title, created: string) =
  # Raw dates do not depend on the time zone or the language of the machine.
  let (output, status) =
    execCmdEx(quoteShellCommand([tool, "-rawdates", "-enc", "UTF-8", pdf]), {poUsePath})
  doAssert status == 0, tool & " failed on " & pdf & ": " & output
  var foundTitle, foundDate: string
  for line in output.splitLines():
    if line.startsWith("Title:"):
      foundTitle = line.substr(len("Title:")).strip()
    elif line.startsWith("CreationDate:"):
      foundDate = line.substr(len("CreationDate:")).strip()
  doAssert foundTitle == title, pdf & " has the title " & foundTitle
  doAssert foundDate == created, pdf & " has the date " & foundDate

proc readPicture(path: string, size: PageSize): Picture =
  let
    width = int(size.width)
    height = int(size.height)
    header = "P6\n" & $width & " " & $height & "\n255\n"
  result = Picture(
    path: path, data: readFile(path), width: width, height: height, start: header.len
  )
  doAssert result.data.startsWith(header) and
    result.data.len == header.len + width * height * 3, path

func offset(p: Picture, x, y: int): int =
  # PPM rows start at the top.
  p.start + 3 * ((p.height - 1 - y) * p.width + x)

proc pixel(p: Picture, x, y: int, expected: array[3, int], tolerance = 8, what = "") =
  let offset = p.offset(x, y)
  for i, value in expected:
    let actual = ord(p.data[offset + i])
    doAssert abs(actual - value) <= tolerance,
      p.path & " " & what & " at " & $(x, y) & " channel " & $i & " expected " & $value &
        " got " & $actual

proc checkLabel(p: Picture, label: string, x, y: int) =
  # Each renderer has its own glyph shapes, so any dark pixel will do. The rows
  # looked at run from the baseline to just below the table rule over the label.
  var darkest = 255
  for row in y .. y + 4:
    for column in x ..< x + int(sfCourier.textWidth(10, label)):
      let offset = p.offset(column, row)
      darkest = min(darkest, ord(max(p.data.toOpenArray(offset, offset + 2))))
  doAssert darkest < 128,
    p.path & " has no dark pixel in " & label & " at " & $(x, y) & ", only " & $darkest

proc checkTable(p: Picture) =
  p.checkLabel("City", 8, 114)
  p.checkLabel("Index", 108, 114)
  for i, color in [Black, Magenta, Black]:
    let y = 100 - 14 * i
    p.pixel(80, y + 11, color) # Away from the rule's middle: a hairline misses it.
    p.checkLabel(Rows[i], 8, y)
    p.checkLabel($(i + 1), 132, y)
  p.pixel(80, 116, White) # Above the first rule: one twice as wide covers it.

proc checkSheet(p: Picture) =
  p.checkTable()
  p.pixel(55, 25, [255, 0, 0])
  p.pixel(25, 25, [0, 0, 255])
  p.pixel(70, 20, [0, 255, 0])
  p.pixel(130, 25, [128, 0, 128])
  p.pixel(130, 50, [112, 48, 48]) # The curve's edge, on the half outside the fill.

proc checkShapes(p: Picture) =
  for rule in FillRule:
    let left = 6 + 144 * rule.ord
    for x in [left, left + 48, left + 96]: # fill, fillStroke, clip
      p.pixel(x + 8, 26, Black)
      p.pixel(x + 20, 26, if rule == frEvenOdd: White else: Black)
    p.pixel(left + 48, 26, [128, 128, 128])
    p.pixel(left + 116, 50, White) # Outside the clip, within the wash.

  # Butt and mitre, then round and bevel, then square and round.
  for i, (capMiddle, capCorner, joinInner, joinCorner) in [
    (White, White, Black, Black),
    (Black, White, White, White),
    (Black, Black, Black, White),
  ]:
    let x = 24 + 72 * i
    p.pixel(x, 85, Black)
    p.pixel(x, 60, capMiddle)
    p.pixel(x - 18, 52, capCorner)
    p.pixel(x - 13, 111, joinInner)
    p.pixel(x - 18, 117, joinCorner)

  # Without the phase the gap and the dash change places.
  p.pixel(25, 135, White)
  p.pixel(35, 135, [0, 200, 245], tolerance = 60) # Each renderer has its own cyan.

  p.pixel(22, 194, Black) # The curve. With its control points swapped it is at x = 40.
  p.pixel(65, 155, Black) # The edge drawn by `close`.
  p.pixel(45, 170, White)

  # Two opposite corners of the turned tile and a point beyond its end.
  p.pixel(193, 190, Black)
  p.pixel(158, 186, Black)
  p.pixel(199, 205, White)

proc checkQuarters(p: Picture, x, y: int, colors: array[4, array[3, int]]) =
  ## The middle of each quarter of a 40 x 40 picture with its corner at (x, y).
  for i, color in colors:
    p.pixel(x + 10 + 20 * (i mod 2), y + 30 - 20 * (i div 2), color)

proc checkJpeg(p: Picture, name: string, left, bottom: int) =
  ## A 64 x 48 picture drawn a point a pixel, against the samples it decodes to.
  ## MuPDF gives them exactly; Poppler blends each with its neighbours.
  let
    isGrey = name.startsWith("grey")
    samples = readFile(Jpegs / name & (if isGrey: ".stored" else: ".rgb"))
  for (column, row) in [(4, 3), (58, 5), (30, 25), (6, 44), (59, 42)]:
    var color: array[3, int]
    for i in 0 .. 2:
      let at = row * 64 + column
      color[i] = ord(
        samples[
          if isGrey:
            at
          else:
            3 * at + i
        ]
      )
    p.pixel(left + column, bottom + 47 - row, color, tolerance = 40)

proc checkPictures(p: Picture) =
  const Blue = [0, 0, 255]
  p.checkQuarters(10, 65, [Black, [80, 80, 80], [160, 160, 160], [240, 240, 240]])
  p.checkQuarters(55, 65, [[255, 0, 0], [0, 255, 0], Blue, [255, 255, 0]])
  p.checkQuarters(105, 65, [Black, [40, 40, 168], Blue, [60, 60, 251]])
  p.checkQuarters(150, 65, [[255, 0, 0], [0, 128, 127], Blue, [64, 64, 191]])
  p.checkQuarters(
    235, 65, [[128, 128, 128], [168, 168, 168], [208, 208, 208], [248, 248, 248]]
  )
  # Turned to the left, the top right quarter comes to the top left.
  p.pixel(215, 80, [0, 255, 0])
  p.pixel(225, 80, [255, 255, 0])
  p.pixel(215, 70, [255, 0, 0])
  p.pixel(225, 70, Blue)
  p.checkJpeg("grey_64x48_q75", 5, 5)
  p.checkJpeg("ycc444_64x48_q95", 74, 5)
  p.checkJpeg("rgb_64x48_q95", 143, 5)
  # Ink taken for its opposite gives (12, 105, 109), (5, 109, 13) and (15, 12, 10).
  p.pixel(240, 26, [122, 15, 11], tolerance = 50)
  p.pixel(214, 35, [128, 14, 119], tolerance = 50)
  p.pixel(251, 7, [145, 157, 165], tolerance = 50)

func onWhite(s: PngSource): seq[array[3, int]] =
  ## The colours that the pixels of a PNG have on white paper.
  result = @[]
  let (pixels, alpha) = s.pixels
  let channels = pixels.len div (s.width * s.height)
  for at in 0 ..< s.width * s.height:
    let opacity =
      if alpha.len > 0:
        ord(alpha[at])
      else:
        255
    var color: array[3, int]
    for i, value in color.mpairs:
      let own = ord(pixels[channels * at + i mod channels])
      value = (own * opacity + 255 * (255 - opacity) + 127) div 255
    result.add color

proc checkPngs(p: Picture) =
  ## The middle of every pixel. The renderers may round a blend or 16 bits otherwise.
  for i, (name, s) in pngKinds():
    let (left, bottom) = corner(i)
    for at, color in s.onWhite:
      let
        x = left + Dot * (at mod s.width) + Dot div 2
        y = bottom + Dot * (s.height - 1 - at div s.width) + Dot div 2
      p.pixel(x, y, color, tolerance = 2, what = name)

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
    if pages == Count:
      let color =
        if page == Count:
          [0, 0, 255]
        else:
          [0, 255, 0]
      readPicture(path, Ticket).pixel(35, 15, color)
    elif pdf.endsWith("pngs.pdf"):
      readPicture(path, Kinds).checkPngs()
    elif pages == 1:
      readPicture(path, Album).checkPictures()
    elif page == 1:
      readPicture(path, Sheet).checkSheet()
    else:
      readPicture(path, Shapes).checkShapes()

type Placed = object ## A word the document of all fonts draws, and where.
  text: string
  font: StandardFont
  x, y: float64

proc fonts(path: string): seq[seq[Placed]] =
  ## For each font a page with a sample word and then every character it shows.
  result = @[]
  var doc = initPdfDocument()
  for font in StandardFont:
    var c: Content
    var words: seq[Placed] = @[]
    proc place(text: string, x, y: float64) =
      c.text(x, y, font, 20, text)
      words.add Placed(text: text, font: font, x: x, y: y)

    case font
    of sfSymbol:
      place("αβ∑", 30, 750)
    of sfZapfDingbats:
      place("✓", 30, 750)
    else:
      place("Waffle,", 30, 750)
    var n = 0
    # The two spaces and the soft hyphen are no words to a reader of text.
    for code in 0x21 .. 0xFFFF:
      if code notin [0xA0, 0xAD, 0x0394, 0x03A9, 0x03BC] and code notin 0xD800 .. 0xDFFF:
        let text = $Rune(code)
        if font.firstUnencodable(text) == -1:
          place(text, float64(30 + n mod 16 * 36), float64(710 - n div 16 * 40))
          inc n
    doc.addPage(PageSize(width: 612, height: 792), c)
    result.add words
  doc.finish()
  writeFile(path, doc.take())

func visible(text: string): seq[Rune] =
  result = @[]
  for r in text.runes:
    if int(r) notin [0x0C, 0x0A, 0x0D, 0x20]:
      result.add r
  result.sort(
    proc(a, b: Rune): int =
      cmp(int(a), int(b))
  )

proc checkCopy(pdf: string, page: int, extracted: string, words: seq[Placed]) =
  var drawn = ""
  for word in words:
    drawn.add word.text
  doAssert visible(extracted) == visible(drawn),
    pdf & " page " & $page & " gave " & extracted
  doAssert words[0].text in extracted, pdf & " lost " & words[0].text

proc checkWidths(boxes: string, words: seq[Placed]) =
  ## Each word Poppler reports is as wide as `textWidth` says.
  for word in words:
    # Regular Courier ± is a fixed 600 units, 13.8 pt at size 23. Poppler
    # reports 13.869 pt. The difference is Poppler's, so this sign is not compared.
    if not (word.font == sfCourier and word.text == "±"):
      var found = false
      for line in boxes.splitLines:
        if "<word " in line:
          let fields = line.split('"')
          let
            left = parseFloat(fields[1])
            baseline = 792 - word.y
          if abs(left - word.x) < 0.01 and
              baseline in parseFloat(fields[3]) .. parseFloat(fields[7]):
            found = true
            let
              width = parseFloat(fields[5]) - left
              expected = word.font.textWidth(20, word.text)
            doAssert abs(width - expected) < 0.01,
              $word.font & " " & word.text & " is " & $width & " wide, not " & $expected
      doAssert found, $word.font & " has no word at " & word.text

proc checkFonts(dir: string, programs: Table[string, string]) =
  let
    pdf = dir / "fonts.pdf"
    pages = fonts(pdf)
  for name in ["qpdf", "pdftotext", "mutool"]:
    let tool = programs[name]
    if tool.len > 0:
      for i, words in pages:
        let
          page = $(i + 1)
          output = dir / "fonts.txt"
        case name
        of "pdftotext":
          run(tool, "-raw", "-f", page, "-l", page, "-enc", "UTF-8", pdf, output)
          checkCopy(pdf, i + 1, readFile(output), words)
          run(tool, "-bbox", "-f", page, "-l", page, pdf, output)
          checkWidths(readFile(output), words)
        of "mutool":
          run(tool, "draw", "-q", "-F", "txt", "-o", output, pdf, page)
          checkCopy(pdf, i + 1, readFile(output), words)
      if name == "qpdf":
        run(tool, "--check", pdf)

proc dark(p: Picture, x0, y0, x1, y1: int): bool =
  ## True when the box holds a pixel that is not white.
  result = false
  for y in y0 .. y1:
    for x in x0 .. x1:
      let at = p.offset(x, y)
      if ord(p.data[at]) < 250 or ord(p.data[at + 1]) < 250 or ord(p.data[at + 2]) < 250:
        return true

proc checkNamedSigns(dir: string, programs: Table[string, string]) =
  ## The 15 signs Poppler's list omits: Symbol euro and ZapfDingbats U+2768 to U+2775.
  const
    Size = 28.0
    Page = PageSize(width: 640, height: 80)
  var signs: seq[tuple[font: StandardFont, text: string, x: float64]] = @[]
  signs.add (sfSymbol, "€", 24.0)
  for code in 0x2768 .. 0x2775:
    signs.add (sfZapfDingbats, $Rune(code), 24.0 + float64(signs.len) * 40)
  doAssert signs.len == 15
  var doc = initPdfDocument()
  var c: Content
  for sign in signs:
    c.text(sign.x, 28, sign.font, Size, sign.text)
  doc.addPage(Page, c)
  doc.finish()
  let pdf = dir / "signs.pdf"
  writeFile(pdf, doc.take())
  for (name, poppler) in [("pdftoppm", true), ("mutool", false)]:
    let tool = programs[name]
    if tool.len > 0:
      # MuPDF brings its own fonts; Poppler takes the machine's.
      if poppler and not hasSignFonts():
        when defined(linux):
          doAssert not existsEnv("CI"), "Linux CI has no fonts for Symbol, ZapfDingbats"
        echo "Skipping Symbol and ZapfDingbats in pdftoppm (no fonts with their signs)"
      else:
        let prefix = pdf & (if poppler: ".poppler" else: ".mupdf")
        if poppler:
          run(tool, "-r", "72", pdf, prefix)
        else:
          run(tool, "draw", "-q", "-r", "72", "-o", prefix & "-%d.ppm", pdf)
        let picture = readPicture(prefix & "-1.ppm", Page)
        for sign in signs:
          let
            advance = int(sign.font.textWidth(Size, sign.text))
            x = int(sign.x)
          doAssert picture.dark(x + 1, 26, x + advance - 1, 50),
            $sign.font & " " & sign.text & " is blank in " & picture.path

proc smallFile(w: var PdfWriter): PdfRef =
  ## Writes one empty page into `w` and returns the catalog.
  let
    tree = w.reserve()
    content = w.add(PdfDict(), "q Q")
    box = toPdf(@[toPdf(0), toPdf(0), toPdf(72), toPdf(72)])
    page = w.add(
      toPdf(
        initPdfDict(
          @[
            ("Type", toPdf(PdfName("Page"))),
            ("Parent", toPdf(tree)),
            ("MediaBox", box),
            ("Resources", toPdf(PdfDict())),
            ("Contents", toPdf(content)),
          ]
        )
      )
    )
  w.put(
    tree,
    toPdf(
      initPdfDict(
        @[
          ("Type", toPdf(PdfName("Pages"))),
          ("Kids", toPdf(@[toPdf(page)])),
          ("Count", toPdf(1)),
        ]
      )
    ),
  )
  result = w.add(
    toPdf(initPdfDict(@[("Type", toPdf(PdfName("Catalog"))), ("Pages", toPdf(tree))]))
  )

proc checkVersions(qpdf, dir: string) =
  for version in NewFileVersion:
    let pdf = dir / "version" & $version & ".pdf"
    var w = initPdfWriter(version)
    w.finish(w.smallFile())
    writeFile(pdf, w.take())
    let (output, status) = execCmdEx(quoteShellCommand([qpdf, "--check", pdf]))
    doAssert status == 0 and "PDF Version: " & $version in output, output

proc checkIdentity(qpdf, dir: string) =
  let pdf = dir / "identity.pdf"
  var w = initPdfWriter()
  let id = PdfFileId(original: "\1\xFE", current: "\2\xFD")
  w.finish(w.smallFile(), id = some(id))
  writeFile(pdf, w.take())
  run(qpdf, "--check", pdf)
  let (output, status) =
    execCmdEx(quoteShellCommand([qpdf, "--show-object=trailer", pdf]))
  doAssert status == 0 and "/ID [ <01fe> <02fd> ]" in output, output

proc checkTurn(dir: string, programs: Table[string, string]) =
  ## A word turned a quarter counterclockwise around its start reads upwards from there.
  ## Turning the other way in `rotate` failed this.
  let tool = programs["pdftotext"]
  if tool.len > 0:
    let pdf = dir / "turned.pdf"
    var doc = initPdfDocument()
    var c: Content
    c.saved:
      c.rotate(90, 100, 50)
      c.text(100, 50, sfCourier, 10, "Turned")
    doc.addPage(PageSize(width: 200, height: 200), c)
    doc.finish()
    writeFile(pdf, doc.take())
    run(tool, "-bbox", pdf, dir / "turned.txt")
    var found = false
    for line in readFile(dir / "turned.txt").splitLines:
      if "<word " in line:
        let fields = line.split('"')
        let
          xMin = parseFloat(fields[1])
          yMin = parseFloat(fields[3])
          xMax = parseFloat(fields[5])
          yMax = parseFloat(fields[7])
        # Poppler counts y from the top. The word is 36 points long and 10 high.
        doAssert xMin > 90 and xMax < 104 and abs(yMin - 114) < 0.01 and
          abs(yMax - 150) < 0.01, line
        found = true
    doAssert found, "pdftotext found no turned word"

proc after(lines: openArray[string], label: string): string =
  ## The rest of the first line that begins like this.
  result = "nothing"
  for line in lines:
    if result == "nothing" and line.startsWith(label):
      result = line.substr(label.len).strip

proc below(lines: openArray[string], label: string): string =
  ## The line under the name of an extension, and "" without that extension.
  result = ""
  for i, line in lines:
    if line.startsWith("X509v3 " & label & ":"):
      result = lines[i + 1]

proc spaced(bytes: string): string =
  ## Like "01:AF".
  result = ""
  for c in bytes:
    if result.len > 0:
      result.add ':'
    result.add ord(c).toHex(2)

proc compareSerial(serial: string, lines: openArray[string]) =
  let number = lines.after("Serial Number:")
  if number.len > 0:
    var value = 0
    for c in serial:
      value = value shl 8 or ord(c)
    if serial[0] >= '\x80':
      value -= 1 shl (8 * serial.len)
    doAssert number.startsWith($value & " ("), number
  else:
    # Longer than openssl's own numbers: the bytes, on a line of their own.
    let wide = lines[lines.find("Serial Number:") + 1]
    doAssert serial.strip(chars = {'\0'}).spaced == wide.toUpperAscii

proc compareAlgorithm(c: Certificate, lines: openArray[string]) =
  proc lowerName(digest: CmsDigest): string =
    ($digest.hash).replace("-", "").toLowerAscii

  let named = lines.after("Signature Algorithm:")
  let hash = c.algorithm.digest.lowerName
  case c.algorithm.scheme
  of csRsaPkcs1:
    doAssert named == hash & "WithRSAEncryption"
  of csEcdsa:
    doAssert named == "ecdsa-with-" & hash.toUpperAscii
  of csRsaPss:
    doAssert named == "rsassaPss" and lines.after("Hash Algorithm:") == hash
    let mask = "mgf1 with " & c.algorithm.maskDigest.lowerName
    doAssert lines.after("Mask Algorithm:") == mask
    let salt = lines.after("Salt Length: 0x").splitWhitespace[0]
    doAssert parseHexInt(salt) == c.algorithm.saltLen
  of csUnknown:
    doAssert false, named
  # The lines like "30:45:02:" behind the last label.
  var signature = ""
  for i in lines.find("Signature Value:") + 1 .. lines.high:
    if lines[i].len > 0 and lines[i].allCharsInSet(HexDigits + {':'}):
      signature.add lines[i].replace(":", "")
  doAssert signature.toUpperAscii == c.signature.toHex

proc compareExtensions(c: Certificate, lines: openArray[string]) =
  const Usages: array[KeyUsage, string] = [
    "Digital Signature", "Non Repudiation", "Key Encipherment", "Data Encipherment",
    "Key Agreement", "Certificate Sign", "CRL Sign", "Encipher Only", "Decipher Only",
  ]
  var constraints = ""
  if c.basicConstraints.isSome:
    let basic = c.basicConstraints.get
    constraints = "CA:" & ($basic.isCa).toUpperAscii
    if basic.maxPath.isSome:
      constraints.add ", pathlen:" & $basic.maxPath.get
  doAssert lines.below("Basic Constraints") == constraints

  var usages: seq[string] = @[]
  for usage in c.keyUsage.get({}):
    usages.add Usages[usage]
  doAssert lines.below("Key Usage") == usages.join(", ")

  # Not every release has a name for the second one.
  let purposes = lines.below("Extended Key Usage").multiReplace(
      ("E-mail Protection", "1.3.6.1.5.5.7.3.4"),
      ("Document Signing", "1.3.6.1.5.5.7.3.36"),
    )
  doAssert c.extendedKeyUsage.get(@[]).join(", ") == purposes
  doAssert lines.below("Subject Key Identifier") == c.subjectKeyId.spaced
  # Early releases write "keyid:" before it.
  let issuerKey = lines.below("Authority Key Identifier").replace("keyid:", "")
  doAssert issuerKey == c.authorityKeyId.spaced

  var unhandled: seq[string] = @[]
  for (label, number) in [
    ("X509v3 Name Constraints: critical", "2.5.29.30"),
    ("1.3.6.1.4.1.99999.1: critical", "1.3.6.1.4.1.99999.1"),
  ]:
    if label in lines:
      unhandled.add number
  doAssert c.unhandledCritical == unhandled

proc compareCertificate(data, shown: string) =
  ## `shown` is what `openssl x509 -text -pubkey` says.
  let c = data.toOpenArrayByte(0, data.high).parseCertificate
  var lines: seq[string] = @[]
  for line in shown.splitLines:
    lines.add line.strip
  doAssert lines.after("Version:").startsWith($c.version & " ")
  c.serial.compareSerial(lines)
  for (label, time) in [("Not Before:", c.notBefore), ("Not After :", c.notAfter)]:
    doAssert lines.after(label) == time.utc.format("MMM d HH:mm:ss yyyy") & " GMT"
  for (label, name) in [("Issuer:", c.issuer), ("Subject:", c.subject)]:
    let theirs = lines.after(label)
    if "CN=" in theirs:
      doAssert "CN=" & name.text in theirs.split(','), theirs
    else:
      doAssert name.text.replace(", ", ",") == theirs
  doAssert "KEY-----" & encode(c.publicKey) & "-----END" in lines.join
  c.compareAlgorithm(lines)
  c.compareExtensions(lines)

proc checkCertificates(openssl, dir: string) =
  let path = dir / "certificate.der"
  for certificate in [Root, Mid, Signer, Pss, Old, Late]:
    writeFile(path, certificate)
    let (shown, status) = execCmdEx(
      quoteShellCommand(
        [
          openssl, "x509", "-inform", "DER", "-in", path, "-noout", "-text", "-pubkey",
          "-nameopt", "utf8,sep_comma_plus,sname",
        ]
      )
    )
    doAssert status == 0, shown
    compareCertificate(certificate, shown)

proc checkLayers(dir: string, programs: Table[string, string]) =
  ## A green page, and a red layer over all of it that is hidden or not. A blue square
  ## belongs to a layer that shows, a black one to that layer inside the red one.
  const Red = [255, 0, 0]
  for visible in [false, true]:
    let pdf = dir / "layers" & $visible & ".pdf"
    var doc = initPdfDocument()
    let
      cover = doc.addLayer("Cover", visible = visible)
      marks = doc.addLayer("Marks", locked = true, parent = cover)
    var c: Content
    c.fillRect(0, 0, 40, 20, rgb(0, 1, 0))
    c.layer(cover):
      c.fillRect(0, 0, 40, 20, rgb(1, 0, 0))
      c.layer(marks):
        c.fillRect(25, 5, 10, 10, grey(0))
    c.layer(marks):
      c.fillRect(5, 5, 10, 10, rgb(0, 0, 1))
    doc.addPage(Ticket, c)
    doc.finish()
    writeFile(pdf, doc.take())
    if programs["qpdf"].len > 0:
      run(programs["qpdf"], "--check", pdf)
    for (name, poppler) in [("pdftoppm", true), ("mutool", false)]:
      let tool = programs[name]
      if tool.len > 0:
        let prefix = pdf & "." & name
        if poppler:
          run(tool, "-r", "72", pdf, prefix)
        else:
          run(tool, "draw", "-q", "-r", "72", "-o", prefix & "-%d.ppm", pdf)
        let picture = readPicture(prefix & "-1.ppm", Ticket)
        picture.pixel(
          20,
          10,
          if visible:
            Red
          else:
            [0, 255, 0],
        )
        picture.pixel(
          30,
          10,
          if visible:
            Black
          else:
            [0, 255, 0],
        )
        picture.pixel(10, 10, [0, 0, 255])

proc linkFile(): string =
  ## Two pages with ten links each, to the web, to a page and to named places.
  var annots: array[2, string]
  for i in 0 ..< 20:
    let
      (left, right) = (10 + i, 60 + 2 * i)
      (bottom, top) = (10 * i, 10 * i + 8)
      rect =
        if i mod 3 == 0:
          @[right, top, left, bottom]
        else:
          @[left, bottom, right, top]
      leads =
        case i mod 4
        of 0:
          "/A<</S/URI/URI(http://a.example/" & $i & ")>>"
        of 1:
          "/Dest[4 0 R/Fit]"
        of 2:
          "/Dest(first)"
        else:
          "/A<</S/GoTo/D(second)>>"
    annots[i div 10].add "<</Type/Annot/Subtype/Link/Border[0 0 0]/Rect[" &
      rect.join(" ") & "]" & leads & ">>"
  result = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R/Names<</Dests 5 0 R>>>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 300]/Resources<<>>>>",
      "<</Type/Page/Parent 2 0 R/Annots[" & annots[0] & "]>>",
      "<</Type/Page/Parent 2 0 R/Annots[" & annots[1] & "]>>",
      "<</Names[(first)[3 0 R/Fit](second)[4 0 R/Fit]]>>",
    ],
    "<</Root 1 0 R/Size 6>>",
  )

proc writtenLinks(): string =
  ## Two pages with ten links each that `link` writes, to the web and to either page.
  var doc = initPdfDocument()
  for page in 0 .. 1:
    var c: Content
    for i in 0 ..< 10:
      let target =
        if i mod 2 == 0:
          toWeb("https://a.example/a b/ü/" & $i)
        else:
          toPage(i div 2 mod 2)
      c.link(float64(10 + i), float64(10 * i), 50, 8, target, "Number " & $i)
    doc.addPage(PageSize(width: 300, height: 300), c)
  doc.finish()
  doc.take()

proc checkLinks(
    dir: string,
    programs: Table[string, string],
    data: string,
    named: openArray[(string, int)] = [],
) =
  ## Holds the boxes and targets of links, and the `named` places with their pages, against
  ## what other programs say of them.
  const Script = """
    var file = new PDFDocument(scriptArgs[0]);
    for (var i = 0; i < file.countPages(); ++i) {
      var links = file.loadPage(i).getLinks();
      for (var j = 0; j < links.length; ++j)
        print(i, box(links[j]).join(" "), uri(links[j]));
    }
    // Newer versions have calls in place of the fields.
    function box(link) { return link.getBounds ? link.getBounds() : link.bounds; }
    function uri(link) { return link.getURI ? link.getURI() : link.uri; }"""
  let pdf = dir / "links.pdf"
  writeFile(pdf, data)
  if programs["qpdf"].len > 0:
    run(programs["qpdf"], "--check", pdf)
  var
    r = openPdf(data)
    names = PdfNames()
    addresses, ours: seq[string]
  let pages = r.readPages
  for i in 0 ..< pages.pageCount:
    let page = r.page(pages, i)
    for item in r.annotations(pages, names, page):
      let box = item.box.get
      # MuPDF counts from the upper edge of the page.
      ours.add [
        $i,
        $int(box.left),
        $int(page.cropBox.top - box.top),
        $int(box.right),
        $int(page.cropBox.top - box.bottom),
        if item.target.kind == tgWeb:
          item.target.address
        else:
          "#page=" & $(item.target.page.get + 1),
      ].join(" ")
      if item.target.kind == tgWeb:
        addresses.add $(i + 1) & " " & item.target.address
  doAssert ours.len == 20
  if programs["pdfinfo"].len > 0:
    let shown = execProcess(programs["pdfinfo"], args = ["-url", pdf], options = {})
    var theirs: seq[string] = @[]
    for line in shown.splitLines:
      let words = line.splitWhitespace
      if words.len == 3 and words[1] == "Annotation":
        theirs.add words[0] & " " & words[2]
    doAssert theirs == addresses, shown
    let places = execProcess(programs["pdfinfo"], args = ["-dests", pdf], options = {})
    for (name, page) in named:
      let target = r.target(pages, names, initPdfDict(@{"Dest": toPdf(name)}))
      doAssert target.page == some(page)
      doAssert places.splitLines.anyIt(
        it.splitWhitespace.join(" ") == $(page + 1) & " [ Fit ] \"" & name & "\""
      ), places
  if programs["mutool"].len > 0:
    writeFile(dir / "links.js", Script)
    let shown = execProcess(
      programs["mutool"], args = ["run", dir / "links.js", pdf], options = {}
    )
    var theirs: seq[string] = @[]
    for line in shown.splitLines:
      if line.len > 0 and line[0] in Digits:
        theirs.add mutoolPlace(line, r, pages, names)
    doAssert theirs == ours, shown

proc checkTrust(openssl, dir: string) =
  ## Whether openssl believes a signer exactly when `findTrust` has no doubt.
  const
    Now = 1_800_000_000 # In January 2027.
    Listed = "-partial_chain" # A listed certificate that is no root ends the way too.
    Strong = "-auth_level 2" # Refuses weak hashes and keys.
    Mail = "-purpose smimesign"
    Long = "link0 link1 link2 link3 link4 link5 link6 link7"
  let path = dir / "chain-"

  proc write(name: string, certificates: seq[string]) =
    var pem = ""
    for der in certificates:
      pem.add "-----BEGIN CERTIFICATE-----\n" & encodeMime(der) &
        "\n-----END CERTIFICATE-----\n"
    writeFile(path & name, pem)

  proc compare(signer, others, trusted: string, options = "", at = Now) =
    proc named(names: string): seq[string] =
      for name in names.splitWhitespace:
        result.add Certificates[name]

    let found =
      findTrust(Certificates[signer], others.named, trusted.named, fromUnix(at))
    write("signer", signer.named)
    write("trusted", trusted.named)
    var command = @[
      openssl,
      "verify",
      "-no-CApath",
      "-no-CAstore",
      "-attime",
      $at,
      "-CAfile",
      path & "trusted",
    ]
    command.add options.splitWhitespace
    if others.len > 0:
      write("others", others.named)
      command.add ["-untrusted", path & "others"]
    command.add path & "signer"
    let (output, status) = execCmdEx(quoteShellCommand(command))
    doAssert (status == 0) == (found.doubts == {}),
      signer & " | " & others & " | " & trusted & ": " & $found.doubts & "\n" & output

  # The way.
  compare("signer", "mid", "root")
  compare("signerTwo", "two one", "root")
  compare("signerTwo", "one two", "root")
  compare("signerTwo", "loopA one midTwin two mid", "rootTwin root")
  compare("signerTwo", "two", "root")
  compare("signerLoop", "loopA loopB loopC", "root")
  # openssl tries one issuer of a name alone, so the one that leads out stands first.
  compare("signerLoop", "loopOut loopA loopB loopC", "root")
  compare("signerLong", Long, "root")
  compare("lone", "", "lone")
  compare("lone", "", "root")
  compare("signer", "mid", "signer", Listed)
  compare("signer", "", "mid", Listed)
  compare("signer", "midTwin", "root")
  compare("signer", "midExpired mid", "root")
  # Names.
  for signer in ["Printable", "Bmp", "Teletex", "Upper", "Blanks", "OtherName"]:
    compare("signer" & signer, "mid", "root")
  compare("signerInnerBlanks", "one", "root")
  # Dates. In the last second openssl calls a certificate expired already.
  for at in [Now - 1, Now, Now + 999, Now + 1001]:
    compare("signerShort", "mid", "root", at = at)
    compare("signer", "midShort", "root", at = at)
    compare("signer", "mid", "rootShort", at = at)
  compare("signerBackwards", "mid", "root")
  # Rights.
  for mid in [
    "midNoBasic", "midOldVersion", "midNotCa", "midNoSign", "midNoUsage", "midCritical"
  ]:
    compare("signer", mid, "root")
  for root in [
    "rootOldVersion", "rootNoBasic", "rootNotCa", "rootNoSign", "rootLast",
    "rootCritical", "rootExpired",
  ]:
    compare("signer", "mid", root)
  compare("signerInnerBlanks", "oneLast", "root")
  compare("signerTwo", "two oneLast", "root")
  compare("signerOneSelf", "oneSelf oneLast", "root")
  compare("signerUnderSelf", "twoUnderSelf oneSelf oneLast", "root")
  for signer in ["Critical", "Uncritical", "Damaged"]:
    compare("signer" & signer, "mid", "root")
  for signer in [
    "KeyEncipherment", "NonRepudiation", "DigitalSignature", "CertSign", "NoUsage",
    "Email", "Code", "Server", "ServerEmail",
  ]:
    compare("signer" & signer, "mid", "root", Mail)
  # Hashes and keys.
  for signer in ["Sha256", "Sha384", "Sha512", "Pss", "Sha1", "Md5"]:
    compare("signer" & signer, "", "rsaRoot", Strong)
  compare("signer", "midSha1", "rsaRoot", Strong)
  compare("signer", "midMd5", "rsaRoot", Strong)
  compare("signerSha256", "", "rsaRootSha1", Strong)
  compare("signerSha256", "", "rsaRootMd5", Strong)
  compare("signer2048", "mid", "root", Strong)
  compare("signerBy1024", "mid1024", "root", Strong)

proc checkSame(
    plain, protected: var PdfReader, a, b: PdfObject, seen: var HashSet[PdfRef]
) =
  ## Compares two values and every object that they lead to. The numbers can differ.
  if a.kind == pkRef and b.kind == pkRef:
    if not seen.containsOrIncl(a.refVal):
      plain.checkSame(protected, plain.load(a.refVal), protected.load(b.refVal), seen)
  else:
    doAssert a.kind == b.kind, $a.kind & " and " & $b.kind
    case a.kind
    of pkArray:
      doAssert a.arrayVal.len == b.arrayVal.len
      for i, item in a.arrayVal:
        plain.checkSame(protected, item, b.arrayVal[i], seen)
    of pkDict, pkStream:
      var (one, other) =
        if a.kind == pkDict:
          (a.dictVal, b.dictVal)
        else:
          doAssert a.streamData == b.streamData
          (a.streamDict, b.streamDict)
      # qpdf writes there which later edition of PDF 1.7 brought AES-256.
      other.del "Extensions"
      doAssert one.len == other.len, $other
      for key, value in one:
        plain.checkSame(protected, value, other[key], seen)
    else:
      doAssert a == b

proc checkProtected(qpdf, dir: string) =
  ## Files that qpdf protects read like the same file without protection.
  const Ways = [
    @["40"],
    @["128", "--use-aes=n"],
    @["128", "--use-aes=y"],
    @["256", "--force-R5"],
    @["256"],
  ]
  let
    source = dir / "clear.pdf"
    font = triangleFont([(ord('-'), 1), (ord('2'), 2), (ord('3'), 3), (ord('5'), 5)])
  var
    doc = initPdfDocument(title = "Größe")
    c: Content
  c.text(10, 20, font, 28, "5-32")
  c.text(100, 20, sfCourier, 28, "Courier")
  doc.addPage(Banner, c)
  doc.finish()
  writeFile(source, doc.take())
  for i, way in Ways:
    for packing in ["disable", "generate"]:
      let pdf = dir / "protected" & $i & packing & ".pdf"
      run(
        qpdf,
        @["--allow-weak-crypto", "--object-streams=" & packing, "--encrypt"] &
          @["user", "owner"] & way & @["--", source, pdf],
      )
      doAssertRaises PdfPasswordError:
        discard openPdf(readFile(pdf), password = "nobody")
      for password in ["user", "owner"]:
        var
          plain = openPdf(readFile(source))
          protected = openPdf(readFile(pdf), password = password)
          seen = initHashSet[PdfRef]()
        for key in ["Root", "Info"]:
          plain.checkSame(protected, plain.trailer[key], protected.trailer[key], seen)
        doAssert seen.len == plain.refs.len, "objects were left out"
        doAssert protected.notes.len == 0, $protected.notes
  # One writing: the table the chain names first stands before the one it leads to.
  let linear = dir / "linear.pdf"
  run(qpdf, ["--linearize", "--encrypt", "user", "owner", "256", "--", source, linear])
  doAssertRaises PdfPasswordError:
    discard openPdf(readFile(linear))
  var opened = openPdf(readFile(linear), password = "user")
  doAssert opened.notes.len == 0, $opened.notes

proc checkDocuments() =
  let dir = createTempDir("pdf-", "")
  defer:
    removeDir(dir)
  report(dir / "plain.pdf", "Cities", 0)
  report(dir / "packed.pdf", "Cités 東京", 1)
  tickets(dir / "tickets.pdf")
  pictures(dir / "pictures.pdf")
  pngs(dir / "pngs.pdf")
  let programs = findPrograms()
  if programs["openssl"].len > 0:
    checkCertificates(programs["openssl"], dir)
    checkTrust(programs["openssl"], dir)
  checkNamedSigns(dir, programs)
  checkLayers(dir, programs)
  checkLinks(dir, programs, linkFile(), {"first": 0, "second": 1})
  checkLinks(dir, programs, writtenLinks())
  checkFonts(dir, programs)
  if programs["qpdf"].len > 0:
    checkVersions(programs["qpdf"], dir)
    checkIdentity(programs["qpdf"], dir)
    checkProtected(programs["qpdf"], dir)
  checkTurn(dir, programs)
  for name in ["qpdf", "pdfinfo", "pdftotext", "pdftoppm", "mutool"]:
    let tool = programs[name]
    if tool.len > 0:
      for (file, title, created) in [
        ("plain.pdf", "Cities", Created),
        ("packed.pdf", "Cités 東京", Created),
        ("tickets.pdf", "", ""),
        ("pictures.pdf", "", ""),
        ("pngs.pdf", "", ""),
      ]:
        let
          pdf = dir / file
          pages =
            case file
            of "tickets.pdf": Count
            of "pictures.pdf", "pngs.pdf": 1
            else: 2
        case name
        of "qpdf":
          run(tool, "--check", pdf)
        of "pdfinfo":
          checkInfo(tool, pdf, title, created)
        of "pdftotext":
          if file notin ["pictures.pdf", "pngs.pdf"]: # They hold no text.
            checkText(tool, pdf, pages == Count)
        else:
          render(tool, pdf, pages, name == "pdftoppm")

func darkness(p: Picture, column, row: int): int =
  ## The mean darkness of a square, from 0 for white to 255.
  result = 0
  for y in Cell * row ..< Cell * (row + 1):
    for x in Cell * column ..< Cell * (column + 1):
      result += 255 - ord(p.data[p.offset(x, y)])
  result = result div (Cell * Cell)

proc checkAlike(a, b: Picture, right: float64) =
  ## The same ink in both, up to the smoothing of edges, and none right of the text.
  var inked, last = 0
  for column in 0 ..< a.width div Cell:
    for row in 0 ..< a.height div Cell:
      let (one, other) = (a.darkness(column, row), b.darkness(column, row))
      doAssert abs(one - other) <= 70,
        a.path & " and " & b.path & " differ at " & $(column, row) & ": " & $one & ", " &
          $other
      if one > 40:
        inc inked
        last = Cell * (column + 1)
  doAssert inked > 150, a.path & " has too little ink: " & $inked
  doAssert float64(last) in right - 10 .. right + float64(Cell),
    "the text ends at " & $last & ", not at " & $right

proc checkFontFile(font: FontFace, dir: string, level: range[0 .. 9]) =
  const (Left, Size) = (10.0, 28.0)
  let pdf = dir / "letters" & $level & ".pdf"
  var doc = initPdfDocument(compressionLevel = level)
  var c: Content
  c.text(Left, 20, font, Size, Greeting)
  doc.addPage(Banner, c)
  doc.finish()
  writeFile(pdf, doc.take())
  if findExe("qpdf").len > 0:
    run(findExe("qpdf"), "--check", pdf)
  if findExe("pdftotext").len > 0:
    run(findExe("pdftotext"), "-raw", "-enc", "UTF-8", pdf, pdf & ".txt")
    let text = readFile(pdf & ".txt").strip(chars = Whitespace)
    doAssert text == Greeting, text
  if findExe("pdffonts").len > 0:
    let (output, status) = execCmdEx(quoteShellCommand([findExe("pdffonts"), pdf]))
    let columns = output.strip.splitLines[^1].splitWhitespace
    doAssert status == 0 and columns[0].endsWith("+DejaVuSans"), output
    # Type (two words), encoding, embedded, subset, Unicode.
    doAssert columns[1 .. 6] == @["CID", "TrueType", "Identity-H", "yes", "yes", "yes"],
      output
  if findExe("pdftoppm").len > 0 and findExe("mutool").len > 0:
    run(findExe("pdftoppm"), "-r", "72", pdf, pdf & ".poppler")
    run(findExe("mutool"), "draw", "-q", "-r", "72", "-o", pdf & ".mupdf.ppm", pdf)
    checkAlike(
      readPicture(pdf & ".poppler-1.ppm", Banner),
      readPicture(pdf & ".mupdf.ppm", Banner),
      Left + font.textWidth(Size, Greeting),
    )

proc checkBothKinds(font: FontFace, dir: string) =
  ## One page with Symbol, Helvetica and a font file.
  const (Size, Base) = (28.0, 20.0)
  let
    pdf = dir / "both.pdf"
    words = [(x: 10.0, text: "Ω"), (x: 60.0, text: "é"), (x: 110.0, text: "ő")]
  var doc = initPdfDocument()
  var c: Content
  c.text(words[0].x, Base, sfSymbol, Size, words[0].text)
  c.text(words[1].x, Base, sfHelvetica, Size, words[1].text)
  c.text(words[2].x, Base, font, Size, words[2].text)
  doc.addPage(Banner, c)
  doc.finish()
  writeFile(pdf, doc.take())
  if findExe("pdftotext").len > 0:
    run(findExe("pdftotext"), "-raw", "-enc", "UTF-8", pdf, pdf & ".txt")
    let text = readFile(pdf & ".txt")
    # Symbol's Omega is the ohm sign (U+2126) to a reader of its glyph names.
    for word in ["\u2126", words[1].text, words[2].text]:
      doAssert word in text, pdf & " lost " & word & ": " & text
  if findExe("pdftoppm").len > 0:
    run(findExe("pdftoppm"), "-r", "72", pdf, pdf & ".poppler")
    let picture = readPicture(pdf & ".poppler-1.ppm", Banner)
    for word in words:
      let x = int(word.x)
      doAssert picture.dark(x, int(Base), x + int(Size), int(Base + Size)),
        word.text & " is blank in " & picture.path

proc checkFontFiles() =
  var path = ""
  for candidate in DejaVu:
    if path.len == 0 and fileExists(candidate):
      path = candidate
  if path.len == 0:
    echo "Skipping the letters of a font file (DejaVu Sans is not installed)"
  else:
    let dir = createTempDir("pdf-", "")
    defer:
      removeDir(dir)
    let font = newFontFace(readFile(path))
    for level in [0, 1]:
      checkFontFile(font, dir, level)
    checkBothKinds(font, dir)

proc checkSharedGlyph() =
  ## The hyphen and the minus sign are one drawing here, and each is copied as itself.
  const Text = "5-3\u22122"
  let font = triangleFont(
    [(ord('-'), 1), (ord('2'), 2), (ord('3'), 3), (ord('5'), 5), (0x2212, 1)]
  )
  let dir = createTempDir("pdf-", "")
  defer:
    removeDir(dir)
  for level in [0, 1]:
    let pdf = dir / "shared" & $level & ".pdf"
    var doc = initPdfDocument(compressionLevel = level)
    var c: Content
    c.text(10, 20, font, 28, Text)
    doc.addPage(Banner, c)
    doc.finish()
    writeFile(pdf, doc.take())
    if findExe("qpdf").len > 0:
      run(findExe("qpdf"), "--check", pdf)
    if findExe("pdftotext").len > 0:
      run(findExe("pdftotext"), "-raw", "-enc", "UTF-8", pdf, pdf & ".poppler.txt")
      let text = readFile(pdf & ".poppler.txt").strip
      doAssert text == Text, "pdftotext gave " & text
    if findExe("mutool").len > 0:
      run(findExe("mutool"), "draw", "-q", "-F", "txt", "-o", pdf & ".mupdf.txt", pdf)
      let text = readFile(pdf & ".mupdf.txt").strip
      doAssert text == Text, "mutool gave " & text

proc scanPdf(data: string, width, height: int): string =
  ## A file with a JBIG2 picture that covers its page, for pdfimages.
  result = "%PDF-1.4\n"
  var starts: seq[int] = @[]
  let size = "/Width " & $width & " /Height " & $height
  const show = "61 0 0 40 0 0 cm /Scan Do"
  for body in [
    "<</Type /Catalog /Pages 2 0 R>>",
    "<</Type /Pages /Kids [3 0 R] /Count 1>>",
    "<</Type /Page /Parent 2 0 R /MediaBox [0 0 61 40] " &
      "/Contents 5 0 R /Resources <</XObject <</Scan 4 0 R>>>>>>",
    "<</Type /XObject /Subtype /Image " & size &
      " /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode /Length " &
      $data.len & ">>\nstream\n" & data & "\nendstream",
    "<</Length " & $show.len & ">>\nstream\n" & show & "\nendstream",
  ]:
    starts.add result.len
    result.add $starts.len & " 0 obj\n" & body & "\nendobj\n"
  let tableStart = result.len
  result.add "xref\n0 6\n0000000000 65535 f \n"
  for start in starts:
    result.add align($start, 10, '0') & " 00000 n \n"
  result.add "trailer <</Size 6 /Root 1 0 R>>\nstartxref\n" & $tableStart & "\n%%EOF\n"

proc checkScan() =
  ## pdfimages finds the pixels in a JBIG2 page that this library finds.
  let tool = findPrograms()["pdfimages"]
  if tool.len > 0:
    let dir = createTempDir("pdf-", "")
    defer:
      removeDir(dir)
    let page = jbig2Page()
    let image =
      jbig2Decode(page.data.toOpenArrayByte(0, page.data.high), 1 shl 20).image
    writeFile(dir / "scan.pdf", scanPdf(page.data, image.width, image.height))
    run(tool, dir / "scan.pdf", dir / "scan")
    let shown = readFile(dir / "scan-000.pbm") # 1 is black there.
    let rowBytes = (image.width + 7) div 8
    let start = shown.len - image.samples.len
    doAssert start > 0, "pdfimages wrote " & $shown.len & " bytes"
    for y in 0 ..< image.height:
      for x in 0 ..< image.width:
        let at = y * rowBytes + x div 8
        let bit = 7 - x mod 8
        doAssert (ord(shown[start + at]) shr bit and 1) !=
          (ord(image.samples[at]) shr bit and 1), "pixel " & $x & ", " & $y

func streamOf(entries, data: string): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

proc glyphPage(font: CffFont, program: string, glyphs: seq[int], path: string) =
  ## Writes a page that shows the glyphs side by side, with `program` as the font's file.
  var codes = ""
  for glyph in glyphs:
    codes.add toHex(font.cid(glyph).get(glyph), 4)
  let name = "/" & font.fontName
  let objects = [
    "<</Type/Catalog/Pages 2 0 R>>",
    "<</Type/Pages/Kids[3 0 R]/Count 1>>",
    "<</Type/Page/Parent 2 0 R/MediaBox[0 0 " & $Banner.width & " " & $Banner.height &
      "]/Contents 4 0 R/Resources<</Font<</F 5 0 R>>>>>>",
    streamOf("", "BT /F 28 Tf 10 20 Td <" & codes & "> Tj ET"),
    "<</Type/Font/Subtype/Type0/BaseFont" & name &
      "/Encoding/Identity-H/DescendantFonts[6 0 R]>>",
    "<</Type/Font/Subtype/CIDFontType0/BaseFont" & name & "/DW 700/FontDescriptor 7 0 R" &
      "/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>>>",
    "<</Type/FontDescriptor/FontName" & name & "/Flags 4/FontBBox[-200 -300 1200 1000]" &
      "/ItalicAngle 0/Ascent 1000/Descent -300/CapHeight 700/StemV 80/FontFile3 8 0 R>>",
    streamOf("/Subtype/CIDFontType0C", program),
  ]
  var pdf = "%PDF-1.7\n"
  var table = "0000000000 65535 f \n"
  for i, text in objects:
    table.add align($pdf.len, 10, '0') & " 00000 n \n"
    pdf.add $(i + 1) & " 0 obj\n" & text & "\nendobj\n"
  writeFile(
    path,
    pdf & "xref\n0 9\n" & table & "trailer\n<</Size 9/Root 1 0 R>>\nstartxref\n" &
      $pdf.len & "\n%%EOF\n",
  )

proc checkCffSubset(font: CffFont, glyphs: seq[int], dir: string) =
  ## A page must look the same with the whole font and with its subset.
  var named: seq[uint16] = @[]
  for glyph in glyphs:
    named.add uint16(glyph)
  let (whole, cut) = (dir / "whole.pdf", dir / "cut.pdf")
  font.glyphPage(font.data, glyphs, whole)
  font.glyphPage(font.subset(named), glyphs, cut)
  let programs = findPrograms()
  for (name, poppler) in [("pdftoppm", true), ("mutool", false)]:
    let tool = programs[name]
    if tool.len > 0:
      var pictures: seq[Picture] = @[]
      for pdf in [whole, cut]:
        if poppler:
          run(tool, "-r", "72", "-singlefile", pdf, pdf)
        else:
          run(tool, "draw", "-q", "-r", "72", "-o", pdf & ".ppm", pdf)
        pictures.add readPicture(pdf & ".ppm", Banner)
      for i in 0 .. glyphs.high:
        let x = 10 + int(19.6 * float(i)) # 700 of 1000 at the size 28.
        doAssert pictures[0].dark(x, 10, x + 19, 50),
          name & " shows no glyph " & $glyphs[i] & " of " & font.fontName
      doAssert pictures[0].data == pictures[1].data,
        name & " shows the subset of " & font.fontName & " differently"

proc checkCffSubsets() =
  let dir = createTempDir("pdf-", "")
  defer:
    removeDir(dir)
  # A font by name with an accented letter, and one by CID with two font dictionaries.
  const Triangle = "100 0 rmoveto 400 hlineto 300 vlineto return"
  var (named, byCid) = (subsetParts()[0], subsetParts()[1])
  named.charstrings[1] = charstring("-107 callgsubr endchar")
  named.charstrings[3] = charstring("50 200 65 193 endchar")
  named.charstrings[4] = charstring("200 400 rmoveto -105 callsubr endchar")
  named.globalSubrs[0] = charstring(Triangle)
  named.globalSubrs[1] = charstring("-150 200 rlineto return")
  named.private.subrs[2] = charstring("300 100 rlineto -106 callgsubr return")
  for dict in byCid.fontDicts.mitems:
    dict.private.subrs[1] = charstring(Triangle)
  byCid.fontDicts[1].private.subrs[1] = charstring("50 hmoveto -107 callgsubr return")
  byCid.globalSubrs[0] = charstring("50 200 rlineto 100 -50 rlineto return")
  checkCffSubset(parseCff(cffFont(named), 100), @[1, 3, 4], dir)
  checkCffSubset(parseCff(cffFont(byCid), 100), @[1, 3], dir)
  for path in InstalledFonts:
    if fileExists(path):
      let outer = parseSfnt(readFile(path), 0xFFFF)
      let font = parseCff(outer.data[outer.presentPart("CFF ").table], 0xFFFF)
      var glyphs: seq[int] = @[]
      for glyph in 0 ..< 30:
        glyphs.add 34 + glyph
      checkCffSubset(font, glyphs, dir)

proc guideDocuments(dir: string): seq[string] =
  ## Runs the examples of the guides that make a document, and gives the paths of these.
  ## Each example becomes a module of one program, so that they are compiled together.
  const
    Root = currentSourcePath().parentDir.parentDir
    Makers = {
      "var r = openPdf(": "r.bytes",
      "let pdf = doc.take()": "pdf",
      "let tablePdf = report.take()": "tablePdf",
      "writeSquares(\"squares.pdf\")": "readFile(\"squares.pdf\")",
    }
  result = @[]
  var program = ""
  var pages = @[Root / "README.md"]
  for page in walkFiles(Root / "docs" / "guide" / "*.md"):
    pages.add page
  pages.sort()
  for page in pages:
    let parts = readFile(page).replace("\r\n", "\n").split("\n```nim\n")
    for i in 1 .. parts.high:
      let code = parts[i].split("\n```\n")[0]
      for (line, bytes) in Makers:
        if "\n" & line in code:
          let name = "guide" & $result.len
          let pdf = dir / name & ".pdf"
          writeFile(
            dir / name & ".nim",
            code & "\nwriteFile(" & pdf.escape & ", " & bytes & ")\n",
          )
          program.add "import ./" & name & "\n"
          result.add pdf
  writeFile(dir / "guides.nim", program)
  var args = @[getCurrentCompilerExe(), "c", "-r", "--hints:off", "--warnings:off"]
  args.add ["--nimcache:" & dir / "cache"]
  args.add compilerPaths()
  let (output, status) =
    execCmdEx(quoteShellCommand(args & (dir / "guides.nim")), workingDir = dir)
  doAssert status == 0, output

proc drawn(pdf: string, programs: Table[string, string]): seq[string] =
  ## What each program draws or reads of all pages, in the same order for every file, and
  ## how it ends: one guide has a document without a page, which Poppler refuses to draw.
  let folder = pdf & ".drawn"
  createDir(folder)
  result = @[]
  for (name, args) in {
    "pdftoppm": @["-r", "72", pdf, folder / "poppler"],
    "mutool": @["draw", "-q", "-r", "72", "-o", folder / "mupdf-%d.ppm", pdf],
    "pdftotext": @[pdf, folder / "text"],
    "qpdf": @["--check", pdf],
  }:
    if programs[name].len > 0:
      let command = quoteShellCommand(@[programs[name]] & args)
      result.add name & " ends with " & $execCmdEx(command).exitCode
  var paths: seq[string] = @[]
  for path in walkFiles(folder / "*"):
    paths.add path
  paths.sort()
  for path in paths:
    result.add path.extractFilename & "\n" & readFile(path)

proc checkSavedWhole() =
  ## Saves documents as whole new files, which must look as they did.
  let dir = createTempDir("pdf-", "")
  defer:
    removeDir(dir)
  let programs = findPrograms()
  var documents = guideDocuments(dir)
  # The README and all guides but the one that needs a font file have such an example.
  doAssert documents.len >= 13, $documents.len
  report(dir / "report.pdf", "Cités 東京", 1)
  pictures(dir / "pictures.pdf")
  pngs(dir / "pngs.pdf")
  discard fonts(dir / "fonts.pdf")
  for name in ["report", "pictures", "pngs", "fonts"]:
    documents.add dir / name & ".pdf"
  for pdf in documents:
    let saved = pdf & ".saved.pdf"
    var e = editPdf(readFile(pdf))
    var whole = ""
    for part in e.wholeFile:
      whole.add part
    writeFile(saved, whole)
    let before = pdf.drawn(programs)
    let after = saved.drawn(programs)
    doAssert before.len == after.len, pdf & " has other pages"
    for i in 0 .. before.high:
      doAssert before[i] == after[i], pdf & ": " & after[i].splitLines[0]

block outside:
  checkCffSubsets()
  checkSavedWhole()
  checkSharedGlyph()
  checkScan()
  checkFontFiles()
  checkDocuments()
