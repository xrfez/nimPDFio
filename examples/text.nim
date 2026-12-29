## Prints the text of a PDF, or the places where a text stands in it.
## Run with nim r examples/text.nim FILE [TEXT].

import std/[os, strutils]
import nimPDFio

if paramCount() notin 1 .. 2:
  quit("Usage: text FILE [TEXT]", 1)

proc warn(page: FilePageText, what: string) =
  stderr.writeLine "page ", page.page + 1, ": ", what.splitLines.join(" ")

try:
  var reader = openPdf(readFile(paramStr(1)))
  for page in reader.pageTexts:
    if page.failed.len > 0:
      page.warn("not read: " & page.failed)
    elif paramCount() == 1:
      echo page.text
      for note in page.notes:
        page.warn($note.count & " " & $note.kind)
    else:
      for match in page.findText(paramStr(2)):
        let corner = match.quads[0][0] # Where the first line of it starts, below it.
        echo "page ", page.page + 1, ": ", corner.x, ", ", corner.y
except PdfError, IOError:
  quit("Cannot read the file: " & getCurrentExceptionMsg().splitLines.join(" "), 1)
