## Prints the contents, metadata and damage notes of a PDF, and says when a page cannot be drawn.
## Run with nim r examples/inspect.nim FILE [password].

import std/[json, options, os, strutils]
import nimPDFio, nimPDFio/standins
import nimPDFio/draw/[interpret, list]

const StandardFontNames = block:
  var names: array[StandardFont, string]
  for font in StandardFont:
    names[font] = $font
  names

if paramCount() notin 1 .. 2:
  quit("Usage: inspect FILE [password]", 1)
let
  path = paramStr(1)
  password =
    if paramCount() == 2:
      paramStr(2)
    else:
      ""

try:
  var reader = openPdf(readFile(path), password = password)
  let
    info = reader.documentInfo
    pages = reader.readPages
    layers = reader.layers
    fonts = liberationFonts() # letters for standard fonts; their note is not damage
  echo "PDF ", info.version
  echo "Title: ", %info.title
  echo "Author: ", %info.author
  echo "Created: ", %info.created.text
  echo "Modified: ", %info.modified.text
  echo "Pages: ", pages.pageCount
  for i in 0 ..< pages.pageCount:
    let page = reader.page(pages, i)
    # CropBox is the displayed area. UserUnit scales its coordinates to points.
    var
      width = (page.cropBox.right - page.cropBox.left) * page.userUnit / mm(1)
      height = (page.cropBox.top - page.cropBox.bottom) * page.userUnit / mm(1)
    if page.rotation in [90, 270]:
      swap(width, height)
    let
      wide = formatFloat(width, ffDecimal, 2)
      high = formatFloat(height, ffDecimal, 2)
    echo "Page ",
      i + 1, ": ", wide, " x ", high, " mm (rotation ", page.rotation, " degrees)"
    for position in reader.mapPositions(page):
      echo "  Map: ", position.form, " ", position.kind
      if position.epsg != 0:
        echo "  EPSG: ", position.epsg
      if position.wkt.len > 0:
        echo "  Coordinate system: ", %position.wkt
      let axes = if position.form == mfIso: "latitude, longitude" else: "east, north"
      for j, world in position.worldPoints:
        echo "  ", position.pagePoints[j], " -> ", axes, " ", world.a, ", ", world.b
    try:
      let drawing = reader.drawList(page, layers, fonts)
      for font in drawing.list.fonts:
        if fpProgram in font.missing and font.name notin StandardFontNames:
          echo "  Missing or unreadable font program: ", %font.name
      for note in drawing.notes:
        if note.feature != dfStandIn:
          echo "  Drawing note: ", note.feature, " (", note.count, ")"
    except PdfError as e:
      echo "  Not drawn: ", e.msg.splitLines.join(" ")
  echo "Layers: ", layers.list.len
  for entry in layers.list:
    echo (if entry.on: "  on  " else: "  off "), %entry.name
  let bookmarks = reader.bookmarks(pages)
  echo "Bookmarks: ", bookmarks.len
  for bookmark in bookmarks:
    let destination =
      if bookmark.target.page.isSome:
        " -> page " & $(bookmark.target.page.get + 1)
      else:
        " (" & $bookmark.target.kind & ")"
    echo "  ".repeat(bookmark.level + 1), %bookmark.title, destination
  echo "Reader notes: ", reader.notes.len
  for note in reader.notes:
    echo "  Object ", note.num, ": ", note.what
except PdfPasswordError:
  quit("Cannot open " & $(%path) & ": a valid password is required.", 1)
except PdfError, IOError, OSError:
  quit(
    "Cannot open " & $(%path) & ": " & getCurrentExceptionMsg().splitLines.join(" "), 1
  )
