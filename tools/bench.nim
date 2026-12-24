## Times jobs on generated PDFs under .scratch/bench, each beside the one call of another
## program that does the same work, and counts our instructions with Callgrind.
## Every program is timed from outside, from its launch to its exit.

import std/[monotimes, os, osproc, sequtils, strformat, strutils, tempfiles, times]
import nimPDFio
import nimPDFio/draw/interpret
import ./benchfiles

const
  WorkDir = ".scratch" / "bench"
  ListScript = currentSourcePath().parentDir / "benchlist.js"
  ReportPages = 3_000
  # Smaller, since Callgrind takes about a hundred times as long as the job.
  WrittenPages = 1_000
  SmallObjects = 100_000
  MapLayers = 30
  PathsPerLayer = 833
  LabelsPerLayer = 833
  Rounds = 5

type
  Job* {.pure.} = enum
    OpenReport = "open-report"
    OpenReportPacked = "open-report-packed"
    ReadObjects = "read-objects"
    ReadObjectsPacked = "read-objects-packed"
    ReadReportPacked = "read-report-packed"
    DrawPlain = "draw-plain"
    DrawPacked = "draw-packed"
    WriteReport = "write-report"

  Program* = enum
    Ours = "nimPDFio"
    Qpdf = "qpdf"
    Mutool = "mutool"

  Contender* = object ## A program with the arguments that make it do a job.
    label*: string
    args*: seq[string]
    best*: float64 = Inf ## Milliseconds of its fastest run.

  Row* = array[Program, Contender] ## Without arguments where a program has no part.

const
  Inputs: array[Job, string] = [
    "report.pdf", "report-packed.pdf", "objects.pdf", "objects-packed.pdf",
    "report-packed.pdf", "map.pdf", "map-packed.pdf", "report-plain.pdf",
  ]
  OpenJobs = {OpenReport, OpenReportPacked}
  ReadJobs = {ReadObjects, ReadObjectsPacked, ReadReportPacked}
  DrawJobs = {DrawPlain, DrawPacked}
  NeedQpdf = {OpenReportPacked, ReadObjectsPacked, ReadReportPacked}

proc makeInputs(dir, qpdf: string, jobs: set[Job]) =
  if jobs * {OpenReport, OpenReportPacked, ReadReportPacked} != {}:
    writeReport(dir / Inputs[OpenReport], ReportPages)
  if jobs * {OpenReportPacked, ReadReportPacked} != {}:
    packObjects(qpdf, dir / Inputs[OpenReport], dir / Inputs[OpenReportPacked])
  if jobs * {ReadObjects, ReadObjectsPacked} != {}:
    writeObjects(dir / Inputs[ReadObjects], SmallObjects)
  if ReadObjectsPacked in jobs:
    packObjects(qpdf, dir / Inputs[ReadObjects], dir / Inputs[ReadObjectsPacked])
  for job in jobs * DrawJobs:
    writeMap(
      dir / Inputs[job], MapLayers, PathsPerLayer, LabelsPerLayer, job == DrawPacked
    )
  if WriteReport in jobs:
    writeReport(dir / Inputs[WriteReport], WrittenPages, compressionLevel = 0)

proc openPages(path: string) =
  var reader = openPdf(readFile(path))
  let pages = reader.readPages()
  for i in 0 ..< pages.pageCount:
    discard reader.page(pages, i)

proc readObjects(path: string) =
  var reader = openPdf(readFile(path))
  for at in reader.refs:
    discard reader.load(at)

proc drawPage(path: string) =
  var reader = openPdf(readFile(path))
  let
    pages = reader.readPages()
    layers = reader.layers(pages, [0])
  discard reader.drawList(reader.page(pages, 0), layers)

proc peakRss(): int =
  for line in lines("/proc/self/status"):
    if line.startsWith("VmHWM:"):
      return line.splitWhitespace()[1].parseInt()
  raise newException(IOError, "VmHWM missing from /proc/self/status")

proc worker(job: Job, dir: string) =
  ## Does one job as a program of its own and prints its peak memory in KiB.
  let path = dir / Inputs[job]
  case job
  of OpenReport, OpenReportPacked:
    openPages(path)
  of ReadObjects, ReadObjectsPacked, ReadReportPacked:
    readObjects(path)
  of DrawPlain, DrawPacked:
    drawPage(path)
  of WriteReport:
    writeReport(dir / "written.pdf", WrittenPages)
  echo peakRss()

func initRow*(job: Job, dir: string, exes: array[Program, string]): Row =
  ## The calls that do `job`. Programs that are not installed get none.
  let path = dir / Inputs[job]
  result = default(Row)
  result[Ours] = Contender(label: $Ours, args: @[exes[Ours], "--worker", $job, dir])
  if job in OpenJobs and exes[Qpdf].len > 0:
    result[Qpdf] =
      Contender(label: "qpdf --show-npages", args: @[exes[Qpdf], "--show-npages", path])
  if exes[Mutool].len > 0:
    result[Mutool] =
      case job
      of OpenReport, OpenReportPacked:
        Contender(label: "mutool pages", args: @[exes[Mutool], "pages", path])
      of ReadObjects, ReadObjectsPacked, ReadReportPacked:
        Contender(
          label: "mutool show grep", args: @[exes[Mutool], "show", path, "grep"]
        )
      of DrawPlain, DrawPacked:
        Contender(
          label: "mutool run toDisplayList",
          args: @[exes[Mutool], "run", ListScript, path],
        )
      of WriteReport:
        Contender(
          label: "mutool clean -z",
          args: @[exes[Mutool], "clean", "-z", path, dir / "cleaned.pdf"],
        )

proc race*(
    contenders: var openArray[Contender],
    rounds: Positive,
    time: proc(args: seq[string]): float64,
) =
  ## Keeps the fastest run of each contender. All of them run once a round, so that a
  ## busy spell of the machine falls on all alike. One without arguments is left out.
  for round in 1 .. rounds:
    for c in contenders.mitems:
      if c.args.len > 0:
        c.best = min(c.best, time(c.args))

proc checkExit(command: string, code: int) =
  if code != 0:
    raise newException(IOError, command & " exited " & $code)

proc timedRun*(args: seq[string]): float64 =
  ## Milliseconds from the launch of a program to its exit. Raises `IOError` when it
  ## fails, for a program that gave up early is no fast one.
  let command = "exec " & quoteShellCommand(args) & " >/dev/null 2>&1"
  let start = getMonoTime()
  let code = execShellCmd(command)
  result = (getMonoTime() - start).inNanoseconds.float64 / 1e6
  checkExit(command, code)

proc workerRss(args: seq[string]): float64 =
  ## Peak memory in MiB that our worker prints.
  let command = "exec " & quoteShellCommand(args)
  let (output, code) = execCmdEx(command)
  checkExit(command, code)
  result = output.strip().parseFloat() / 1024

proc countInstructions(valgrind, dir: string, rows: openArray[Row], jobs: seq[Job]) =
  ## Leaves a Callgrind profile of each job in `dir`. Counts do not depend on the load of
  ## the machine, so all jobs run at once.
  var commands: seq[string]
  for i, job in jobs:
    let args =
      @[
        valgrind,
        "--quiet",
        "--tool=callgrind",
        "--callgrind-out-file=" & dir / $job & ".callgrind",
      ] & rows[i][Ours].args
    commands.add "exec " & quoteShellCommand(args) & " >/dev/null"
  checkExit("Callgrind", execProcesses(commands, {poEvalCommand, poParentStreams}))

proc instructions(dir: string, job: Job): string =
  let path = dir / $job & ".callgrind"
  for line in lines(path):
    if line.startsWith("summary:"):
      return line.splitWhitespace()[1]
  raise newException(IOError, "No Callgrind summary in " & path)

proc findPrograms*(jobs: var set[Job]): array[Program, string] =
  ## Paths of the programs. Names each one that is missing, and takes the jobs whose files
  ## only it can make out of `jobs`.
  result = [getAppFilename(), findExe($Qpdf), findExe($Mutool)]
  if result[Qpdf].len == 0:
    let lost = toSeq(jobs * NeedQpdf).join(", ")
    echo "qpdf is not installed: its column is left out",
      (if lost.len > 0: ", and " & lost & ", whose files it makes" else: "")
    jobs = jobs - NeedQpdf
  if result[Mutool].len == 0:
    echo "mutool is not installed: its column is left out"

proc showLaunches(exes: array[Program, string]) =
  const Idle: array[Program, string] = ["--launch", "--version", "-v"]
  var row = default(Row)
  for program, exe in exes:
    if exe.len > 0:
      row[program] = Contender(label: $program, args: @[exe, Idle[program]])
  row.race(Rounds, timedRun)
  let launches =
    toSeq(row).filterIt(it.args.len > 0).mapIt(fmt"{it.label} {it.best:.1f}")
  echo "Launch alone, part of every time below, in ms: ", launches.join(", ")

func tableLine(cells: openArray[string]): string =
  "| " & cells.join(" | ") & " |"

func cell(theirs, ours: Contender): string =
  if theirs.args.len == 0:
    result = "-"
  else:
    result = fmt"{theirs.label} {theirs.best:.1f} ({theirs.best / ours.best:.2f}x)"

proc showTable(
    dir: string, jobs: seq[Job], rows: seq[Row], others: seq[Program], counted: bool
) =
  let head =
    @["Job", "nimPDFio ms"] & others.mapIt($it & " ms") &
    @["Peak RSS MiB", "nimPDFio Ir"]
  echo tableLine(head)
  echo tableLine(head.mapIt("---"))
  for i, job in jobs:
    let ours = rows[i][Ours]
    echo tableLine(
      @[$job, fmt"{ours.best:.1f}"] & others.mapIt(cell(rows[i][it], ours)) &
        @[
          fmt"{workerRss(ours.args):.1f}",
          (if counted: instructions(dir, job) else: "-"),
        ]
    )

proc explain(jobs: set[Job], exes: array[Program, string]) =
  ## Says under the table what the numbers mean and where the work of two programs differs.
  echo "(x): their time over ours; below 1 nimPDFio is the slower one. Fastest of ",
    Rounds, " runs, launch included."
  if jobs * NeedQpdf != {}:
    echo "The files of open- and read- jobs named packed have their objects in object ",
      "streams, made by qpdf."
  if DrawPacked in jobs:
    echo "draw-packed: the content of the page is deflated."
  if jobs * OpenJobs != {}:
    echo "nimPDFio reads every page's boxes and resources, as mutool pages reads and ",
      "prints its boxes; qpdf only counts the pages."
  if exes[Mutool].len > 0:
    if jobs * ReadJobs != {}:
      echo "mutool show grep also prints every object."
    if jobs * DrawJobs != {}:
      echo "Both keep the page as a list in memory; MuPDF's holds the letters too, ",
        "nimPDFio leaves text out for now and keeps a layer rule for each item."
    if WriteReport in jobs:
      echo "MuPDF reads finished pages and packs at level 6; nimPDFio composes them and ",
        "packs at level 1."

proc benchmark(word: string) =
  var jobs: set[Job]
  for job in Job:
    if word in $job:
      jobs.incl job
  if jobs == {}:
    quit "No benchmark job matches " & word, 2

  let exes = findPrograms(jobs)
  if jobs != {}:
    createDir(WorkDir)
    let
      dir = createTempDir("run-", "", WorkDir)
      order = toSeq(jobs)
      valgrind = findExe("valgrind")
    makeInputs(dir, exes[Qpdf], jobs)
    echo "Fixtures and Callgrind profiles in ", dir
    showLaunches(exes)
    var rows = order.mapIt(initRow(it, dir, exes))
    for row in rows.mitems:
      row.race(Rounds, timedRun)
    if valgrind.len > 0:
      countInstructions(valgrind, dir, rows, order)
    else:
      echo "valgrind is not installed: no instructions are counted"
    let others = [Qpdf, Mutool].filterIt(exes[it].len > 0)
    showTable(dir, order, rows, others, counted = valgrind.len > 0)
    explain(jobs, exes)

when isMainModule:
  let args = commandLineParams()
  if args.len == 3 and args[0] == "--worker":
    worker(parseEnum[Job](args[1]), args[2])
  elif args != @["--launch"]:
    benchmark(args.join(" "))
