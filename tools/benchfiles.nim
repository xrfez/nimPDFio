## Makes deterministic PDF fixtures for the benchmark.

import std/[strutils, syncio]
import nimDeflate/deflate
import nimPDFio

const
  ReportRows* = 16 ## Table rows per page.
  Sheet = PageSize(width: 612, height: 792)

proc writeReport*(path: string, pages: Positive) =
  ## Writes a table and page number on each page, draining the writer as it goes.
  let output = open(path, fmWrite)
  defer:
    output.close()
  var doc = initPdfDocument(title = "Table report")
  for page in 1 .. pages:
    var c: Content
    c.text(50, 752, sfCourierBold, 12, "Number")
    c.text(250, 752, sfCourierBold, 12, "Square")
    for row in 1 .. ReportRows:
      let
        n = (page - 1) * ReportRows + row
        y = float64(750 - 26 * row)
      c.text(50, y, sfCourier, 12, $n)
      c.text(250, y, sfCourier, 12, $(n * n))
      c.line(48, y - 8, 440, y - 8, 0.5)
    c.text(50, 60, sfCourier, 12, "Page " & $page)
    doc.addPage(Sheet, c)
    output.write(doc.take())
  doc.finish()
  output.write(doc.take())

func dict(entries: varargs[(string, PdfObject)]): PdfDict =
  initPdfDict(@entries)

func name(value: string): PdfObject =
  toPdf(PdfName(value))

proc addPage(w: var PdfWriter, entries: sink PdfDict): PdfRef =
  let parent = w.reserve()
  entries["Type"] = name("Page")
  entries["Parent"] = toPdf(parent)
  entries["MediaBox"] = toPdf(@[toPdf(0), toPdf(0), toPdf(612), toPdf(792)])
  let page = w.add(toPdf(entries))
  w.put(
    parent,
    toPdf(
      dict({"Type": name("Pages"), "Kids": toPdf(@[toPdf(page)]), "Count": toPdf(1)})
    ),
  )
  result = parent

proc mapMarks(layers: Positive, lines, letters: Natural): string =
  for layer in 0 ..< layers:
    result.add "/OC /L" & $layer & " BDC\n"
    for i in layer * lines div layers ..< (layer + 1) * lines div layers:
      let x = 20 + i mod 560
      let y = 20 + i div 560 * 17 mod 750
      result.add $x & " " & $y & " m " & $(x + 8) & " " & $(y + 2) & " l S\n"
    var left = (layer + 1) * letters div layers - layer * letters div layers
    while left > 0:
      let take = min(40, left)
      result.add "BT /F 9 Tf 24 " & $(24 + left mod 740) & " Td ("
      result.add repeat(char(ord('A') + layer mod 26), take)
      result.add ") Tj ET\n"
      left -= take
    result.add "EMC\n"

proc writeMap*(path: string, layers: Positive, lines, letters: Natural, packed: bool) =
  ## Writes one page with separate line strokes and text marked by layer.
  var
    w = initPdfWriter()
    properties: PdfDict
    groups: seq[PdfObject]
    stream: PdfDict
    marks = mapMarks(layers, lines, letters)
  for i in 0 ..< layers:
    let group =
      toPdf(w.add(toPdf(dict({"Type": name("OCG"), "Name": toPdf("Layer " & $i)}))))
    properties["L" & $i] = group
    groups.add group
  if packed:
    var compressed: string
    compressed.addDeflate(marks.toOpenArrayByte(0, marks.high), 1)
    marks = move(compressed)
    stream["Filter"] = name("FlateDecode")

  let
    font = w.add(
      toPdf(
        dict(
          {
            "Type": name("Font"),
            "Subtype": name("Type1"),
            "BaseFont": name("Helvetica"),
          }
        )
      )
    )
    resources =
      dict({"Font": toPdf(dict({"F": toPdf(font)})), "Properties": toPdf(properties)})
    content = w.add(toPdf(stream, marks))
    pages = w.addPage(dict({"Resources": toPdf(resources), "Contents": toPdf(content)}))
    oc = dict({"OCGs": toPdf(groups), "D": toPdf(dict({"BaseState": name("ON")}))})
  w.finish(
    w.add(
      toPdf(
        dict(
          {"Type": name("Catalog"), "Pages": toPdf(pages), "OCProperties": toPdf(oc)}
        )
      )
    )
  )
  writeFile(path, w.take())

proc writeObjects*(path: string, objects: Natural) =
  ## Writes a one-page file with an indirect array referring to the small objects.
  var
    w = initPdfWriter()
    values = newSeqOfCap[PdfObject](objects)
  for i in 0 ..< objects:
    values.add toPdf(w.add(toPdf(i)))
  let
    index = w.add(toPdf(values))
    pages = w.addPage(PdfDict())
  w.finish(
    w.add(
      toPdf(
        dict(
          {"Type": name("Catalog"), "Pages": toPdf(pages), "BenchObjects": toPdf(index)}
        )
      )
    )
  )
  writeFile(path, w.take())
