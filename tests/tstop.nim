## With drawList's entry, stream, operator or completion polls removed one at a time,
## the matching block returned a list instead of raising PdfStoppedError.

import std/[assertions, strutils]
import nimPDFio
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import ./fuzz/fdrawpage

proc stopAfter(calls: int): PdfStop =
  var left = calls
  result = proc(): bool {.gcsafe, raises: [].} =
    dec left
    left <= 0

proc checkDraw(bytes: string, calls: int, message: string) =
  var r = openPdf(bytes)
  let page = r.page(r.readPages, 0)
  var stopped = false
  try:
    discard r.drawList(page, stop = stopAfter(calls))
  except PdfStoppedError:
    stopped = true
  doAssert stopped, message

  var fresh = openPdf(bytes)
  let expected = fresh.drawList(fresh.page(fresh.readPages, 0))
  doAssert r.drawList(page).text == expected.text, "the reader can retry"
  doAssert r.drawList(page, stop = stopAfter(int.high)).text == expected.text

block drawEntry:
  checkDraw(pageFile([]), 2, "drawList did not check before reading the page")

block drawStreams:
  checkDraw(
    pageFile(["q ", "Q ", "0 0 4 4 re f"]), 4, "drawList did not check between streams"
  )

block drawPageOperators:
  let content = "0 g\n".repeat(1_000_000) & "0 0 4 4 re f"
  checkDraw(pageFile([content]), 3, "drawList did not stop among page operators")
  checkDraw(pageFile([content]), 5, "drawList did not keep checking page operators")

block drawFormOperators:
  let
    content = "0 g\n".repeat(4096) & "0 0 4 4 re f"
    inner =
      "<</Subtype/Form/BBox[0 0 4 4]/Length " & $content.len & ">>stream\n" & content &
      "\nendstream"
    outer = "<</Subtype/Form/BBox[0 0 4 4]/Length 9>>stream\n/Inner Do\nendstream"
    resources = "<</XObject<</Outer 8 0 R/Inner 9 0 R>>>>"
  checkDraw(
    pageFile(["/Outer Do"], resources, [outer, inner]),
    5,
    "drawList did not keep checking inside a nested form",
  )

block drawCompletion:
  checkDraw(
    pageFile(["0 0 4 4 re f"]), 3, "drawList did not check before returning a list"
  )
