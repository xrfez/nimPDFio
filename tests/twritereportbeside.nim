## The report's names beside the modules that draw a page: no call or type is ambiguous.
##
## Seen to fail: without `export report` in nimPDFio.nim this file did not compile
## (undeclared identifier: 'initReport').

import std/[assertions, options, sequtils, strutils, tables]
import nimPDFio
import nimPDFio/picture/picture
import nimPDFio/draw/[interpret, list]
from nimPDFio/geometry import IdentityMatrix

block besideTheDrawing:
  var r = initReport(PageA6, footer = "", compressionLevel = 0)
  let
    run: TextRun = textRun("run", sfHelvetica, 10, rgb(0, 0, 0))
    part: ReportPart = toReportPart(run)
    width: ColumnWidth = share(1)
    columns: seq[TableColumn] = @[column("a", width), numberColumn("b", 40)]
    align: TextAlign = taRight
    handle = r.document.addImage(2, 2, 1, "\x00\x80\x80\xff")
  r.heading("Beside")
  r.paragraph(part, italic("i"))
  r.picture(handle, 20, 20, align)
  picture(r, handle, 20, 20)
  r.beginTable(columns)
  r.row(toSeq(1 .. 2).mapIt($it))
  r.endTable()
  r.content.text(r.left, r.bottom + 2, sfHelvetica, 8, "x".repeat(3))
  r.finish()

  var reader = openPdf(r.take())
  let pages = reader.readPages()
  let drawing = reader.drawList(reader.page(pages, 0))
  let
    view = PictureView(toPixels: IdentityMatrix, width: 8, height: 8)
    pixels = drawing.list.picture(drawing.list.shown([]), view, 64)
  doAssert pixels.rgba.len == 8 * 8 * 4
