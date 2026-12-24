## Times jobs on generated PDFs under .scratch/bench, each beside the one call of another
## program that does the same work, and counts our instructions with Callgrind.
## Every program is timed from outside, from its launch to its exit.
## A partner's version is printed once, before those timed runs.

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
    ## A measured piece of work. `nim bench` runs each job whose name contains the given word.
    OpenReport = "open-report"
      ## Opens a classic report and reads every page's boxes and resources.
    OpenReportPacked = "open-report-packed"
      ## Opens a report whose objects sit in object streams, and reads every page.
    ReadObjects = "read-objects"
      ## Loads every object of a classic file of many small objects.
    ReadObjectsPacked = "read-objects-packed"
      ## Loads every object of that file after its objects were packed into streams.
    ReadReportPacked = "read-report-packed"
      ## Loads every object of a packed report, including the bytes of its page streams.
    DrawPlain = "draw-plain" ## Builds the drawing list of one classic map page.
    DrawPacked = "draw-packed"
      ## Builds the drawing list of one map page whose content is deflated.
    WriteReport = "write-report"
      ## Writes a report, composing each page and packing its streams at level 1.

  Program* = enum
    ## A program the benchmark times, plus qpdf, which only packs fixture objects.
    Ours = "nimPDFio" ## This library, run as its own worker.
    Qpdf = "qpdf" ## Packs objects into streams for fixtures. Not a timed partner.
    Mutool = "mutool" ## The partner whose one call does the same work as the job.

  Contender* = object ## A program with the arguments that make it do a job.
    label*: string ## Words shown for this program in the table.
    args*: seq[string]
      ## Command and arguments. Empty when the program has no part in the job.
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
  ## The calls that do `job`. A missing program gets none. qpdf gets none: its page
  ## count prints `/Count` and reads no page, while this job and `mutool pages` visit
  ## every page.
  let path = dir / Inputs[job]
  result = default(Row)
  result[Ours] = Contender(label: $Ours, args: @[exes[Ours], "--worker", $job, dir])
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

func shellCommand(args: seq[string], sinkOut: bool): string =
  result = "exec " & quoteShellCommand(args)
  if sinkOut:
    result.add " >/dev/null"

proc runText(args: seq[string], sinkOut: bool): tuple[text: string, code: int] =
  ## Runs a program. Stdout is discarded when `sinkOut`, so a long listing is not kept.
  ## Stderr is always kept, for the failure reason.
  let ran = execCmdEx(shellCommand(args, sinkOut), {poEvalCommand, poStdErrToStdout})
  result = (ran.output, ran.exitCode)

proc checkExit(command: string, code: int, told: string) =
  if code != 0:
    let reason = told.strip()
    if reason.len == 0:
      raise newException(IOError, command & " exited " & $code)
    else:
      raise newException(IOError, command & " exited " & $code & ": " & reason)

proc checkExit(command: string, code: int) =
  checkExit(command, code, "")

proc timedRun*(args: seq[string]): float64 =
  ## Milliseconds from the launch of a program to its exit. Raises `IOError` when it
  ## fails, and the message keeps the program's stderr: a program that gave up early
  ## is no fast one.
  let start = getMonoTime()
  let ran = runText(args, sinkOut = true)
  result = (getMonoTime() - start).inNanoseconds.float64 / 1e6
  checkExit(shellCommand(args, true), ran.code, ran.text)

proc workerRss(args: seq[string]): float64 =
  ## Peak memory in MiB that our worker prints.
  let ran = runText(args, sinkOut = false)
  checkExit(shellCommand(args, false), ran.code, ran.text)
  result = ran.text.strip().parseFloat() / 1024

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

func qpdfMissing*(jobs: set[Job]): string =
  ## What to say when qpdf cannot pack the files a job needs. Empty when none need it.
  ## qpdf has no column: it is not a partner.
  var names: seq[string]
  for job in Job:
    if job in jobs and job in NeedQpdf:
      names.add $job
  if names.len == 0:
    result = ""
  else:
    result =
      "qpdf is not installed: left out the jobs whose files it makes: " &
      names.join(", ")

proc findPrograms*(jobs: var set[Job]): array[Program, string] =
  ## Paths of the programs. When qpdf is missing, names the jobs whose packed files it
  ## makes and takes them out of `jobs`. Names mutool when its column cannot be filled.
  result = [getAppFilename(), findExe($Qpdf), findExe($Mutool)]
  if result[Qpdf].len == 0:
    let said = qpdfMissing(jobs)
    if said.len > 0:
      echo said
      jobs = jobs - NeedQpdf
  if result[Mutool].len == 0:
    echo "mutool is not installed: its column is left out"

func launchRow*(exes: array[Program, string]): Row =
  ## Idle calls whose launch is timed apart from the job. qpdf is left out: it is not a
  ## partner, so a broken copy must not abort a job that does not need it to pack files.
  const Idle: array[Program, string] = ["--launch", "--version", "-v"]
  result = default(Row)
  for program, exe in exes:
    if exe.len > 0 and program != Qpdf:
      result[program] = Contender(label: $program, args: @[exe, Idle[program]])

proc showLaunches(exes: array[Program, string]) =
  var row = launchRow(exes)
  row.race(Rounds, timedRun)
  let launches =
    toSeq(row).filterIt(it.args.len > 0).mapIt(fmt"{it.label} {it.best:.1f}")
  echo "Launch alone, part of every time below, in ms: ", launches.join(", ")

proc partnerVersions*(exes: array[Program, string]): seq[string] =
  ## The version line of each timed partner, asked once, before any timed run.
  ## qpdf is skipped: it is not a partner, so a broken copy must not abort other jobs.
  const VersionArg: array[Program, string] = ["", "--version", "-v"]
  for program, exe in exes:
    if exe.len > 0 and program != Qpdf and VersionArg[program].len > 0:
      let args = @[exe, VersionArg[program]]
      let ran = runText(args, sinkOut = false)
      checkExit(shellCommand(args, false), ran.code, ran.text)
      let line = ran.text.strip().splitLines()
      if line.len > 0 and line[0].len > 0:
        result.add line[0]

func tableLine(cells: openArray[string]): string =
  "| " & cells.join(" | ") & " |"

func cell(theirs, ours: Contender): string =
  if theirs.args.len == 0:
    result = "-"
  else:
    result = fmt"{theirs.label} {theirs.best:.1f} ({theirs.best / ours.best:.2f}x)"

func tablePrograms*(rows: openArray[Row]): seq[Program] =
  ## Partners that have a call, in column order. A program with no call has no column.
  for program in [Qpdf, Mutool]:
    var called = false
    for row in rows:
      if row[program].args.len > 0:
        called = true
    if called:
      result.add program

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

func notes*(jobs: set[Job], mutool: bool): seq[string] =
  ## Sentences under the table: what (x) means, and where two programs differ.
  result.add "(x): their time over ours; below 1 nimPDFio is the slower one. Fastest of " &
    $Rounds & " runs, launch included."
  if jobs * NeedQpdf != {}:
    result.add "The files of open- and read- jobs named packed have their objects in object " &
      "streams, made by qpdf."
  if DrawPacked in jobs:
    result.add "draw-packed: the content of the page is deflated."
  if mutool and jobs * OpenJobs != {}:
    result.add "nimPDFio and mutool pages both visit every page; nimPDFio reads each page's " &
      "boxes and resources, and mutool pages reads and prints its boxes."
  if mutool and jobs * ReadJobs != {}:
    result.add "mutool show grep prints stream dictionaries and markers, not the stream " &
      "bytes; nimPDFio's load copies those bytes, including the page data of " &
      "read-report-packed."
  if mutool and jobs * DrawJobs != {}:
    result.add "Both keep the page as a list in memory; MuPDF's holds the letters too, " &
      "nimPDFio leaves text out for now and keeps a layer rule for each item."
  if mutool and WriteReport in jobs:
    result.add "MuPDF reads finished pages and packs at level 6; nimPDFio composes them and " &
      "packs at level 1."

proc explain(jobs: set[Job], exes: array[Program, string]) =
  ## Says under the table what the numbers mean and where the work of two programs differs.
  for line in notes(jobs, exes[Mutool].len > 0):
    echo line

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
    let versions = partnerVersions(exes)
    if versions.len > 0:
      echo "Versions, asked once: ", versions.join("; ")
    showLaunches(exes)
    var rows = order.mapIt(initRow(it, dir, exes))
    for row in rows.mitems:
      row.race(Rounds, timedRun)
    if valgrind.len > 0:
      countInstructions(valgrind, dir, rows, order)
    else:
      echo "valgrind is not installed: no instructions are counted"
    showTable(dir, order, rows, tablePrograms(rows), counted = valgrind.len > 0)
    explain(jobs, exes)

when isMainModule:
  let args = commandLineParams()
  if args.len == 3 and args[0] == "--worker":
    worker(parseEnum[Job](args[1]), args[2])
  elif args != @["--launch"]:
    benchmark(args.join(" "))
