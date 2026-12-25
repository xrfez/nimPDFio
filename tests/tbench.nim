## Holds the files of `nim bench` to what their names say, and its choice of the fastest run.
## Not on Windows: benchmark paths and command stubs require POSIX paths and `/bin/sh`.
## No time is measured here: the runs of the race are numbers written below.
##
## Seen to fail with the thing named broken in tools/:
## - "wrong packing of the report": writeReport left its compression level out.
## - "missing table": a report page had one row less.
## - "map stream has the wrong packing": writeMap skipped the compression branch.
## - "wrong marks in a layer": every ninth path was filled, or the clip was left out.
## - "objects are not packed": packObjects ran qpdf with --object-streams=disable.
## - "not the fastest run": race kept the last run.
## - "a program without a call was run": race did not look for empty arguments.
## - "a failed run was timed": checkExit let every exit code pass.
## - "a failed packing was not told": packObjects ignored the exit code of qpdf.
## - "a job lost its files' maker": findPrograms kept the packed jobs without qpdf.
## - "a missing program got a call": initRow did not look for empty paths.
## - "qpdf was a partner of an open job": initRow gave qpdf --show-npages.
## - "a broken qpdf was launched": launchRow timed qpdf --version.
## - "a broken qpdf was asked its version": partnerVersions ran qpdf --version.
## - "a failure reason was hidden": checkExit dropped stderr.
## - "a failed packing hid its reason": packObjects dropped stderr.
## - "a partner version was hidden": partnerVersions discarded the version text.
## - "packed files were not deterministic": packObjects omitted --deterministic-id.
## - "the row count followed the generator": checkReport compared strokes to ReportRows.
## - "segment counts followed the generator": the map expected used PathSegments.
## - "letter counts followed the generator": the map expected used LabelLetters.
## - "streams were called every object": the note said grep prints every object.
## - "a missing qpdf still had a column": the message said its column is left out.

import std/[assertions, os, strutils, tempfiles]
import nimPDFio
import nimPDFio/draw/[interpret, list, scan]
import ../tools/[bench, benchfiles]

type Marks = object ## What the content of a page has, counted by operator.
  strokes, fills, segments, clips, colours, widths, labels, letters: int

func add(m: var Marks, code: OperatorCode, letters: int) =
  case code
  of op"S":
    inc m.strokes
  of op"f":
    inc m.fills
  of op"l":
    inc m.segments
  of op"W":
    inc m.clips
  of op"RG":
    inc m.colours
  of op"w":
    inc m.widths
  of op"Tj":
    inc m.labels
    m.letters += letters
  else:
    discard

proc marksByLayer(r: var PdfReader, page: PdfPage): seq[Marks] =
  ## The marks before the first layer, then those of each layer.
  result = @[Marks()]
  var
    scanner: ContentScanner
    text: seq[byte]
  for at in page.contents:
    scanner.addStream(r.decoded(at))
  var code = scanner.nextOperator()
  while code != NoOperator:
    if code == op"BDC":
      result.add Marks()
    text.setLen 0
    if code == op"Tj":
      doAssert scanner.readString(1, text), "missing text operand"
    result[^1].add(code, text.len)
    code = scanner.nextOperator()

proc hasFilter(r: var PdfReader, page: PdfPage): bool =
  "Filter" in r.load(page.contents[0]).streamDict

proc checkReport(path: string, pages: int, packed: bool) =
  var r = openPdf(readFile(path))
  let tree = r.readPages()
  doAssert tree.pageCount == pages, "wrong number of report pages"
  for i in 0 ..< pages:
    let page = r.page(tree, i)
    let marks = r.marksByLayer(page)[0]
    # 67 and the label count are literals, not ReportRows: a generator change must fail here.
    doAssert marks.strokes == 67, "the row count followed the generator"
    doAssert marks.labels == 2 * 67 + 3, "the row count followed the generator"
    doAssert r.hasFilter(page) == packed, "wrong packing of the report"

proc checkObjects(path: string, count: int) =
  var r = openPdf(readFile(path))
  doAssert r.readPages().pageCount == 1, "missing page in the object fixture"
  let
    root = r.resolve(r.trailer["Root"])
    index = r.resolve(root.dictVal["BenchObjects"])
  doAssert index.arrayVal.len == count, "wrong number of small objects"
  for i, value in index.arrayVal:
    doAssert r.resolve(value).intVal == i, "wrong small object"

proc objectStreams(path: string): int =
  var r = openPdf(readFile(path))
  result = 0
  for at in r.refs:
    let value = r.load(at)
    if value.kind == pkStream and
        value.streamDict.getOrDefault("Type") == toPdf(PdfName("ObjStm")):
      inc result

proc main() =
  let dir = createTempDir("bench-fixtures-", "")
  defer:
    removeDir(dir)

  block report:
    writeReport(dir / "report.pdf", 3)
    checkReport(dir / "report.pdf", 3, packed = true)
    writeReport(dir / "plain.pdf", 3, compressionLevel = 0)
    checkReport(dir / "plain.pdf", 3, packed = false)

  block maps:
    const
      Paths = 201
      Labels = 4
      Expected = Marks(
        strokes: 175,
        fills: 26,
        segments: Paths * 6,
        clips: 1,
        colours: 5,
        widths: 2,
        labels: Labels,
        letters: Labels * 6,
      )
    for packed in [false, true]:
      let path = dir / "map.pdf"
      writeMap(path, 3, Paths, Labels, packed)
      var r = openPdf(readFile(path))
      let
        pages = r.readPages()
        layers = r.layers()
        page = r.page(pages, 0)
        drawing = r.drawList(page, layers)
      doAssert pages.pageCount == 1 and layers.list.len == 3, "wrong map size or layers"
      doAssert r.hasFilter(page) == packed, "map stream has the wrong packing"
      let seen = r.marksByLayer(page)
      doAssert seen[1].segments == Paths * 6, "segment counts followed the generator"
      doAssert seen[1].letters == Labels * 6, "letter counts followed the generator"
      doAssert seen == @[Marks(), Expected, Expected, Expected],
        "wrong marks in a layer"

      for i in 0 ..< layers.list.len:
        var states = @[false, false, false]
        states[i] = true
        let shown = drawing.list.shown(states)
        var strokes, fills: int
        for item in drawing.list.items:
          if shown[item.vis.int]:
            strokes += int(item.kind == dkStroke)
            fills += int(item.kind == dkFill)
        doAssert strokes == Expected.strokes and fills == Expected.fills,
          "map paths are assigned to the wrong layer"

  block objects:
    let path = dir / "objects.pdf"
    writeObjects(path, 7)
    checkObjects(path, 7)
    # Beside the small ones: their list, the page, its parent and the catalog.
    doAssert openPdf(readFile(path)).refs.len == 7 + 4, "wrong number of objects"
    doAssert objectStreams(path) == 0, "objects are packed"
    var told = false
    try:
      packObjects(dir / "no-such-program", path, dir / "never.pdf")
    except IOError:
      told = true
    doAssert told, "a failed packing was not told"

  block packedObjects:
    let qpdf = findExe("qpdf")
    if qpdf.len == 0:
      doAssert not (defined(linux) and existsEnv("CI")), "qpdf is not installed"
      echo "skipped: qpdf is not installed"
    else:
      let
        objects = dir / "objects-packed.pdf"
        report = dir / "report-packed.pdf"
      packObjects(qpdf, dir / "objects.pdf", objects)
      checkObjects(objects, 7)
      packObjects(qpdf, dir / "report.pdf", report)
      checkReport(report, 3, packed = true)
      for path in [objects, report]:
        doAssert objectStreams(path) > 0, "objects are not packed"
      let again = dir / "objects-again.pdf"
      packObjects(qpdf, dir / "objects.pdf", again)
      doAssert readFile(objects) == readFile(again),
        "packed files were not deterministic"

block fastestRun:
  var
    contenders = [
      Contender(label: "ours", args: @["ours"]),
      Contender(label: "absent"),
      Contender(label: "theirs", args: @["theirs"]),
    ]
    order: seq[string]
  proc time(args: seq[string]): float64 =
    const Runs = [5.0, 9.0, 3.0, 7.0, 4.0, 8.0]
    doAssert args.len > 0, "a program without a call was run"
    result = Runs[order.len]
    order.add args[0]

  contenders.race(3, time)
  doAssert contenders[0].best == 3 and contenders[2].best == 7, "not the fastest run"
  doAssert order == @["ours", "theirs", "ours", "theirs", "ours", "theirs"],
    "the programs did not take turns"

block failedRun:
  var told = false
  try:
    discard timedRun(@["no-such-program"])
  except IOError:
    told = true
  doAssert told, "a failed run was timed"

block missingPrograms:
  let path = getEnv("PATH")
  putEnv("PATH", "")
  var jobs = {OpenReport, ReadReportPacked, WriteReport}
  let exes = findPrograms(jobs)
  putEnv("PATH", path)
  doAssert jobs == {OpenReport, WriteReport}, "a job lost its files' maker"
  for job in Job:
    let alone = initRow(job, "", exes)
    doAssert alone[Ours].args.len > 0, "a job without our worker"
    doAssert alone[Qpdf].args.len == 0 and alone[Mutool].args.len == 0,
      "a missing program got a call"
    let full = initRow(job, "", [Ours: "bench", Qpdf: "qpdf", Mutool: "mutool"])
    doAssert full[Mutool].args.len > 0, "a job without a partner"
    doAssert full[Qpdf].args.len == 0, "qpdf was a partner of " & $job

main()

proc writeStub(dir, name, body: string): string =
  result = dir / name
  writeFile(result, "#!/bin/sh\n" & body & "\n")
  inclFilePermissions(result, {fpUserExec})

block partners:
  let exes = [Ours: "bench", Qpdf: "qpdf", Mutool: "mutool"]
  var rows: seq[Row]
  for job in Job:
    let row = initRow(job, "/d", exes)
    rows.add row
    doAssert row[Qpdf].args.len == 0, "qpdf was a partner of " & $job
    doAssert "show-npages" notin row[Mutool].args.join(" "), "qpdf was a partner"
    doAssert row[Mutool].args.len > 0, "a job without a partner"
  let open = initRow(OpenReport, "/d", exes)
  doAssert open[Mutool].label == "mutool pages", "open job partner"
  doAssert open[Mutool].args == @["mutool", "pages", "/d/report.pdf"],
    "open job partner"
  let packed = initRow(OpenReportPacked, "/d", exes)
  doAssert packed[Mutool].args == @["mutool", "pages", "/d/report-packed.pdf"],
    "qpdf was a partner of an open job"
  doAssert tablePrograms(rows) == @[Mutool], "qpdf still had a column"

block sentences:
  let open = notes({OpenReport, OpenReportPacked}, mutool = true).join("\n")
  doAssert "mutool pages" in open, "open jobs unnamed"
  doAssert "visit every page" in open, "open jobs unnamed"
  doAssert "show-npages" notin open, "qpdf counted as a partner"
  doAssert "only counts" notin open, "qpdf counted as a partner"
  let read = notes({ReadObjects, ReadReportPacked}, mutool = true).join("\n")
  doAssert "stream dictionaries and markers" in read, "streams were called every object"
  doAssert "not the stream bytes" in read, "streams were called every object"
  doAssert "prints every object" notin read, "streams were called every object"
  let said = qpdfMissing({OpenReportPacked, ReadObjectsPacked})
  doAssert "column" notin said, "a missing qpdf still had a column"
  doAssert "open-report-packed" in said, "a missing qpdf still had a column"
  doAssert qpdfMissing({DrawPlain}) == "", "a missing qpdf still had a column"

block launches:
  let row = launchRow([Ours: "bench", Qpdf: "qpdf", Mutool: "mutool"])
  doAssert row[Qpdf].args.len == 0, "a broken qpdf was launched"
  doAssert row[Mutool].args == @["mutool", "-v"], "a broken qpdf was launched"
  doAssert row[Ours].args == @["bench", "--launch"], "a broken qpdf was launched"

block versionsAndFailures:
  let dir = createTempDir("bench-stubs-", "")
  defer:
    removeDir(dir)
  let
    versioned = writeStub(dir, "mutool", "echo mutool version stub-9 >&2")
    broken = writeStub(dir, "qpdf", "echo qpdf-broke >&2; exit 42")
    failing = writeStub(dir, "fail", "echo not-a-partner >&2; exit 42")
  var asked = ""
  try:
    let lines = partnerVersions([Ours: "", Qpdf: broken, Mutool: versioned])
    doAssert lines == @["mutool version stub-9"],
      "a partner version was hidden: " & $lines
  except IOError as e:
    asked = e.msg
  doAssert asked.len == 0, "a broken qpdf was asked its version: " & asked
  var told = ""
  try:
    discard timedRun(@[failing])
  except IOError as e:
    told = e.msg
  doAssert "not-a-partner" in told, "a failure reason was hidden: " & told
  doAssert "42" in told, "a failure reason was hidden: " & told
  told = ""
  try:
    packObjects(broken, broken, dir / "out.pdf")
  except IOError as e:
    told = e.msg
  doAssert "qpdf-broke" in told, "a failed packing hid its reason: " & told
