## Makes deterministic PDF fixtures for the benchmark.

import std/[os, osproc, strformat, strutils, syncio]
import nimDeflate/deflate
import nimPDFio

const
  ReportRows* = 67 ## Table rows per page.
  PathSegments* = 6 ## Segments of every path of a map.
  LabelLetters* = 6 ## Letters of every label of a map.
  Sheet = PageSize(width: 612, height: 792)

proc writeReport*(path: string, pages: Positive, compressionLevel: range[0 .. 9] = 1) =
  ## Writes a table and page number on each page, draining the writer as it goes.
  let output = open(path, fmWrite)
  defer:
    output.close()
  var doc = initPdfDocument(title = "Table report", compressionLevel)
  for page in 1 .. pages:
    var c: Content
    c.text(50, 752, sfCourierBold, 12, "Number")
    c.text(250, 752, sfCourierBold, 12, "Square")
    for row in 1 .. ReportRows:
      let
        n = (page - 1) * ReportRows + row
        y = float64(750 - 10 * row)
      c.text(50, y, sfCourier, 8, $n)
      c.text(250, y, sfCourier, 8, $(n * n))
      c.line(48, y - 2, 440, y - 2, 0.5)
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

func addPath(marks: var string, i: int, filled: bool) =
  ## Adds the zigzag of path `i`, which starts somewhere on the page that only `i` decides.
  let
    x = 20.123 + float64(i * 37 mod 5600) / 10
    y = 20.456 + float64(i * 91 mod 7500) / 10
  marks.add fmt"{x:.3f} {y:.3f} m"
  for k in 1 .. PathSegments:
    let rise = if k mod 2 == 0: 0.567 else: -0.891
    marks.add fmt" {x + 1.234 * float64(k):.3f} {y + rise * float64(k):.3f} l"
  marks.add(if filled: " h f\n" else: " S\n")

func addLabel(marks: var string, i: int, letter: char) =
  let
    x = 24 + float64(i * 53 mod 5400) / 10
    y = 24 + float64(i * 29 mod 7400) / 10
  marks.add fmt"BT /F 9 Tf 1 0 0 1 {x:.3f} {y:.3f} Tm ("
  marks.add repeat(letter, LabelLetters)
  marks.add ") Tj ET\n"

func mapMarks(layers: Positive, paths, labels: Natural): string =
  ## Marks as a map has them. Each layer has a clip and a dash pattern of its own, a new
  ## colour every 50 paths and a new line width every 200. Every eighth path is filled.
  result = ""
  for layer in 0 ..< layers:
    result.add "/OC /L" & $layer & " BDC\nq 18.5 18.5 575 755 re W n\n"
    result.add(if layer mod 3 == 0: "[4.5 2.25] 0 d\n" else: "[] 0 d\n")
    for p in 0 ..< paths:
      let i = layer * paths + p
      if p mod 50 == 0:
        let c = float64(i mod 97) / 97
        result.add fmt"{c:.3f} {1 - c:.3f} 0.25 RG {1 - c:.3f} 0.5 {c:.3f} rg" & "\n"
      if p mod 200 == 0:
        result.add fmt"{0.25 + float64(p mod 7) / 4:.3f} w" & "\n"
      result.addPath(i, filled = p mod 8 == 0)
    for t in 0 ..< labels:
      result.addLabel(layer * labels + t, char(ord('A') + layer mod 26))
    result.add "Q\nEMC\n"

proc writeMap*(path: string, layers: Positive, paths, labels: Natural, packed: bool) =
  ## Writes one page with `paths` paths and `labels` labels in each layer. `packed`
  ## deflates the content of the page.
  var
    w = initPdfWriter()
    properties: PdfDict
    groups: seq[PdfObject]
    stream: PdfDict
    marks = mapMarks(layers, paths, labels)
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

proc packObjects*(qpdf, source, target: string) =
  ## Copies a PDF with its objects in object streams, as most programs write them.
  ## `qpdf` is the path of that program: the writer of nimPDFio makes no object streams.
  ## `--deterministic-id` keeps the trailer id the same on every run.
  let args = @[qpdf, "--object-streams=generate", "--deterministic-id", source, target]
  let command = "exec " & quoteShellCommand(args)
  let ran = execCmdEx(command, {poEvalCommand, poStdErrToStdout})
  if ran.exitCode != 0:
    let reason = ran.output.strip()
    if reason.len == 0:
      raise newException(IOError, command & " exited " & $ran.exitCode)
    else:
      raise newException(IOError, command & " exited " & $ran.exitCode & ": " & reason)
