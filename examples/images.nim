## Saves the pictures of a PDF into the current folder, each once, and tells where each
## stands. Run with nim r examples/images.nim FILE.

import std/[math, os, strutils, tables]
import nimPDFio

if paramCount() != 1:
  quit("Usage: images FILE", 1)

proc warn(page: int, what: string) =
  stderr.writeLine "page ", page + 1, ": ", what.splitLines.join(" ")

proc tell(name: string, page: int, image: PdfImage) =
  echo name, ": ", image.width, " by ", image.height, " pixels on page ", page + 1
  for use in image.uses:
    let corner = use.quad[3] # The top left one of the picture itself.
    var line =
      "  top left at " & $round(corner.x.float, 1) & ", " & $round(corner.y.float, 1)
    line.add ", " & $round(image.width.float / (use.width / 72)) &
      " pixels an inch across"
    echo line

proc save(reader: var PdfReader, image: PdfImage, number: int): string =
  ## Writes the file of a picture and gives its name.
  let file = reader.imageFile(image)
  result = "picture" & $number & "." & $file.kind
  if fileExists(result):
    quit(result & " is there already", 1)
  writeFile(result, file.bytes)

try:
  var
    reader = openPdf(readFile(paramStr(1)))
    names: Table[PdfRef, string] # Of the pictures saved.
  for page in reader.pageImages:
    if page.failed.len > 0:
      warn(page.page, "not read: " & page.failed)
    for note in page.notes:
      warn(page.page, $note.count & " " & $note.kind)
    for image in page.images:
      try:
        if not image.repeated:
          names[image.id] = reader.save(image, names.len + 1)
        if image.id in names:
          tell(names[image.id], page.page, image)
      except PdfError as error:
        warn(page.page, "a picture is left out, " & error.msg)
  echo "Pictures saved: ", names.len
except PdfError, IOError:
  quit("Cannot save the pictures: " & getCurrentExceptionMsg().splitLines.join(" "), 1)
