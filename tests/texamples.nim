## Runs the standalone examples from separate working directories and reads their PDFs back.
## Removing the invoice footer or changing its amounts, opening all map layers, dropping a
## chart series, skipping the inspection fields or allowing an existing output to be written
## over makes the corresponding assertions fail. Removing the IOError handler for a folder or
## missing parent makes the write failure print a stack trace instead of one line.
## Without the page handler, FooDecode stops inspection before the next page. Without stand-ins,
## the invoice reports text drawing notes. Printing the stand-in note does the same.
## Without the branch for `failed` in text.nim, its page that cannot be read is not told.
## Without the handler around each picture, images.nim stops at the one that cannot be
## given; without the check for `repeated`, it writes the photograph of two pages twice; and
## without `fileExists` it replaces a file of the user's.
## Without compilerPaths and without a nim.cfg that names src/, compiling an example fails
## with "cannot open file: nimPDFio". Without the close of the input in `capture`, input_end
## waits until the time limit.
## Under wine, `readAll` in `run` makes child_output lose what follows the first short read; in
## `capture` it leaves the program that prints much waiting, until the tester's time limit.
## Reading the programs in turn, without a process beside each, holds that program up on Linux
## too. Ending those processes early makes failed_start miss the slow program.

import
  std/[assertions, base64, os, osproc, sequtils, streams, strutils, tempfiles, times]
import nimJPEGio
import nimPDFio
import nimPDFio/draw/[interpret, list]
import ./[childoutput, compilerpaths]
from ./fuzz/fdocpages import fileOf

const
  Root = currentSourcePath().parentDir.parentDir
  Writers = ["invoice", "chart", "map_layers"]
  Much = 1_000_000 # bytes, far more than a pipe holds

type
  Command = object
    program, folder: string
    args: seq[string]

  Output = object
    text: string
    code: int

proc capture(): int =
  # Runs beside each program and empties its pipe, so that none waits for its turn to be read.
  let child = startProcess(
    paramStr(2), args = commandLineParams()[2 .. ^1], options = {poStdErrToStdOut}
  )
  defer:
    child.close()
  # So that one which reads it ends.
  child.inputStream.close()
  stdout.write child.outputStream.readToEnd()
  result = child.waitForExit()

proc run(
    commands: openArray[Command],
    jobs = parseInt(getEnv("NIM_TEST_JOBS", "4")).clamp(1, 4),
): seq[Output] =
  # Start each batch first, then read what each `capture` hands on before waiting on it.
  for first in countup(0, commands.high, jobs):
    var children: seq[Process]
    try:
      for i in first ..< min(first + jobs, commands.len):
        let command = commands[i]
        children.add startProcess(
          getAppFilename(),
          command.folder,
          @["--capture", command.program] & command.args,
          options = {poStdErrToStdOut},
        )
      for child in children:
        let text = child.outputStream.readToEnd()
        result.add Output(text: text, code: child.waitForExit())
    finally:
      for child in children:
        if child.running:
          # Not `terminate`: that would leave the program that it reads running.
          discard child.outputStream.readToEnd()
          discard child.waitForExit()
        child.close()

proc build(name, folder: string): string =
  result = folder / name.addFileExt(ExeExt)
  let args =
    @["c", "--hints:off", "--warnings:off"] & parseCmdLine(getEnv("NIM_TEST_FLAGS")) &
    compilerPaths() &
    @[
      "--parallelBuild:1",
      "--nimcache:" & folder / "compiler-cache",
      "-o:" & result,
      Root / "examples" / (name & ".nim"),
    ]
  let built =
    run([Command(program: getCurrentCompilerExe(), folder: Root, args: args)])[0]
  doAssert built.code == 0, "Could not compile " & name & "\n" & built.text

proc drawingText(drawing: DrawList): seq[string] =
  for item in drawing.items:
    if item.kind == dkGlyphs:
      let run = drawing.runs[item.data]
      var text = ""
      for i in run.first ..< run.first + run.count:
        text.add drawing.glyphInfo[drawing.glyphs[i].info].facts.text.text
      result.add text

proc checkInvoice(reader: var PdfReader, pages: PdfPages) =
  doAssert pages.pageCount == 2, "Invoice must have two pages"
  let first = reader.drawList(reader.page(pages, 0)).list.drawingText
  let last = reader.drawList(reader.page(pages, 1)).list.drawingText
  doAssert "Café Juniper Print Studio" in first.join(" "), "Sender lost its accent"
  doAssert "Alder House Gallery" in first.join(" "), "Customer is missing"
  doAssert "Description" in first and "Description" in last, "Table heading must repeat"
  doAssert "Page 1 of 2" in first and "Page 2 of 2" in last, "Page totals are missing"
  let amounts = last.join(" ").splitWhitespace
  doAssert "897.50" in amounts, "Invoice subtotal is wrong"
  doAssert "179.50" in amounts, "Invoice tax is wrong"
  doAssert "1077.00" in amounts, "Invoice total is wrong"

proc checkChart(reader: var PdfReader, pages: PdfPages) =
  doAssert pages.pageCount == 1, "Chart must have one page"
  let drawing = reader.drawList(reader.page(pages, 0)).list
  let words = drawing.drawingText
  doAssert "mm" in words and "4 May" in words and "8 Jun" in words,
    "Chart axes need labels"
  doAssert "North garden" in words and "South garden" in words,
    "Chart needs both series"
  var series: seq[array[3, uint8]]
  for item in drawing.items:
    if item.kind == dkStroke:
      if drawing.styles[item.style].width > 2:
        series.add drawing.paints[item.paint].rgb
  doAssert series.len == 12, "Both series need five line segments and a legend swatch"
  doAssert series[0] != series[^1], "Chart series need distinct colours"

proc checkMap(reader: var PdfReader, pages: PdfPages) =
  doAssert pages.pageCount == 1, "Map must have one page"
  let layers = reader.layers
  doAssert layers.states == @[true, true, false], "Survey stops must start hidden"
  let drawing = reader.drawList(reader.page(pages, 0), layers).list
  let words = drawing.drawingText
  doAssert "Willow River" in words and "Meadow Loop" in words and "S1" in words,
    "Map layers must contain their drawings"

proc reports(output: Output, lines: openArray[string]) =
  doAssert output.code == 0, output.text
  let actual = output.text.splitLines
  for line in lines:
    doAssert line in actual, "Missing inspection line: " & line & "\n" & output.text

# A one-page synthetic survey sheet protected with qpdf (AES-128), using known test
# credentials. Inline so the test can run without qpdf, including on Windows.
const Protected = """
JVBERi0xLjcKJb/3ov4KMSAwIG9iago8PCAvT3V0bGluZXMgMyAwIFIgL1BhZ2VzIDQgMCBSIC9U
eXBlIC9DYXRhbG9nID4+CmVuZG9iagoyIDAgb2JqCjw8IC9BdXRob3IgPDBlMWMyYTM4NDY1NDYy
NzA3ZThjOWFhOGI2YzRkMmUwNTliZmUzY2MxZmVmMTkwMDcyNzQ4MTc4OTNiM2ExYzM+IC9DcmVh
dGlvbkRhdGUgPDBlMWMyYTM4NDY1NDYyNzA3ZThjOWFhOGI2YzRkMmUwMjE0MWI2MmVkNzM5YTEx
ODUxM2ViNTJhYjJiYzQwZDk+IC9Nb2REYXRlIDwwZTFjMmEzODQ2NTQ2MjcwN2U4YzlhYThiNmM0
ZDJlMDA4NmZiOThmMjNmMzhiMWJlZWI3NWMxYjc1NWJmNzcyPiAvVGl0bGUgPDBlMWMyYTM4NDY1
NDYyNzA3ZThjOWFhOGI2YzRkMmUwNTE5Zjg2MWMyNDc2NWQwNGM2MWE3ZjUxNGEwZWRkOGM+ID4+
CmVuZG9iagozIDAgb2JqCjw8IC9Db3VudCAxIC9GaXJzdCA1IDAgUiAvTGFzdCA1IDAgUiAvVHlw
ZSAvT3V0bGluZXMgPj4KZW5kb2JqCjQgMCBvYmoKPDwgL0NvdW50IDEgL0tpZHMgWyA2IDAgUiBd
IC9UeXBlIC9QYWdlcyA+PgplbmRvYmoKNSAwIG9iago8PCAvRGVzdCBbIDYgMCBSIC9GaXQgXSAv
UGFyZW50IDMgMCBSIC9UaXRsZSA8MGUxYzJhMzg0NjU0NjI3MDdlOGM5YWE4YjZjNGQyZTAyYzcx
ZTZhZTY0ZTYzNjNlYmM2MTYzYjY0ZmVlNDRmYz4gPj4KZW5kb2JqCjYgMCBvYmoKPDwgL0NvbnRl
bnRzIDcgMCBSIC9NZWRpYUJveCBbIDAgMCAxNDQgMjE2IF0gL1BhcmVudCA0IDAgUiAvUmVzb3Vy
Y2VzIDw8IC9Gb250IDw8IC9GMSA4IDAgUiA+PiA+PiAvUm90YXRlIDkwIC9UeXBlIC9QYWdlIC9V
c2VyVW5pdCAyIC9WUCBbIDw8IC9CQm94IFsgMCAwIDE0NCAyMTYgXSAvTWVhc3VyZSA8PCAvR0NT
IDw8IC9FUFNHIDQzMjYgL1R5cGUgL0dFT0dDUyAvV0tUIDwwZTFjMmEzODQ2NTQ2MjcwN2U4Yzlh
YThiNmM0ZDJlMGFkN2QwMDA2YjY3MjkxMDRkZTBlNTJmZDE0YjZmMTkxPiA+PiAvR1BUUyBbIDQw
IC0xMDUgNDEgLTEwNSA0MSAtMTA0IDQwIC0xMDQgXSAvTFBUUyBbIDAgMCAwIDEgMSAxIDEgMCBd
IC9TdWJ0eXBlIC9HRU8gPj4gPj4gPDwgL0JCb3ggWyAwIDAgNzIgMTA4IF0gL01lYXN1cmUgPDwg
L0dDUyA8PCAvVHlwZSAvR0VPR0NTID4+IC9HUFRTIFsgNDAgLTEwNSA0MSAtMTA1IDQxIC0xMDQg
NDAgLTEwNCBdIC9MUFRTIFsgMCAwIDAgMSAxIDEgMSAwIF0gL1N1YnR5cGUgL0dFTyA+PiA+PiBd
ID4+CmVuZG9iago3IDAgb2JqCjw8IC9MZW5ndGggODAgL0ZpbHRlciAvRmxhdGVEZWNvZGUgPj4K
c3RyZWFtCg4cKjhGVGJwfoyaqLbE0uDRuCxTcxLecNJvTjzPjF1D0aEg/NnUxaN+ft/t7S5cyy9F
a2DKR4igxsTks9azpNFQj6DaLX/oxNL1GEbWWEUMZW5kc3RyZWFtCmVuZG9iago4IDAgb2JqCjw8
IC9CYXNlRm9udCAvRXhhbXBsZU1pc3NpbmcgL0VuY29kaW5nIC9XaW5BbnNpRW5jb2RpbmcgL1N1
YnR5cGUgL1RydWVUeXBlIC9UeXBlIC9Gb250ID4+CmVuZG9iago5IDAgb2JqCjw8IC9DRiA8PCAv
U3RkQ0YgPDwgL0F1dGhFdmVudCAvRG9jT3BlbiAvQ0ZNIC9BRVNWMiAvTGVuZ3RoIDE2ID4+ID4+
IC9GaWx0ZXIgL1N0YW5kYXJkIC9MZW5ndGggMTI4IC9PIDw1ZjQ4MjUzMmVlMTZkZTc4ZTg5ZGIx
ZWEyZmM2YWJkZmY2OTk4NDY2Yjk2ODU5MjNmMGIzZWNjNGI4N2NlZmI2PiAvUCAtNCAvUiA0IC9T
dG1GIC9TdGRDRiAvU3RyRiAvU3RkQ0YgL1UgPGNmOTA4OTg1MDVmNDVkNGZkNmM5ODkyZTIxZWJk
NjhkMDEyMjQ1NmE5MWJhZTUxMzQyNzNhNmRiMTM0Yzg3YzQ+IC9WIDQgPj4KZW5kb2JqCnhyZWYK
MCAxMAowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMTUgMDAwMDAgbiAKMDAwMDAwMDA4MCAw
MDAwMCBuIAowMDAwMDAwNDA3IDAwMDAwIG4gCjAwMDAwMDA0NzggMDAwMDAgbiAKMDAwMDAwMDUz
NyAwMDAwMCBuIAowMDAwMDAwNjY3IDAwMDAwIG4gCjAwMDAwMDEyMDggMDAwMDAgbiAKMDAwMDAw
MTM1OCAwMDAwMCBuIAowMDAwMDAxNDYzIDAwMDAwIG4gCnRyYWlsZXIgPDwgL0luZm8gMiAwIFIg
L1Jvb3QgMSAwIFIgL1NpemUgMTAgL0lEIFs8MzE0MTU5MjY1MzU4OTc5MzIzODQ2MjY0MzM4MzI3
OTU+PDMxNDE1OTI2NTM1ODk3OTMyMzg0NjI2NDMzODMyNzk1Pl0gL0VuY3J5cHQgOSAwIFIgPj4K
c3RhcnR4cmVmCjE3NjIKJSVFT0YK
"""

proc fooStream(): string =
  # FooDecode is a filter nobody knows, so these three bytes are never decoded.
  # The page opens; drawing it is refused.
  "<</Length 3/Filter/FooDecode>>\nstream\nabc\nendstream"

proc checkRefusedPage(exe, folder: string) =
  const
    One = "packed page.pdf"
    None = "undrawable.pdf"
  writeFile(
    folder / One,
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 72 72]/Resources<<>>>>",
        "<</Type/Page/Parent 2 0 R/Contents 5 0 R>>",
        "<</Type/Page/Parent 2 0 R>>",
        fooStream(),
      ],
      "<</Root 1 0 R/Size 6>>",
    ),
  )
  writeFile(
    folder / None,
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 72 72]>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>",
        fooStream(),
      ],
      "<</Root 1 0 R/Size 5>>",
    ),
  )
  let outputs = run(
    [
      Command(program: exe, folder: folder, args: @[One]),
      Command(program: exe, folder: folder, args: @[None]),
    ]
  )
  outputs[0].reports(
    [
      "Page 1: 25.40 x 25.40 mm (rotation 0 degrees)",
      "  Not drawn: unsupported PDF feature: FooDecode as a filter",
      "Page 2: 25.40 x 25.40 mm (rotation 0 degrees)", "Layers: 0", "Bookmarks: 0",
      "Reader notes: 0",
    ]
  )
  doAssert outputs[0].text.count("  Not drawn:") == 1, outputs[0].text
  outputs[1].reports(
    [
      "Pages: 1", "Page 1: 25.40 x 25.40 mm (rotation 0 degrees)",
      "  Not drawn: unsupported PDF feature: FooDecode as a filter", "Layers: 0",
      "Bookmarks: 0", "Reader notes: 0",
    ]
  )
  doAssert "Page 2:" notin outputs[1].text, outputs[1].text

proc checkEmbedded(exe, folder: string) =
  let face =
    newFontFace(readFile(Root / "src/nimPDFio/standins/LiberationSans-Regular.ttf"))
  var page: Content
  page.text(36, 48, face, 12, "Embedded")
  var doc = initPdfDocument("Embedded letters")
  doc.addPage(PageA4, page)
  doc.finish()
  let name = "embedded letters.pdf"
  writeFile(folder / name, doc.take())
  let output = run([Command(program: exe, folder: folder, args: @[name])])[0]
  output.reports(
    ["Title: \"Embedded letters\"", "Pages: 1", "Layers: 0", "Reader notes: 0"]
  )
  doAssert "Not drawn:" notin output.text, output.text
  doAssert "Missing or unreadable font program" notin output.text, output.text
  doAssert "Drawing note:" notin output.text, output.text

proc checkInspection(exe, folder: string, paths: array[3, string], invoice: string) =
  let
    protected = "field notes.pdf"
    cut = "cut invoice.pdf"
    missing = "missing file.pdf"
    short = "short file.pdf"
  writeFile(folder / protected, decode(Protected))
  writeFile(folder / cut, invoice.substr(0, invoice.rfind("startxref") - 1))
  writeFile(folder / short, invoice.substr(0, 4))
  let outputs = run(
    [
      Command(program: exe, folder: folder, args: @[paths[0]]),
      Command(program: exe, folder: folder, args: @[paths[1]]),
      Command(program: exe, folder: folder, args: @[paths[2]]),
      Command(program: exe, folder: folder, args: @[protected, "garden pass"]),
    ]
  )
  outputs[0].reports(
    [
      "Title: \"Invoice 045\"", "Pages: 2",
      "Page 1: 210.00 x 297.00 mm (rotation 0 degrees)", "Layers: 0", "Bookmarks: 0",
    ]
  )
  doAssert "Drawing note:" notin outputs[0].text, outputs[0].text
  outputs[1].reports(
    [
      "Title: \"Weekly rainfall\"", "Pages: 1",
      "Page 1: 197.56 x 130.53 mm (rotation 0 degrees)", "Layers: 0", "Reader notes: 0",
    ]
  )
  doAssert "Missing or unreadable font program" notin outputs[1].text,
    "Standard fonts do not need an embedded program"
  outputs[2].reports(
    [
      "Title: \"Willow Bend Park\"", "Pages: 1", "Layers: 3", "  on  \"River\"",
      "  on  \"Trails\"", "  off \"Survey stops\"",
    ]
  )
  outputs[3].reports(
    [
      "Title: \"Field notes\"", "Author: \"Alder Survey\"", "Created: \"D:20260312\"",
      "Modified: \"D:20260313\"", "Page 1: 152.40 x 101.60 mm (rotation 90 degrees)",
      "  EPSG: 4326", "  Coordinate system: \"WGS 84\"",
      "  Missing or unreadable font program: \"ExampleMissing\"", "Bookmarks: 1",
      "  \"Survey sheet\" -> page 1",
    ]
  )
  doAssert "Drawing note:" notin outputs[3].text, outputs[3].text
  doAssert "latitude, longitude 40.0, -105.0" in outputs[3].text,
    "Map tie point is missing"
  doAssert outputs[3].text.count("  EPSG: ") == 1, "Do not print an absent EPSG code"
  doAssert outputs[3].text.count("  Coordinate system: ") == 1,
    "Do not print absent WKT"
  let more = run(
    [
      Command(program: exe, folder: folder, args: @[cut]),
      Command(program: exe, folder: folder, args: @[missing]),
      Command(program: exe, folder: folder, args: @[protected, "wrong"]),
      Command(program: exe, folder: folder),
      Command(program: exe, folder: folder, args: @[short]),
    ]
  )
  more[0].reports(
    [
      "Title: \"Invoice 045\"", "Pages: 2",
      "  Object 0: the file's table of objects cannot be read, so it was rebuilt from the objects",
    ]
  )
  doAssert more[1].code == 1 and
    more[1].text.strip.startsWith("Cannot open \"missing file.pdf\":") and
    more[1].text.strip.splitLines.len == 1, "Missing file should give one readable line"
  doAssert more[2].code == 1 and
    more[2].text.strip ==
    "Cannot open \"field notes.pdf\": a valid password is required.",
    "Wrong password must be refused"
  doAssert more[3].code == 1 and more[3].text.strip == "Usage: inspect FILE [password]",
    "Inspect should explain its arguments"
  doAssert more[4].code == 1 and
    more[4].text.strip.startsWith("Cannot open \"short file.pdf\":") and
    more[4].text.strip.splitLines.len == 1,
    "An unrepairable cut should give one readable line"

proc checkText(folder: string, chart: string) =
  let exe = build("text", folder)
  writeFile(
    folder / "three pages.pdf",
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R 3 0 R]/Count 3/MediaBox[0 0 72 72]" &
          "/Resources<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Courier>>>>>>>>",
        "<</Type/Page/Parent 2 0 R/Contents 5 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 6 0 R>>",
        "<</Length 35>>stream\nBT /F 10 Tf 5 9 Td (one two) Tj ET \nendstream",
        fooStream(),
      ]
    ),
  )
  let outputs = run(
    [
      Command(program: exe, folder: folder, args: @["three pages.pdf"]),
      Command(program: exe, folder: folder, args: @["three pages.pdf", "TWO"]),
      Command(program: exe, folder: folder, args: @[chart, "garden"]),
      Command(program: exe, folder: folder, args: @["missing file.pdf"]),
      Command(program: exe, folder: folder),
    ]
  )
  const Refused = "page 2: not read: unsupported PDF feature: FooDecode as a filter"
  outputs[0].reports(["one two", Refused])
  outputs[1].reports(["page 1: 29.0, 6.5", Refused])
  outputs[2].reports([])
  doAssert outputs[2].text.count("page 1: ") == 3, outputs[2].text
  doAssert outputs[3].code == 1 and
    outputs[3].text.strip.startsWith("Cannot read the file: ") and
    outputs[3].text.strip.splitLines.len == 1, outputs[3].text
  doAssert outputs[4].code == 1 and outputs[4].text.strip == "Usage: text FILE [TEXT]",
    outputs[4].text

proc checkImages(folder: string) =
  let exe = build("images", folder)
  var photo: seq[byte]
  doAssert encodeJpeg(newSeq[byte](16 * 8 * 3), 16, 8, photo) == jsOk
  var jpeg = ""
  for b in photo:
    jpeg.add char(b)
  proc stream(dict, data: string): string =
    "<<" & dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

  const Image = "/Type/XObject/Subtype/Image/BitsPerComponent 8/ColorSpace/DeviceGray"
  # The first picture cannot be given; the photograph after it must be, and only once
  # though two pages have it.
  writeFile(
    folder / "pictures.pdf",
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R]/Count 3/MediaBox[0 0 72 72]" &
          "/Resources<</XObject<</Bad 8 0 R/Photo 9 0 R/Drawing 10 0 R>>>>>>",
        "<</Type/Page/Parent 2 0 R/Contents 6 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 7 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 11 0 R>>",
        stream(
          "",
          "/Bad Do q 36 0 0 18 9 27 cm /Photo Do Q BI /W 1 /H 1 /CS /G /BPC 8 ID x EI",
        ),
        stream("", "q 8 0 0 4 0 0 cm /Photo Do Q q 2 0 0 2 1 1 cm /Drawing Do Q"),
        stream(Image & "/Width 1/Height 1/Filter/FooDecode", "x"),
        stream(
          "/Type/XObject/Subtype/Image/BitsPerComponent 8/ColorSpace/DeviceRGB/Width 16" &
            "/Height 8/Filter/DCTDecode",
          jpeg,
        ),
        stream(Image & "/Width 2/Height 1", "ab"),
        fooStream(),
      ],
      "<</Root 1 0 R/Size 12>>",
    ),
  )
  let
    work = folder / "images output"
    file = folder / "pictures.pdf"
  createDir(work)
  let first = run([Command(program: exe, folder: work, args: @[file])])[0]
  first.reports(
    [
      "picture1.jpg: 16 by 8 pixels on page 1",
      "  top left at 9.0, 45.0, 32.0 pixels an inch across",
      "picture1.jpg: 16 by 8 pixels on page 2",
      "  top left at 0.0, 4.0, 144.0 pixels an inch across",
      "picture2.png: 2 by 1 pixels on page 2",
      "  top left at 1.0, 3.0, 72.0 pixels an inch across",
      "page 1: a picture is left out, unsupported PDF feature: FooDecode as a filter",
      "page 1: 1 images that stand in the content itself or have an impossible size, not listed",
      "page 3: not read: unsupported PDF feature: FooDecode as a filter",
      "Pictures saved: 2",
    ]
  )
  doAssert toSeq(walkDir(work)).len == 2, first.text
  doAssert readFile(work / "picture1.jpg") == jpeg
  doAssert readFile(work / "picture2.png").startsWith("\x89PNG")
  writeFile(work / "picture1.jpg", "already here")
  let others = run(
    [
      Command(program: exe, folder: work, args: @[file]),
      Command(program: exe, folder: work, args: @["missing file.pdf"]),
      Command(program: exe, folder: work),
    ]
  )
  doAssert others[0].code == 1 and "picture1.jpg is there already" in others[0].text,
    others[0].text
  doAssert readFile(work / "picture1.jpg") == "already here"
  doAssert others[1].code == 1 and
    others[1].text.strip.startsWith("Cannot save the pictures: "), others[1].text
  doAssert others[2].code == 1 and others[2].text.strip == "Usage: images FILE",
    others[2].text

proc checkWriters(folder: string): tuple[paths: array[3, string], invoice: string] =
  var
    defaults, custom: seq[Command]
    originals: array[3, string]
  for name in Writers:
    let
      program = build(name, folder)
      work = folder / (name & " output")
    createDir(work)
    defaults.add Command(program: program, folder: work)
    custom.add Command(program: program, folder: work, args: @[name & " copy.pdf"])
  let standard = run(defaults)
  let named = run(custom)
  for i, name in Writers:
    doAssert standard[i].code == 0, standard[i].text
    doAssert named[i].code == 0, named[i].text
    let
      defaultPath = defaults[i].folder / (name & ".pdf")
      path = custom[i].folder / custom[i].args[0]
      data = readFile(path)
    doAssert readFile(defaultPath) == data, "Different output for a custom name"
    result.paths[i] = path
    originals[i] = data
    var reader = openPdf(data)
    let pages = reader.readPages
    case name
    of "invoice":
      checkInvoice(reader, pages)
      result.invoice = data
    of "chart":
      checkChart(reader, pages)
    of "map_layers":
      checkMap(reader, pages)
      doAssert standard[i].text.strip.splitLines ==
        @["on  River", "on  Trails", "off Survey stops"],
        "Map must print its layers after reopening the file"
    else:
      doAssert false, "Unexpected example"
    # Different contents detect a write even though every example produces deterministic bytes.
    writeFile(defaultPath, "already here")
  let repeats = run(defaults)
  let namedRepeats = run(custom)
  for i, name in Writers:
    let path = defaults[i].folder / (name & ".pdf")
    doAssert readFile(path) == "already here", name & " must preserve existing bytes"
    doAssert repeats[i].code == 1 and
      repeats[i].text.strip == name & ".pdf is there already; give another name",
      name & " must refuse an existing output: " & repeats[i].text
    doAssert namedRepeats[i].code == 1 and
      namedRepeats[i].text.strip ==
      name & " copy.pdf is there already; give another name" and
      readFile(result.paths[i]) == originals[i],
      name & " must refuse a second run with the custom output name"
  var invalid: seq[Command]
  for i, name in Writers:
    let directory = defaults[i].folder
    invalid.add Command(
      program: defaults[i].program, folder: directory, args: @[directory]
    )
    invalid.add Command(
      program: defaults[i].program,
      folder: directory,
      args: @[directory / "missing parent" / (name & ".pdf")],
    )
  let failures = run(invalid)
  for i, command in invalid:
    let output = command.args[0]
    doAssert failures[i].code == 1 and failures[i].text.strip == "Cannot write " & output,
      "A failed write should give one line: " & failures[i].text

proc printPieces() =
  # The pauses give a pipe on Windows short reads. The program beside this one must get all its
  # output out while this one still runs.
  for piece in ["first\n", "second\n", "third\n"]:
    stdout.write piece
    stdout.flushFile()
    sleep 50
  let deadline = epochTime() + 60
  while not fileExists("printed") and epochTime() < deadline:
    sleep 10
  if not fileExists("printed"):
    echo "The other program was held up"

proc printMuch() =
  let piece = repeat('x', 1000) # no whole number of them fills the buffer of a reader
  for _ in 1 .. Much div piece.len:
    stdout.write piece
    stdout.flushFile()
  writeFile("printed", "")

proc endSlowly() =
  sleep 500
  writeFile("ended", "")

if paramCount() > 0:
  case paramStr(1)
  of "--capture":
    quit capture()
  of "--print-pieces":
    printPieces()
  of "--print-much":
    printMuch()
  of "--end-slowly":
    endSlowly()
  of "--read-input":
    stdout.write "read " & $stdin.readAll.len
  else:
    quit "Unknown argument: " & paramStr(1)
  quit()

block child_output:
  let folder = createTempDir("pdf output ", "")
  defer:
    removeDir(folder)
  let outputs = run(
    [
      Command(program: getAppFilename(), folder: folder, args: @["--print-pieces"]),
      Command(program: getAppFilename(), folder: folder, args: @["--print-much"]),
    ],
    jobs = 2,
  )
  doAssert outputs[1].text.len == Much,
    "Only " & $outputs[1].text.len & " bytes of " & $Much & " were read"
  doAssert outputs[0].text == "first\nsecond\nthird\n",
    "Pieces were lost or held up: " & outputs[0].text

block input_end:
  let folder = createTempDir("pdf output ", "")
  defer:
    removeDir(folder)
  let command =
    Command(program: getAppFilename(), folder: folder, args: @["--read-input"])
  let output = run([command])[0]
  doAssert output.text == "read 0", "The program's input: " & output.text

block failed_start:
  let folder = createTempDir("pdf output ", "")
  defer:
    removeDir(folder)
  doAssertRaises OSError:
    discard run(
      [
        Command(program: getAppFilename(), folder: folder, args: @["--end-slowly"]),
        Command(program: getAppFilename(), folder: folder / "missing"),
      ],
      jobs = 2,
    )
  doAssert fileExists(folder / "ended"), "A program was left running"

let folder = createTempDir("pdf examples ", "")
try:
  let inspect = build("inspect", folder)
  let (paths, invoice) = checkWriters(folder)
  let work = folder / "inspect output"
  createDir(work)
  checkRefusedPage(inspect, work)
  checkEmbedded(inspect, work)
  checkText(work, paths[1])
  checkImages(folder)
  checkInspection(inspect, work, paths, invoice)
finally:
  removeDir(folder)
