## A whole report with `import nimPDFio` as the only import of the library.
##
## Seen to fail: without `export report` in nimPDFio.nim this file did not compile
## (undeclared identifier: 'ReportTheme'). Without `toTextFont` in the exports of
## write/report.nim neither block compiled (undeclared identifier: 'toTextFont').

import nimPDFio
import std/[assertions, strutils]
from ./fuzz/ffontsfnt import fontFile, triangleTables

block wholeReport:
  let theme = ReportTheme(
    left: some(36.0),
    footerAlign: taCentre,
    bodyFont: toTextFont(sfTimesRoman),
    table: TableStyle(gap: 6, headFill: rgb(0.9, 0.9, 0.9)),
  )
  var r = initReport(
    PageA6, theme = theme, footer = "Page $page of $pages", compressionLevel = 0
  )
  var file = ""
  let dot = r.document.addImage(2, 2, 1, "\x00\x80\x80\xff")
  r.heading("Ridge")
  r.paragraph("Plain ", bold("heavy "), italic("slanted "), 7)
  r.picture(dot, 40, 40, taCentre)
  r.beginTable([column("Item", share(2)), numberColumn("Count", 60)])
  for i in 1 .. 40:
    r.row("Entry", i)
    file.add r.take()
  r.endTable(bold("Total"), 820)
  r.space(4)
  r.need(20)
  r.content.text(r.left, r.y - 10, sfHelvetica, 10, "By hand")
  r.content.line(r.left, r.y - 14, r.right, r.y - 14, 1)
  r.moveTo(r.y - 20)
  r.newPage()
  r.paragraph("After")
  r.finish()
  file.add r.take()

  var reader = openPdf(file)
  let count = reader.readPages().pageCount
  doAssert count > 2
  for wanted in [
    "Ridge",
    "heavy",
    "slanted",
    "Total",
    "820",
    "By hand",
    "After",
    "Page " & $count & " of " & $count,
  ]:
    doAssert "(" & wanted in file, wanted

block themeFromFontFile:
  # Each letter and digit has the same glyph: only that the font can be chosen is asked.
  var characters: seq[tuple[code, glyph: int]] = @[(ord(' '), 4)]
  for letter in Letters + Digits:
    characters.add (ord(letter), 1)
  let face = newFontFace(fontFile(triangleTables(characters)))
  var r = initReport(
    PageA6, theme = ReportTheme(bodyFont: toTextFont(face)), compressionLevel = 0
  )
  r.paragraph("Ridge 7")
  r.finish()
  let file = r.take()
  doAssert "/FontFile2" in file
  doAssert "/Helvetica" notin file
