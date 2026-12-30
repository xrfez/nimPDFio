## Checks that a program can make every public call on a thread of its own.
##
## The first part only has to compile. Each `anyThread` proc makes the calls of one area, as
## a `{.thread.}` proc or a caller with its own `raises` would, and the compiler names the
## call that it refuses. A new public routine gets its call there: the file also fails when a
## routine that has a heading in docs/api.md is not called in that part. It compares names,
## so a new overload of a name called there passes. What docs/api.md does not hold is listed
## by hand.
##
## Each of these was removed alone, and the file no longer compiled. The call refused:
## `gcsafe` in fonts/sfnt.nim, parameter `read` of `readLesser`: `newFontFace`, `loadFont`
## `gcsafe` in reader.nim, `unlock`: `openPdf`
## `gcsafe` in doc/layers.nim, `readOrder`: `layers`; `addExpression`: `layerRule`
## `gcsafe` in draw/interpret.nim, `run`: `drawList`
## `gcsafe` in text/standin.nim, `ask`: `drawList`
## Making the ask depth global made `oneAskForAll` refuse the last thread's nested ask.
## A zero wait made `oneAskForAll` report a missed deadline. Without recording it,
## `oneAskEndsEarly` failed to see the timeout.
## `oneAskEndsEarly`: an ask worker that ends before entering must release the waiters.
## With the closure of `gives` made in the `ask` of `asksFor`, ThreadSanitizer reported a race
## in `nimIncRefCyclic`, and 5 of 200 runs on a busy computer ended with SIGSEGV.
## `gcsafe` in draw/spaces.nim, `build`: `readSpace`
## `gcsafe` in paint/calculator.nim, `parseProcedure`: `parseFunction`
## `gcsafe` in paint/functions.nim, `parsePart`: `parseFunction`; `eval`: `eval`
## `gcsafe` in paint/color.nim, `toRgb`: `toRgb8`, `decodeImage`
## `raises` in serialize.nim, `addObject`: `PdfWriter.add`, `initPdfDocument`
## `raises` in objects.nim, `==`: `==`, `PdfUpdate.finish`
## `raises` in draw/spaces.nim, `build`, and paint/spacecache.nim, `bytesBehind`: `readSpace`
## With `ValueError` back in the list of `addObject`, each proc of `raisesPdfError` was
## refused. Without the minus of an exponent in serialize.nim, tserialize fails. A heading
## added to docs/api.md fails `everyHeadingIsCalled`, and so does the page with `#### `
## headings. With `[]` for the font lookups of `addPage`, `raisesPdfError` is refused, and
## without the cast around `parseXmp` in doc/info.nim the one that takes a reader is.
##
## What may pass between threads:
## - A `PdfReader` belongs to one thread at a time. Every call that reads changes it.
## - A finished `DrawList` may be read by any number of threads.
## - A `StandIns` may be shared by threads that each draw from a reader of their own. Its
##   `ask` then runs on several at once, so what it uses must not change, and a copy of a
##   `StandIns` with `ask` stays on its thread. A closure made in `ask` that uses what `ask`
##   captured counts that as a copy does.
## - A `FontFace` made on one thread may be used on others, each with its own copy: its
##   owners are counted atomically (tfontface.nim and tdocument.nim run that).
## - A `PdfFont` and a `Space` are counted without that, so they stay with their reader.
##
## The threads here show wrong answers, not every race. ThreadSanitizer does:
## nim c -r --cc:clang -d:useMalloc -d:noSignalHandler --threads:on -d:release
## --debugger:native --passC:-fsanitize=thread --passL:-fsanitize=thread tests/tthreads.nim

import std/[assertions, atomics, monotimes, options, os, sequtils, strutils, times]
import nimPDFio
import nimPDFio/[geometry, lexer, parser, textstring]
import nimPDFio/crypto/[chain, cms, x509]
import nimPDFio/draw/[build, interpret, list, resources, spaces, words]
import nimPDFio/edit/update
import nimPDFio/images/[ccitt, dct, jbig2, png, raw]
import nimPDFio/paint/[color, functions, images]
import nimPDFio/picture/[picture, thumbnail]
import nimPDFio/standins
import nimPDFio/text/font
import nimPDFio/write/report
import ./fuzz/[fdrawpage, ffontsfnt]

{.pragma: anyThread, gcsafe, raises: [CatchableError], used.}

# Reading

proc opens(data: string): PdfReader {.anyThread.} =
  openPdf(data, PdfLimits(), "secret")

proc readsObjects(r: var PdfReader, at: PdfRef) {.anyThread.} =
  discard r.trailer.len + r.bytes.len + r.limits.maxDepth + r.notes.len + r.refs.len
  discard r.fileEnd
  discard r.lookUp(toPdf(at))
  discard r.load(at)
  discard r.streamPlace(at)
  discard r.holderOf(at.num)
  discard r.resolve(toPdf(at))
  discard r.decoded(at)
  discard r.decodedForImage(at)

proc readsCatalog(r: var PdfReader) {.anyThread.} =
  discard r.catalog
  discard r.xmpPacket
  let info = r.documentInfo
  discard $info.origins[ifTitle] & $info.claims
  discard $info.version
  discard info.version < info.version or info.version <= info.version

proc readsPages(r: var PdfReader) {.anyThread.} =
  let pages = r.readPages
  discard pages.pageCount + pages.find(PdfRef())
  discard r.page(pages, 0).toPixels(2)
  discard r.page(pages, 0).displaySize
  discard r.bookmarks(pages)
  discard r.pageLabels(pages)

proc readsMap(r: var PdfReader, page: PdfPage) {.anyThread.} =
  discard r.mapPositions(page)

proc readsTarget(r: var PdfReader, pages: PdfPages, dict: PdfDict) {.anyThread.} =
  var names = PdfNames()
  discard r.target(pages, names, dict)

proc readsAnnotations(r: var PdfReader, pages: PdfPages, page: PdfPage) {.anyThread.} =
  var names = PdfNames()
  discard r.annotations(pages, names, page)

proc readsLayers(r: var PdfReader, pages: PdfPages) {.anyThread.} =
  let known = r.layers
  discard r.layers(pages, [0])
  discard known[LayerId(0)].name & $known.states & $(LayerId(0) == NoLayer)

proc readsLayerRule(r: var PdfReader, known: PdfLayers, oc: PdfObject) {.anyThread.} =
  discard r.layerRule(known, oc).visible(known.states)

proc readsTokens(data: openArray[byte]) {.anyThread.} =
  var
    pos = 0
    bytes: seq[byte] = @[]
    nulInName = false
  discard data.nextToken(pos)
  discard data.readStringBytes(pos, bytes)
  discard data.referenceTail(pos)
  discard data.parseObject(pos)
  discard data.parseObject(pos, PdfLimits(), nulInName)

proc readsTextStrings(data: string) {.anyThread.} =
  discard data.decodeTextString.text.encodeTextString
  discard data.parsePdfDate.formatPdfDate

# Drawing

proc listsPage(r: var PdfReader, page: PdfPage, known: PdfLayers) {.anyThread.} =
  discard r.drawList(page)
  discard r.drawList(page, known)

proc listsPageWithFont(r: var PdfReader, page: PdfPage, file: string) {.anyThread.} =
  var fonts = standIns(initStandIn(file, {fsBold}))
  fonts.ask = proc(wish: FontWish): Option[StandIn] =
    some(initStandIn(file, wish.styles))
  discard r.drawList(page, fonts = fonts)

proc readsTexts(r: var PdfReader, page: PdfPage) {.anyThread.} =
  discard r.text(page).findText("a")
  for page in r.pageTexts:
    discard page.text.len + page.words.len + page.lines.len + page.notes.len
    discard page.findText("a")
  discard r.findText("a")

proc listsImages(r: var PdfReader, page: PdfPage) {.anyThread.} =
  discard r.images(page).page
  for page in r.pageImages:
    discard page.images.len + page.notes.len + page.failed.len
    for image in page.images:
      discard r.pixels(image).pixels.len + r.imageFile(image).bytes.len

proc loadsBundledFonts() {.anyThread.} =
  discard liberationSans()
  discard liberationSerif()
  discard liberationMono()
  discard liberationFonts()

proc readsList(list: DrawList, id: PathId) {.anyThread.} =
  discard
    list.items.len + list.partItems.len + list.rules.len + list.ruleArgs.len +
    list.clips.len + list.paints.len + list.styles.len + list.dashes.len + list.masks.len +
    list.groups.len + list.fonts.len + list.glyphInfo.len + list.runs.len +
    list.glyphs.len + list.images.len + list.pathCount
  discard list.points(id).len + list.verbs(id).len
  for item in list.pick(list.shown([true]), list.box(id)):
    discard item.kind
  discard list.pageText(list.shown([true]))

proc paints(list: DrawList, view: PictureView): Picture {.anyThread.} =
  list.picture(list.shown([true]), view, 10_000)

proc paintsSmall(r: var PdfReader, page: PdfPage) {.anyThread.} =
  discard r.thumbnail(page, 8)

proc readsFont(r: var PdfReader, value: PdfObject) {.anyThread.} =
  var bytesLeft, valuesLeft = 1_000_000
  discard r.loadFont(value, bytesLeft, valuesLeft)
  let font = r.loadFont(value)
  let code = font.nextCode([65'u8], 0)
  discard $font.kind & font.name & $font.embedded & $font.missing & $font.vertical
  discard font.text(code)
  discard font.width(code)
  discard font.verticalMetrics(code)
  discard font.glyph(code)
  discard font.outline(code)

proc readsSpace(r: var PdfReader, res: var Resources, spec: PdfObject) {.anyThread.} =
  let space = res.readSpace(r, spec)
  discard space.paints and space.adjusted

proc convertsColour(space: ColorSpace, samples: openArray[byte]) {.anyThread.} =
  var
    rgb = Rgb()
    pixels = newSeq[byte](3)
  discard space.toRgb([0.5], rgb)
  discard space.toRgb8(samples, pixels)

proc computes(obj: PdfObject) {.anyThread.} =
  proc missing(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
    toPdf()

  let f = parseFunction(obj, missing)
  var outputs = newSeq[float64](f.outputCount)
  f.eval(newSeq[float64](f.inputCount), outputs)
  discard f.isApproximated

proc readsImages(jpeg, png: string, samples: RawImage) {.anyThread.} =
  discard jpeg.toOpenArrayByte(0, jpeg.high).jpegInfo
  discard jpeg.toOpenArrayByte(0, jpeg.high).jpegDecode(none(int), 100)
  discard png.toOpenArrayByte(0, png.high).pngInfo
  let file = readPng(png)
  if not file.isPlain:
    discard file.unpack(100)
  discard samples.decodeImage(DeviceGray, [], [], 100)
  discard samples.decodeStencil([], 100)

proc readsScans(data: openArray[byte]) {.anyThread.} =
  discard data.ccittDecode(CcittParams(), 100)
  discard data.jbig2Decode(100, data.readGlobals(100))

# Drawing without a file

proc buildsList() {.anyThread.} =
  discard initDrawBuilder(Box())

# Signatures

proc readsSignature(data: openArray[byte], signer: string) {.anyThread.} =
  discard data.parseCms
  discard data.parseCertificate
  discard findTrust(signer, [], [], getTime())

# Writing

proc writesShapes(c: var Content) {.anyThread.} =
  var p: PdfPath
  p.moveTo(1, 1)
  p.lineTo(2, 1)
  p.curveTo(3, 1, 3, 2, 2, 2)
  p.close()
  p.rect(4, 4, 2, 2)
  c.saved:
    c.setFill(grey(0.5))
    c.setStroke(cmyk(0, 1, 1, 0))
    c.setOpacity(0.5, 0.5)
    c.setLine(2)
    c.setDash([1.0, 2.0])
    c.transform(1, 0, 0, 1, 5, 5)
    c.rotate(90)
    c.stroke(p)
    c.fill(p)
    c.fillStroke(p)
    c.clip(p)
  c.line(0, 0, 9, 9, 1)
  c.polyline([(0.0, 0.0), (1.0, 1.0)])
  c.fillRect(1, 1, 2, 2, rgb(1, 0, 0))
  c.link(1, 1, 5, 5, toWeb("https://a.example/"), "A")
  c.link(1, 1, 5, 5, toPage(0))

proc readsContent(c: Content) {.anyThread.} =
  discard c.bytes.len + c.faces.len + c.opacities.len + c.images.len + c.layers.len
  discard c == c and c.fonts == {}

proc writesText(c: var Content, font: FontFace) {.anyThread.} =
  c.text(1, 1, sfHelvetica, 9, "A")
  c.text(1, 9, font, 9, "A")
  discard sfHelvetica.firstUnencodable("A").float + sfHelvetica.textWidth(9, "A")

proc measuresText(data: string) {.anyThread.} =
  let made = newFontFace(data)
  var font = made
  font = made
  discard font.name & $font.embedding & $font.firstUnencodable("A")
  discard font.ascent(9) + font.descent(9) + font.lineGap(9) + font.textWidth(9, "A")

proc writesDocument(drawn: Content, jpeg, png: string): string {.anyThread.} =
  var dated = initPdfDocument("Dated", now(), 6)
  dated.addPage(landscape(millimetres(10, 20)), "")
  dated.finish()
  var doc = initPdfDocument("Report")
  let shape = doc.addImage(1, 1, 1, "\x00")
  let roads = doc.addLayer("Roads")
  var content = drawn
  content.layer(roads):
    content.image(shape, mm(1), inch(1), 5, 5)
  discard doc.addJpeg(jpeg)
  discard doc.addPng(png)
  discard Pixels(width: 1, height: 1, channels: 1, pixels: "\0").toPng
  doc.addPage(inches(1, 2), content)
  doAssert doc.pageCount == 1
  doc.setInfo(authors = @["Ann"], language = "de-CH", modified = now())
  doc.finish()
  result = dated.take() & doc.take()

proc writesReport(text: string): string {.anyThread.} =
  let theme = ReportTheme(bodyFont: toTextFont(sfTimesRoman), table: TableStyle(gap: 6))
  var r = initReport(PageA4, text, theme)
  r.heading(text, 2)
  r.paragraph(text, bold(text), italic(text))
  r.paragraph(breakable(text))
  r.paragraph(toReportPart(textRun(text, sfHelvetica, 10)))
  r.beginTable([column(text), column(text, 90), numberColumn(text, share(2))])
  r.row(text, text, 3)
  r.endTable()
  r.space(6)
  r.need(20)
  r.moveTo(r.y - 20)
  r.content.line(r.left, r.bottom, r.right, r.bottom, 1)
  r.newPage()
  discard r.document.addLayer(text)
  r.finish()
  result = r.take()

proc writesObjects(data: string): string {.anyThread.} =
  var dict = initPdfDict(@[("A", toPdf(true)), ("B", toPdf(@[toPdf(1), toPdf(1.5)]))])
  dict["C"] = toPdf(PdfName("Name"))
  dict.del("A")
  for key, value in dict.pairs:
    discard key in dict and dict[key] == value and dict.getOrDefault(key) == value
  discard dict.len
  discard $PdfName("Name") & $(PdfName("Name") == PdfName("Other"))
  var w = initPdfWriter()
  let root = w.reserve()
  discard w.add(toPdf(dict, data))
  discard w.add(dict, data)
  w.put(w.reserve(), dict, data)
  w.put(root, toPdf(dict))
  w.finish(root)
  result = w.take()
  result.addPdf(toPdf(data))
  result.addPdf(dict, data)

proc changesFile(data: string, at: PdfRef): string {.anyThread.} =
  var edit = editPdf(data)
  discard edit.load(at)
  discard edit.resolve(toPdf(at))
  edit.put(at, toPdf(1))
  discard edit.add(toPdf(2))
  discard edit.notes
  discard edit.reader.catalog
  edit.selectPages([edit.pageCount - 1, 0])
  edit.turnPages([0], turnLeft)
  discard edit.page(0)
  discard edit.losses(saveWhole)
  for part in edit.wholeFile:
    discard part
  var update = initPdfUpdate(openPdf(data))
  update.put(update.reserve(), toPdf(1))
  update.delete(update.add(toPdf(2)))
  update.finish()
  result = update.take()

# A caller that lists `PdfError` alone

proc raisesPdfError(o: PdfObject) {.raises: [PdfError], used.} =
  var bytes = ""
  bytes.addPdf(o)
  var w = initPdfWriter()
  discard w.add(o)
  w.put(w.reserve(), o)
  discard w.add(PdfDict(), "")
  w.put(w.reserve(), PdfDict(), "")
  bytes.addPdf(PdfDict(), "")
  w.finish(w.reserve())
  discard w.take()
  var doc = initPdfDocument()
  discard doc.addJpeg("")
  discard doc.addPng("")
  discard doc.addImage(1, 1, 1, "")
  discard doc.addLayer("")
  doc.addPage(inches(1, 1), "")
  doc.addPage(inches(1, 1), Content())
  doc.finish()
  discard doc.take()
  var r = openPdf(bytes)
  discard r.drawList(r.page(r.readPages, 0), r.layers, standIns(initStandIn(bytes)))

proc raisesPdfError(e: var PdfEdit) {.raises: [PdfError], used.} =
  e.selectPages([e.pageCount - 1])
  e.turnPages([0], turnOver)
  e.put(e.page(0), e.load(e.page(0)))
  discard e.losses(saveWhole)
  for part in e.wholeFile:
    discard part

proc raisesPdfError(r: var PdfReader) {.raises: [PdfError], used.} =
  discard r.documentInfo
  discard r.xmpPacket
  discard r.text(r.page(r.readPages, 0))
  discard r.findText("a")
  discard r.pixels(PdfImage())
  discard r.imageFile(PdfImage())

# Every routine of docs/api.md has a call above

func routineHeadings(api: string): seq[string] =
  ## The names of the routines with a heading in `api`, one for each overload.
  result = @[]
  var name = ""
  let lines = api.splitLines
  for i, line in lines:
    if line.startsWith("### `"):
      name = line[5 ..^ 2].replace("&lt;", "<")
    elif name != "" and line == "```text" and
        lines[i + 1].split(' ')[0] in ["proc", "func", "iterator", "template"]:
      result.add name
      name = "" # A signature without a heading of its own is not counted.

func uncalled(api, calls: string): seq[string] =
  ## The routines with a heading in `api` that `calls` does not call.
  result = @[]
  for name in api.routineHeadings:
    if not name.startsWith("="):
      # The hooks, such as `=copy`, are the compiler's to call, where a value is copied.
      let called =
        case name
        of "$":
          "$" in calls
        of "==", "<", "<=":
          " " & name & " " in calls
        of "[]":
          "[LayerId(" in calls
        of "[]=":
          "] = " in calls
        of "contains":
          " in dict" in calls
        else:
          # `.name` or `name(`, and not a part of a longer name.
          var found = false
          var at = calls.find(name)
          while at >= 0 and not found:
            let
              before =
                if at > 0:
                  calls[at - 1]
                else:
                  ' '
              after =
                if at + name.len < calls.len:
                  calls[at + name.len]
                else:
                  ' '
            found =
              before notin IdentChars and after notin IdentChars and
              (before == '.' or after in {'(', ':'})
            at = calls.find(name, at + 1)
          found
      if not called and name notin result:
        result.add name

block everyHeadingIsCalled:
  let
    here = currentSourcePath()
    source = readFile(here)
    calls = source[source.find("\n# Reading") ..< source.find("\n# A caller that")]
    api = readFile(here.parentDir.parentDir / "docs" / "api.md")
    missing = api.uncalled(calls)
  # A page of another form would yield no heading, and so no missing one.
  doAssert api.routineHeadings.len > 100,
    "the headings of docs/api.md are not recognised"
  doAssert missing.len == 0, "no call for these headings of docs/api.md: " & $missing
  let added = "\n### `unwrapped`\n\n```text\nproc unwrapped()\n```\n"
  doAssert (api & added).uncalled(calls) == @["unwrapped"]

# Four threads at once

when compileOption("threads"):
  type
    Seen = object ## What one thread read of the file.
      drawing: PageDrawing
      layers: string
      font: string
      colours: seq[Rgb]
      picture: Picture

    Job = object
      bytes: string ## The file, for a thread that opens it.
      list: ptr DrawList ## The list, for a thread that only paints it.
      seen: Seen
      error: string

  const
    Threads = 4
    View = PictureView(toPixels: [2.0, 0, 0, -2, 0, 200], width: 200, height: 200)
    Page = """
0 0 1 rg 10 10 30 30 re f
/OC /Roads BDC 1 0 0 RG 3 w [7 2] 0 d 5 5 m 60 90 90 60 95 5 c S EMC
/OC /Both BDC q 50 50 40 40 re W n 0 1 0 rg 40 40 m 95 60 l 60 95 l f Q EMC
BT /Shapes 20 Tf 10 60 Td (AB) Tj ET /Mark Do"""

  func stream(entries, data: string): string =
    "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

  proc sample(): string =
    ## A page with two layers, one of them in a rule with an expression, a form, a font
    ## that the file holds, and a spot colour that a calculator function converts.
    let program = fontFile(triangleTables([(65, 3), (66, 5)]))
    pageFile(
      [Page],
      "<</Font<</Shapes 11 0 R>>/ColorSpace<</Spot[/Separation/Gold/DeviceRGB 13 0 R]>>" &
        "/XObject<</Mark 14 0 R>>/Properties<</Roads 8 0 R/Both 10 0 R>>>>",
      [
        "<</Type/OCG/Name(Roads)>>",
        "<</Type/OCG/Name(Names)>>",
        "<</Type/OCMD/VE[/Or 8 0 R[/Not 9 0 R]]>>",
        "<</Type/Font/Subtype/TrueType/BaseFont/Shapes/FirstChar 65/LastChar 66" &
          "/Widths[800 1000]/Encoding/WinAnsiEncoding" &
          "/FontDescriptor<</Flags 32/FontFile2 12 0 R>>>>",
        stream("", program),
        stream(
          "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]",
          "{dup 0.5 gt {dup 0.8 mul 0.1} {0 0} ifelse}",
        ),
        stream("/Subtype/Form/BBox[0 0 100 100]", "0.5 g 70 10 20 20 re f"),
      ],
      "/OCProperties<</OCGs[8 0 R 9 0 R]/D<</Order[(Map)[8 0 R[9 0 R]]]/OFF[9 0 R]>>>>",
    )

  proc paint(list: DrawList): Picture =
    list.picture(list.shown([true, true]), View, 40_000)

  proc read(bytes: string): Seen =
    ## Opens a reader of its own and asks it for everything that `sample` holds.
    result = Seen()
    var r = openPdf(bytes)
    let known = r.layers
    let page = r.page(r.readPages, 0)
    result.drawing = r.drawList(page, known)
    result.picture = result.drawing.list.paint
    result.layers = known.list.mapIt(it.name).join(",") & $known.states
    let font = r.loadFont(page.resources["Font"].dictVal["Shapes"])
    let code = font.nextCode([65'u8], 0)
    result.font = $font.width(code) & $font.outline(code)
    var res = initResources(page.resources)
    let space = res.readSpace(r, toPdf(PdfName("Spot")))
    for tint in [0.25, 0.75]:
      var rgb = Rgb()
      doAssert space.value.toRgb([tint], rgb)
      result.colours.add rgb

  proc work(job: ptr Job) {.thread.} =
    try:
      if job.list == nil:
        job.seen = read(job.bytes)
      else:
        job.seen.picture = job.list[].paint
    except CatchableError as error:
      job.error = error.msg

  proc run(bytes: string, list: ptr DrawList): array[Threads, Job] =
    var threads: array[Threads, Thread[ptr Job]]
    for i, job in result.mpairs:
      job = Job(bytes: bytes, list: list)
      createThread(threads[i], work, addr job)
    joinThreads(threads)
    for job in result:
      doAssert job.error == "", job.error

  let bytes = sample()
  var here = read(bytes)

  block sampleHoldsEverything:
    doAssert here.drawing.notes.len == 0, $here.drawing.notes
    doAssert here.drawing.list.items.len == 5
    doAssert here.drawing.list.glyphs.len == 2
    doAssert here.drawing.list.rules.len > 2
    doAssert here.layers == "Roads,Names@[true, false]"
    doAssert here.colours[0] != here.colours[1]
    doAssert here.picture.rgba.anyIt(it != 0)

  block eachItsOwnReader:
    for job in run(bytes, nil):
      doAssert job.seen == here, "a thread read or painted something else"

  type Drawer = object
    bytes: string
    fonts: ptr StandIns
    list: DrawList
    error: string

  proc drawWith(job: ptr Drawer) {.thread.} =
    try:
      var r = openPdf(job.bytes)
      job.list = r.drawList(r.page(r.readPages, 0), fonts = job.fonts[]).list
    except CatchableError as error:
      job.error = error.msg

  block oneFaceForBoth:
    # Courier is not in the file, so both letters come from the face.
    let
      file = pageFile(["BT /T5 20 Tf 10 60 Td (AB) Tj ET"])
      face = standIns(initStandIn(fontFile(triangleTables([(65, 3), (66, 5)]))))
    var
      jobs: array[2, Drawer]
      threads: array[2, Thread[ptr Drawer]]
    for i, job in jobs.mpairs:
      job = Drawer(bytes: file, fonts: addr face)
      createThread(threads[i], drawWith, addr job)
    joinThreads(threads)
    for job in jobs:
      doAssert job.error == "", job.error
      doAssert job.list.pathCount == 2, "the face gave no shapes"
    doAssert jobs[0].list == jobs[1].list, "the threads made unequal lists"

  const AskingThreads = 8

  type AskGroup = object
    timeout: Duration
    entered: Atomic[int]
    finished, timedOut: Atomic[bool]

  proc gives(face: StandIn): StandIns =
    # Made in the `ask` of `asksFor`, this closure would count the environment that all
    # threads share, each time that one of them enters.
    result.ask = proc(wish: FontWish): Option[StandIn] =
      some(face)

  proc asksFor(face: StandIn, file: string, group: ptr AskGroup): StandIns =
    result.ask = proc(wish: FontWish): Option[StandIn] =
      let entered = group.entered.fetchAdd(1) + 1
      if entered == AskingThreads:
        defer:
          group.finished.store(true)
        # All other threads are still inside their callbacks.
        var r = openPdf(file)
        let drawing = r.drawList(r.page(r.readPages, 0), fonts = gives(face))
        doAssert drawing.list.pathCount == 2
      else:
        let deadline = getMonoTime() + group.timeout
        while not group.finished.load() and getMonoTime() < deadline:
          sleep(1)
        if not group.finished.exchange(true):
          group.timedOut.store(true)
      result = some(face)

  block oneAskForAll:
    var group = AskGroup(timeout: initDuration(seconds = 20))
    let
      file = pageFile(["BT /T5 20 Tf 10 60 Td (AB) Tj ET"])
      face = initStandIn(fontFile(triangleTables([(65, 3), (66, 5)])))
      fonts = asksFor(face, file, addr group)
    var
      jobs: array[AskingThreads, Drawer]
      threads: array[AskingThreads, Thread[ptr Drawer]]
    for i, job in jobs.mpairs:
      job = Drawer(bytes: file, fonts: addr fonts)
      createThread(threads[i], drawWith, addr job)
    joinThreads(threads)
    for job in jobs:
      doAssert job.error == "", job.error
      doAssert job.list.pathCount == 2 and job.list == jobs[0].list
    doAssert not group.timedOut.load(),
      "deadline passed before all threads finished the nested ask"

  block oneAskEndsEarly:
    var group = AskGroup(timeout: initDuration(seconds = 2))
    let
      file = pageFile(["BT /T5 20 Tf 10 60 Td (AB) Tj ET"])
      face = initStandIn(fontFile(triangleTables([(65, 3), (66, 5)])))
      fonts = asksFor(face, file, addr group)
    var
      jobs: array[AskingThreads, Drawer]
      threads: array[AskingThreads, Thread[ptr Drawer]]
    for i, job in jobs.mpairs:
      job = Drawer(bytes: (if i == 0: "not a PDF" else: file), fonts: addr fonts)
      createThread(threads[i], drawWith, addr job)
    joinThreads(threads)
    doAssert jobs[0].error.len > 0, "the early worker error was hidden"
    doAssert group.timedOut.load(), "the waiters did not record the deadline"
    for job in jobs[1 ..^ 1]:
      doAssert job.error == "", job.error
      doAssert job.list.pathCount == 2

  block oneListForAll:
    for job in run("", addr here.drawing.list):
      doAssert job.seen.picture == here.picture, "a thread painted something else"
