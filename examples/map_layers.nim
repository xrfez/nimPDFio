## Writes a park map and reopens it to list the three layers and their initial states.
## Run with nim r examples/map_layers.nim [output.pdf]. The default is map_layers.pdf.

import std/[os, tempfiles]
import nimPDFio

var doc = initPdfDocument("Willow Bend Park")
let
  water = doc.addLayer("River")
  trails = doc.addLayer("Trails")
  stops = doc.addLayer("Survey stops", visible = false)
  ink = rgb(0.12, 0.24, 0.20)
  blue = rgb(0.24, 0.56, 0.72)
  green = rgb(0.22, 0.42, 0.28)
  survey = rgb(0.62, 0.23, 0.17)
var c: Content
c.saved:
  c.setFill(ink)
  c.text(36, 335, sfHelveticaBold, 25, "Willow Bend Park")
  c.text(36, 313, sfHelvetica, 10, "Riverside walking routes  |  Schematic map")
  c.fillRect(36, 58, 458, 233, rgb(0.91, 0.95, 0.87))
  c.layer(water):
    c.saved:
      c.setStroke(blue)
      c.setLine(26)
      var river, frame: PdfPath
      frame.rect(36, 58, 458, 233)
      c.clip(frame)
      river.moveTo(36, 142)
      for (x, y) in [(142, 142), (224, 108), (342, 130), (513, 88)]:
        river.lineTo(float64(x), float64(y))
      c.stroke(river)
      c.setFill(rgb(0.09, 0.33, 0.51))
      c.text(349, 158, sfHelveticaBold, 11, "Willow River")
  c.layer(trails):
    c.saved:
      c.setStroke(green)
      c.setLine(4)
      var loop: PdfPath
      loop.moveTo(83, 173)
      for (x, y) in [(137, 244), (273, 257), (383, 207), (283, 161), (83, 173)]:
        loop.lineTo(float64(x), float64(y))
      c.stroke(loop)
      c.fillRect(79, 169, 8, 8, green)
      c.text(61, 191, sfHelveticaBold, 10, "Gate")
      c.text(194, 222, sfHelveticaBold, 11, "Meadow Loop")
  c.layer(stops):
    c.saved:
      c.setFill(survey)
      for (x, y, label) in [(134.0, 244.0, "S1"), (379.0, 207.0, "S2")]:
        c.fillRect(x, y - 4, 8, 8, survey)
        c.text(x + 10, y + 6, sfHelveticaBold, 9, label)
  c.setStroke(ink)
  c.line(461, 233, 461, 260, 1.2)
  c.line(461, 260, 457, 252, 1.2)
  c.line(461, 260, 465, 252, 1.2)
  c.text(457, 268, sfHelveticaBold, 9, "N")
  c.fillRect(36, 33, 17, 4, blue)
  c.text(60, 30, sfHelvetica, 10, "River")
  c.fillRect(113, 33, 17, 4, green)
  c.text(137, 30, sfHelvetica, 10, "Walking trail")
  c.text(338, 30, sfHelvetica, 9, "Survey stops in the Layers panel")
doc.addPage(PageSize(width: 530, height: 370), c)
doc.finish()

let output =
  if paramCount() == 0:
    "map_layers.pdf"
  else:
    paramStr(1)
try:
  # Link the completed file into place. A hard link cannot replace an existing path.
  let (file, temporary) =
    createTempFile(".map-", ".tmp", absolutePath(output).parentDir)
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

var reader = openPdf(readFile(output))
for entry in reader.layers.list:
  echo (if entry.on: "on  " else: "off "), entry.name
