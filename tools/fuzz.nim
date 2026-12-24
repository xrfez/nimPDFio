## Builds and runs the fuzz targets of tests/fuzz. The one place that knows how.
##
##   nim fuzz <target> [seconds]   # one target, 60 seconds when none are given
##   nim fuzzAll [seconds]         # every target in turn, 5 seconds each
##
## A target is a file of tests/fuzz that has a libFuzzer entry point. Its seeds come from its
## own `-d:fuzzSeeds` build, or from that of the test file which imports it. Binary, corpus and
## findings are under .scratch/fuzz/<target>/. A finding is also printed as hex, the first
## 16,384 bytes when it is longer, with its length and one shell line that writes those bytes
## to finding.bin. It needs clang with libFuzzer.
##
## A target that needs more than the common settings says so in one line of its head comment,
## naming any of `release`, `max_len=<bytes>` and `timeout=<seconds>`:
##
##   ## Fuzz settings: release, max_len=4096, timeout=5

import std/[algorithm, cmdline, os, sequtils, strutils, tables, times]

const
  TargetDir = "tests/fuzz"
  WorkDir = ".scratch/fuzz"
  SettingsMark = "## Fuzz settings:"
  Sanitizers = "-fsanitize=fuzzer,address,undefined"
  FindingPrefixes = ["crash-", "leak-", "oom-", "timeout-"]
  ShownBytes = 16_384
    ## How much of a finding a log prints. A longer input gives this and its length.

type Settings = object
  release: bool
  limits: seq[string] ## libFuzzer options

proc targets(): seq[string] =
  result = @[]
  for path in walkFiles(TargetDir / "*.nim"):
    if "LLVMFuzzerTestOneInput" in readFile(path):
      result.add path.splitFile.name
  result.sort()

proc sourceOf(target: string): string =
  TargetDir / target & ".nim"

proc settingsOf(target: string): Settings =
  ## Reads the target's settings line. Quits on a word it does not know, so that a
  ## misspelled limit is not silently dropped.
  result = Settings()
  for line in lines(sourceOf(target)):
    if line.startsWith(SettingsMark):
      for word in line.substr(SettingsMark.len).split(','):
        let setting = word.strip
        if setting == "release":
          result.release = true
        elif setting.startsWith("max_len=") or setting.startsWith("timeout="):
          result.limits.add "-" & setting
        else:
          quit sourceOf(target) & ": unknown fuzz setting '" & setting & "'"

proc seedSource(target: string): string =
  ## The file whose `-d:fuzzSeeds` build writes the target's seeds, or "".
  const Mark = "defined(fuzzSeeds)"
  result = ""
  if Mark in readFile(sourceOf(target)):
    result = sourceOf(target)
  else:
    for path in walkFiles("tests/t*.nim"):
      let text = readFile(path)
      if Mark in text and "./fuzz/" & target in text:
        result = path

proc run(command: string, args: openArray[string]): bool =
  let line = quoteShell(command) & " " & args.mapIt(quoteShell(it)).join(" ")
  echo line
  execShellCmd(line) == 0

proc compile(source, binary: string, flags: openArray[string]): bool =
  var args = @["c", "--hints:off", "--warnings:off", "-o:" & binary]
  args.add flags
  args.add source
  run(getCurrentCompilerExe(), args)

proc makeSeeds(target, corpus: string): bool =
  let source = seedSource(target)
  if source.len == 0:
    result = true
  else:
    let maker = WorkDir / target / "seeds".addFileExt(ExeExt)
    result =
      compile(source, maker, ["-d:fuzzSeeds"]) and run(absolutePath(maker), [corpus])

proc buildFuzzer(target, binary: string, settings: Settings): bool =
  var flags = @[
    "--cc:clang",
    "--noMain:on",
    "--panics:on",
    "-d:noSignalHandler",
    "-d:useMalloc",
    "--passC:" & Sanitizers,
    # Undefined behaviour must stop the run; by default it is only printed.
    "--passC:-fno-sanitize-recover=undefined",
    "--passL:" & Sanitizers,
  ]
  if settings.release:
    flags.add "-d:release"
  compile(sourceOf(target), binary, flags)

proc restoreLine(hex: string): string =
  ## One shell line that writes `hex` back to finding.bin.
  let code = "open(\"finding.bin\",\"wb\").write(bytes.fromhex(\"" & hex & "\"))"
  result = "python3 -c " & quoteShell(code)

proc describeFinding(path: string): string =
  ## The path, the input as hex up to 16,384 bytes, and a shell line that writes those
  ## bytes back. A longer input also gives its full length.
  let data = readFile(path)
  let shown =
    if data.len > ShownBytes:
      data[0 ..< ShownBytes]
    else:
      data
  let hex = shown.toHex
  let note =
    if data.len > ShownBytes:
      "first " & $ShownBytes & " of " & $data.len & " bytes"
    else:
      $data.len & " bytes"
  result = path & " (" & note & "): " & hex & "\n" & restoreLine(hex)

proc findings(folder: string): Table[string, Time] =
  ## The inputs libFuzzer has saved as failures, with the time each was written.
  result = initTable[string, Time]()
  for _, path in walkDir(folder):
    let name = path.extractFilename
    if FindingPrefixes.anyIt(name.startsWith(it)):
      result[path] = getLastModificationTime(path)

proc fuzz(target: string, seconds: int): string =
  ## Builds, seeds and runs one target. Returns what failed, or "".
  let
    folder = WorkDir / target
    corpus = folder / "corpus"
    binary = folder / target.addFileExt(ExeExt)
    settings = settingsOf(target)
  createDir(corpus)
  if not makeSeeds(target, corpus):
    result = "the seeds could not be made"
  elif not buildFuzzer(target, binary, settings):
    result = "it did not build"
  else:
    let before = findings(folder)
    var args = @[
      "-max_total_time=" & $seconds,
      "-rss_limit_mb=2048",
      "-artifact_prefix=" & folder & "/",
    ]
    args.add settings.limits
    args.add corpus
    if run(absolutePath(binary), args):
      result = ""
    else:
      # The same input found again is written again, under the same name.
      var inputs: seq[string] = @[]
      for path, written in findings(folder):
        if path notin before or before[path] != written:
          inputs.add path
      if inputs.len == 0:
        result = "the run failed without saving an input"
      else:
        result =
          "a finding, its input is in " & inputs.mapIt(describeFinding(it)).join("\n")

proc usage(known: seq[string]) =
  quit "Usage: nim fuzz <target> [seconds] | nim fuzzAll [seconds]\nTargets:\n  " &
    known.join("\n  ")

proc secondsFrom(text: string, known: seq[string]): int =
  ## A whole number above 0: libFuzzer reads 0 as "for ever".
  result = 0
  try:
    result = parseInt(text)
  except ValueError:
    discard
  if result <= 0:
    usage(known)

when isMainModule:
  setCurrentDir(currentSourcePath().parentDir.parentDir)
  let
    args = commandLineParams()
    known = targets()
  var failed: seq[string] = @[]
  if args.len in 1 .. 2 and args[0] == "--all":
    let seconds =
      if args.len == 2:
        secondsFrom(args[1], known)
      else:
        5
    for target in known:
      let failure = fuzz(target, seconds)
      if failure.len > 0:
        failed.add target & ": " & failure
  elif args.len in 1 .. 2 and args[0] in known:
    let seconds =
      if args.len == 2:
        secondsFrom(args[1], known)
      else:
        60
    let failure = fuzz(args[0], seconds)
    if failure.len > 0:
      failed.add args[0] & ": " & failure
  else:
    usage(known)
  for line in failed:
    echo "FAILED ", line
  if failed.len > 0:
    quit 1
