## Measures wall time and Callgrind instructions on generated PDFs under .scratch/bench.

import std/[monotimes, os, osproc, strformat, strutils, tempfiles, times]
import nimPDFio
import nimPDFio/draw/[interpret, list, scan]
import ./benchfiles

const
  WorkDir = ".scratch" / "bench"
  ReportPages = 3_000
  Repeats = 5

type
  Job {.pure.} = enum
    OpenReport = "open-report"
    OpenObjects = "open-objects"
    DrawPlain = "draw-plain"
    DrawPacked = "draw-packed"
    TextReport = "text-report"
    WriteReport = "write-report"

  Command = object
    label: string
    args: seq[string]
    best: float64 = Inf

  Sample = object
    ms: float64 = Inf
    rss: int
    work: int64

const Inputs: array[Job, string] = [
  "report.pdf", "objects.pdf", "map.pdf", "map-packed.pdf", "report.pdf", "written.pdf"
]

proc makeInputs(dir: string, jobs: set[Job]) =
  if jobs * {OpenReport, TextReport} != {}:
    writeReport(dir / Inputs[OpenReport], ReportPages)
  if OpenObjects in jobs:
    writeObjects(dir / Inputs[OpenObjects], 200_000)
  for job in jobs * {DrawPlain, DrawPacked}:
    writeMap(dir / Inputs[job], 30, 150_000, 150_000, job == DrawPacked)

proc listPages(path: string): int =
  var reader = openPdf(readFile(path))
  result = reader.readPages().pageCount

proc drawPage(path: string): int =
  var reader = openPdf(readFile(path))
  let
    pages = reader.readPages()
    layers = reader.layers(pages, [0])
    drawing = reader.drawList(reader.page(pages, 0), layers)
  result = drawing.list.items.len

proc textBytes(path: string): int =
  var reader = openPdf(readFile(path))
  let pages = reader.readPages()
  var text: seq[byte]
  for i in 0 ..< pages.pageCount:
    var scanner: ContentScanner
    for at in reader.page(pages, i).contents:
      scanner.addStream(reader.decoded(at))
    var code = scanner.nextOperator()
    while code != NoOperator:
      # The report uses only Tj, with simple-font strings in its content streams.
      if code == op"Tj":
        discard scanner.readString(1, text)
        result += text.len
      code = scanner.nextOperator()

proc milliseconds(since: MonoTime): float64 =
  (getMonoTime() - since).inNanoseconds.float64 / 1e6

proc peakRss(): int =
  for line in lines("/proc/self/status"):
    if line.startsWith("VmHWM:"):
      return line.splitWhitespace()[1].parseInt()
  raise newException(IOError, "VmHWM missing from /proc/self/status")

proc worker(job: Job, run: string) =
  let path = WorkDir / run.extractFilename / Inputs[job]
  let start = getMonoTime()
  let work =
    case job
    of OpenReport, OpenObjects:
      listPages(path).int64
    of DrawPlain, DrawPacked:
      drawPage(path).int64
    of TextReport:
      textBytes(path).int64
    of WriteReport:
      writeReport(path, ReportPages)
      getFileSize(path)
  let ms = milliseconds(start)
  echo ms, " ", peakRss(), " ", work

proc run(
    args: seq[string], discardOutput = false
): tuple[output: string, exitCode: int] =
  # Use the same launch path for the external workloads and version commands.
  let redirect = if discardOutput: " >/dev/null" else: ""
  result = execCmdEx("exec " & quoteShellCommand(args) & redirect)

proc checkedRun(args: seq[string], discardOutput = false): string =
  let (output, code) = run(args, discardOutput)
  if code != 0:
    raise newException(
      IOError, quoteShellCommand(args) & " exited " & $code & "\n" & output
    )
  result = output

proc startup(exe, arg: string) =
  var best = Inf
  for i in 0 ..< Repeats:
    let start = getMonoTime()
    discard checkedRun(@[exe, arg])
    best = min(best, milliseconds(start))
  echo fmt"{exe.extractFilename} startup {best:.2f} ms ({arg})"

proc commands(job: Job, dir, qpdf, mutool: string, nullDraw: bool): seq[Command] =
  let path = dir / Inputs[job]
  case job
  of OpenReport, OpenObjects:
    if qpdf.len != 0:
      result.add Command(
        label: "qpdf --show-npages", args: @[qpdf, "--show-npages", path]
      )
    if mutool.len != 0:
      result.add Command(label: "mutool info", args: @[mutool, "info", path])
  of DrawPlain, DrawPacked:
    if mutool.len != 0:
      result.add Command(label: "mutool trace", args: @[mutool, "trace", path, "1"])
      if nullDraw:
        result.add Command(
          label: "mutool draw -F null",
          args: @[mutool, "draw", "-q", "-F", "null", path, "1"],
        )
  of TextReport, WriteReport:
    discard

proc samples(args: seq[string], others: var seq[Command]): Sample =
  result = Sample()
  for i in 0 ..< Repeats:
    let fields = checkedRun(args).splitWhitespace()
    let sample = Sample(
      ms: fields[0].parseFloat(),
      rss: fields[1].parseInt(),
      work: fields[2].parseBiggestInt(),
    )
    result.ms = min(result.ms, sample.ms)
    result.rss = max(result.rss, sample.rss)
    result.work = sample.work
    for cmd in others.mitems:
      let start = getMonoTime()
      discard checkedRun(cmd.args, discardOutput = true)
      cmd.best = min(cmd.best, milliseconds(start))

proc instructions(valgrind, dir: string, job: Job, args: seq[string]): string =
  result = "-"
  if valgrind.len != 0:
    let path = dir / ($job & ".callgrind")
    discard checkedRun(
      @[valgrind, "--quiet", "--tool=callgrind", "--callgrind-out-file=" & path] & args
    )
    for line in lines(path):
      if line.startsWith("summary:"):
        return line.splitWhitespace()[1]
    raise newException(IOError, "No Callgrind summary in " & path)

proc show(job: Job, sample: Sample, others: seq[Command], ir: string) =
  let
    own = fmt"{sample.ms:.2f}"
    rss = fmt"{sample.rss.float64 / 1024:.1f}"
  var theirs, ratios: seq[string]
  for cmd in others:
    theirs.add fmt"{cmd.label} {cmd.best:.2f}"
    ratios.add fmt"{cmd.best / sample.ms:.2f}x"
  echo "| ",
    job,
    " | ",
    own,
    " | ",
    theirs.join(", "),
    " | ",
    ratios.join(", "),
    " | ",
    rss,
    " | ",
    ir,
    " |"

proc available(exe: string, needed: bool): string =
  if needed:
    result = findExe(exe)
    if result.len == 0:
      echo exe, " unavailable"
  else:
    result = ""

proc benchmark(word: string) =
  var jobs: set[Job]
  for job in Job:
    if word in $job:
      jobs.incl job
  if jobs == {}:
    quit "No benchmark job matches " & word, 2

  createDir(WorkDir)
  let dir = createTempDir("run-", "", WorkDir)
  makeInputs(dir, jobs)
  echo "Fixtures and Callgrind profiles in ", dir
  let
    hasOpen = jobs * {OpenReport, OpenObjects} != {}
    hasDraw = jobs * {DrawPlain, DrawPacked} != {}
    qpdf = available("qpdf", hasOpen)
    mutool = available("mutool", hasOpen or hasDraw)
    valgrind = available("valgrind", true)
  var nullDraw = false
  if qpdf.len != 0:
    startup(qpdf, "--version")
  if mutool.len != 0:
    startup(mutool, "-v")
    if hasDraw:
      let probe =
        if DrawPlain in jobs:
          Inputs[DrawPlain]
        else:
          Inputs[DrawPacked]
      let (output, code) =
        run(@[mutool, "draw", "-q", "-F", "null", dir / probe, "1"], true)
      nullDraw = code == 0
      if not nullDraw:
        echo "mutool draw -F null unavailable (", output.strip(), ")"
  echo "| Job | nimPDFio ms | Other ms | Other / nimPDFio | Peak RSS MiB | nimPDFio Ir |"
  echo "| --- | ---: | --- | --- | ---: | ---: |"
  var written: Sample
  for job in jobs:
    let args = @[getAppFilename(), "--worker", $job, dir.extractFilename]
    var others = commands(job, dir, qpdf, mutool, nullDraw)
    let
      sample = samples(args, others)
      ir = instructions(valgrind, dir, job, args)
    show(job, sample, others, ir)
    if job == WriteReport:
      written = sample
  if WriteReport in jobs:
    echo fmt"Report output {ReportPages.float64 * 1000 / written.ms:.0f} pages/s, " &
      fmt"{written.work.float64 / (1000 * written.ms):.2f} MB/s"
  if hasOpen:
    echo "qpdf counts pages. mutool info also inventories page resources."
  if hasDraw:
    echo "mutool trace includes text and serializes device calls to XML sent to /dev/null."
    echo "nimPDFio builds an in-memory drawing list with paths and layer rules."
    if nullDraw:
      echo "mutool draw -F null runs the page without serializing a drawing list."
  echo "Fastest of five. External times include launch; nimPDFio times cover the job."
  echo "Peak RSS is the largest across the five nimPDFio workers per job."

when isMainModule:
  let args = commandLineParams()
  if args.len == 3 and args[0] == "--worker":
    worker(parseEnum[Job](args[1]), args[2])
  else:
    benchmark(args.join(" "))
