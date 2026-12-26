## Writes a one-page line chart comparing two gardens' weekly rainfall.
## Run with nim r examples/chart.nim [output.pdf]. The default is chart.pdf.

import std/[os, tempfiles]
import nimPDFio

const
  Weeks = ["4 May", "11 May", "18 May", "25 May", "1 Jun", "8 Jun"]
  North = [14, 22, 18, 36, 27, 32]
  South = [9, 15, 25, 21, 33, 24]
  Left = 70.0
  Bottom = 66.0
  WeekStep = 86.0
  PointsPerMm = 5.0

let
  ink = rgb(0.10, 0.18, 0.25)
  grid = rgb(0.86, 0.89, 0.92)
  blue = rgb(0.05, 0.40, 0.65)
  rust = rgb(0.72, 0.31, 0.12)
var c: Content
c.saved:
  c.setFill(ink)
  c.text(42, 332, sfHelveticaBold, 25, "Weekly rainfall")
  c.text(42, 309, sfHelvetica, 11, "Two garden rain gauges  |  May–June 2026")
  c.text(42, 280, sfHelveticaBold, 10, "mm")
  c.setStroke(grid)
  for tick in [0, 10, 20, 30, 40]:
    let y = Bottom + float64(tick) * PointsPerMm
    c.line(Left, y, 510, y, 0.6)
    c.text(48, y - 3, sfHelvetica, 9, $tick)
  c.setStroke(ink)
  c.line(Left, Bottom, 510, Bottom, 1)
  c.line(Left, Bottom, Left, 266, 1)
  for i, week in Weeks:
    let x = Left + float64(i) * WeekStep
    c.line(x, Bottom, x, Bottom - 4, 1)
    c.text(x - sfHelvetica.textWidth(9, week) / 2, 46, sfHelvetica, 9, week)

  for (values, color, label, legendX) in [
    (North, blue, "North garden", 70.0), (South, rust, "South garden", 195.0)
  ]:
    c.setStroke(color)
    for i in 1 ..< values.len:
      let x = Left + float64(i) * WeekStep
      c.line(
        x - WeekStep,
        Bottom + float64(values[i - 1]) * PointsPerMm,
        x,
        Bottom + float64(values[i]) * PointsPerMm,
        2.5,
      )
    for i, value in values:
      c.fillRect(
        Left + float64(i) * WeekStep - 2,
        Bottom + float64(value) * PointsPerMm - 2,
        4,
        4,
        color,
      )
    c.line(legendX, 21, legendX + 20, 21, 2.5)
    c.text(legendX + 27, 18, sfHelvetica, 9, label)

var doc = initPdfDocument("Weekly rainfall")
doc.addPage(PageSize(width: 560, height: 370), c)
doc.finish()

let output =
  if paramCount() == 0:
    "chart.pdf"
  else:
    paramStr(1)
try:
  # Link the completed file into place. A hard link cannot replace an existing path.
  let (file, temporary) =
    createTempFile(".chart-", ".tmp", absolutePath(output).parentDir)
  try:
    try:
      file.write(doc.take())
    finally:
      file.close()
    createHardlink(temporary, output)
  finally:
    removeFile(temporary)
except IOError, OSError:
  quit("Cannot write " & output & ": " & getCurrentExceptionMsg(), 1)
