## Misspelling a proc in the README or adding a broken example under docs/ fails this test.
## A nonzero exit and a fragment that does not compile also fail it.
## For example, adding `quit 1` to the first README example fails with README.md (exit 1).
## Nonstandard fence lines, unfenced indented code, unclosed blocks, and a README with no
## runnable Nim example fail. Unfenced code on the same line as a quote or list marker
## is outside the scan.
## Removing the checks for file operation names, the writeFile allowance or leading tabs
## and spaces makes example_rules fail. Refusing file access in fragments fails it too.
## Refusing open with fmWrite on saving pages fails example_rules. Allowing open there
## without fmWrite, or allowing it on other pages, fails it too.
## A `nim fragment` block is a whole program that is compiled and never run, so it may
## name a file of the reader's. Full Nim blocks are compiled and run.
## An example naming os, dirs, files or paths is also checked with `nim check --os:windows`, which
## fails for a program that walkFiles on Windows could make raise OSError beyond its `try`.
## Checking only import lines misses the wrapped import in windows_check.
## Giving every running example the same slot makes example_queue compile the wrong program.
## Waiting for a whole group to finish makes example_queue miss the last example's signal.
## Stopping at the first short read makes child_output lose the rest of a diagnostic.
## Without the leading blank lines, the compiler reports the temporary file's line.
## A fragment sent to `nim check` accepted `ensureMove` of a copied string. Running
## every fragment executed `quit 1`.

import
  std/[algorithm, assertions, os, osproc, sequtils, streams, strutils, tempfiles, times]

import ./[childoutput, compilerpaths]

const Root = currentSourcePath().parentDir.parentDir

type Example = object
  page, code: string
  line: int
  fragment: bool

const FenceProblem =
  "a line holding ``` or ~~~ must be exactly ```nim, ```nim fragment, ```sh or ```text " &
  "to open a block or ``` to close it: no indent, list, quote, other language or trailing " &
  "space, and none inside prose or code"

const
  WriteFilePages =
    ["README.md", "docs/guide/write-a-report.md", "docs/guide/write-a-table.md"]
  FileProblem =
    "use in-memory bytes in runnable examples or show file access in a ```nim fragment block"
  IndentProblem =
    "put indented code in a fenced block and indent prose by at most three spaces"

func namesFileOperation(line, page: string): bool =
  # This also catches command calls, UFCS and references to the proc without parentheses.
  let maySave = page in WriteFilePages
  var opensFile, writesMode = false
  for (token, isIdentifier) in line.tokenize(IdentChars + {'\x80' .. '\xFF'}):
    if isIdentifier:
      case token.normalize()
      of "readfile", "newfilestream":
        return true
      of "writefile":
        if not maySave:
          return true
      of "open":
        opensFile = true
      of "fmwrite":
        writesMode = true
      else:
        discard
  result = opensFile and not (maySave and writesMode)

func codeIndent(line: string): bool =
  var spaces = 0
  for ch in line:
    case ch
    of ' ':
      inc spaces
    of '\t':
      return true
    else:
      break
  result = spaces >= 4

func scan(
    pages: openArray[tuple[name, text: string]], problems: var seq[string]
): seq[Example] =
  const
    NimOpening = "```nim"
    FragmentOpening = "```nim fragment"
    Openings = [NimOpening, FragmentOpening, "```sh", "```text"]
  for (name, text) in pages:
    var
      opened, number: int
      example: Example
    for line in text.splitLines():
      inc number
      if opened == 0 and line in Openings:
        opened = number
        if line in [NimOpening, FragmentOpening]:
          example = Example(page: name, line: number, fragment: line == FragmentOpening)
      elif opened != 0 and line == "```":
        if example.line != 0:
          result.add move(example)
        opened = 0
      elif "```" in line or "~~~" in line:
        let context =
          if opened == 0:
            ""
          else:
            " (block open since line " & $opened & ")"
        problems.add name & ":" & $number & ": " & FenceProblem & context
      elif opened == 0 and codeIndent(line):
        problems.add name & ":" & $number & ": " & IndentProblem
      elif example.line != 0:
        if not example.fragment and namesFileOperation(line, name):
          problems.add name & ":" & $number & ": " & FileProblem
        example.code.add line & "\n"
    if opened != 0:
      problems.add name & ":" & $opened & ": block is still open at the end of the page"
  if result.len == 0:
    problems.add "0 documentation examples checked"

func importsOs(code: string): bool =
  for token, isIdentifier in code.tokenize(IdentChars):
    if isIdentifier and token in ["os", "dirs", "files", "paths"]:
      return true

type
  ExampleCommand = object
    dir, source, label: string
    args: seq[string]

  RunningExample = tuple[index, slot: int, child: Process]

proc exampleCommands(all: seq[Example], scratch: string): seq[ExampleCommand] =
  let paths = compilerPaths()
  for i, example in all:
    let dir = scratch / $i
    createDir(dir)
    let source = dir / "example.nim"
    # Leading blank lines make the compiler's line number the page's line.
    writeFile(source, "\n".repeat(example.line) & example.code)
    let place = example.page & ":" & $example.line
    # A fragment requires a whole compile too: nim check accepts some invalid copies.
    # Most of the time is the C compiler's: it gets four processes and pipes, no files
    # between its stages.
    var args =
      @["c", "--hints:off", "--warnings:off"] & paths &
      @["--outdir:" & dir, "--parallelBuild:4", "--passC:-pipe"]
    if not example.fragment:
      args.add "-r"
    result.add ExampleCommand(dir: dir, source: source, label: place, args: args)
    when not defined(windows):
      if example.code.importsOs:
        # Windows walkFiles can raise OSError where Linux walkFiles raises nothing.
        result.add ExampleCommand(
          dir: dir,
          source: source,
          label: place & " --os:windows check",
          args: @["check", "--os:windows", "--hints:off", "--warnings:off"] & paths,
        )

proc exampleJobs(value: string): int =
  # The tester runs other files beside this one; more than eight has not been measured.
  try:
    result = min(8, max(1, parseInt(value)))
  except ValueError:
    result = 4

proc captureExample(): int =
  # Drain each compiler in a separate process so a busy pipe cannot hold up the queue.
  let child = startProcess(
    paramStr(3), args = commandLineParams()[3 .. ^1], options = {poStdErrToStdOut}
  )
  defer:
    child.close()
  writeFile(paramStr(2), child.outputStream.readToEnd())
  result = child.waitForExit()

proc runExamples(
    commands: seq[ExampleCommand], scratch: string, jobs: int
): seq[string] =
  var
    next = 0
    freeSlots = toSeq(0 ..< jobs)
    running: seq[RunningExample]
    failures = newSeq[string](commands.len)
  try:
    while next < commands.len or running.len > 0:
      while next < commands.len and running.len < jobs:
        let log = scratch / ($next & ".log")
        let command = commands[next]
        # The examples that run in one slot, one after another, share a cache, so that a C
        # file that stays the same is not compiled again. Their source must stay in one
        # folder too: Nim writes that folder's name into every C file.
        let slot = freeSlots.pop()
        let slotDir = scratch / ("slot" & $slot)
        createDir(slotDir)
        let source = slotDir / "example.nim"
        copyFile(command.source, source)
        let child = startProcess(
          getAppFilename(),
          workingDir = command.dir,
          args =
            @[
              "--capture-example",
              log,
              getCurrentCompilerExe(),
              command.args[0],
              "--nimcache:" & slotDir / "cache",
            ] & command.args[1 ..^ 1] & source,
          options = {poParentStreams},
        )
        running.add (next, slot, child)
        inc next
      var i = 0
      while i < running.len:
        let (index, slot, child) = running[i]
        let code = child.peekExitCode()
        if code == -1:
          inc i
        else:
          running.del(i)
          freeSlots.add slot
          child.close()
          if code != 0:
            let log = scratch / ($index & ".log")
            failures[index] =
              readFile(log) & commands[index].label & " (exit " & $code & ")"
      if i > 0 and (next == commands.len or running.len == jobs):
        sleep 10
  finally:
    for (_, _, child) in running:
      discard child.waitForExit()
      child.close()
  result = failures.filterIt(it.len > 0)

proc checkExamples(all: seq[Example], scratch: string): seq[string] =
  runExamples(
    exampleCommands(all, scratch), scratch, exampleJobs(getEnv("NIM_TEST_JOBS"))
  )

if paramCount() > 0 and paramStr(1) == "--capture-example":
  quit captureExample()

const NimPage = (name: "README.md", text: "```nim\ndiscard\n```")

block example_rules:
  const
    Guide = "docs/guide/reading.md"
    SavingGuide = "docs/guide/write-a-table.md"
    OtherWritingGuide = "docs/guide/write-shapes.md"
  let read = "discard read_file (\"report.pdf\")"
  let write = "\"report.pdf\".writeFile(bytes)"
  let openFile = "let f = system.open(path, fmRead)"
  let openWrite = "let f = system.open(path, fmWrite)"
  let stream = "let f = newFileStream path"
  let input = [
    (Guide, read, FileProblem),
    (Guide, write, FileProblem),
    (Guide, openFile, FileProblem),
    (Guide, stream, FileProblem),
    (NimPage.name, write, ""),
    (SavingGuide, write, ""),
    ("docs/guide/write-a-report.md", write, ""),
    (OtherWritingGuide, write, FileProblem),
    (NimPage.name, read, FileProblem),
    (SavingGuide, openFile, FileProblem),
    (SavingGuide, "let f = open(path)", FileProblem),
    (SavingGuide, openWrite, ""),
    (NimPage.name, openWrite, ""),
    (OtherWritingGuide, openWrite, FileProblem),
    (SavingGuide, stream, FileProblem),
    (Guide, "discard openPdf(bytes)", ""),
  ]
  var mismatches: seq[string]
  for (page, line, problem) in input:
    for opening in ["```nim", "```nim fragment", "```text"]:
      var problems: seq[string]
      discard scan([NimPage, (page, [opening, line, "```"].join("\n"))], problems)
      let expected =
        if opening == "```nim" and problem.len > 0:
          @[page & ":2: " & problem]
        else:
          @[]
      if problems != expected:
        mismatches.add page & " " & opening & " " & line & "\n  expected: " & $expected &
          "\n  got: " & $problems
  for (line, problem) in [
    ("   \tdiscard", IndentProblem),
    (" \t  discard", IndentProblem),
    (
      "    continued prose",
      "put indented code in a fenced block and indent prose by at most three spaces",
    ),
    ("   continued prose", ""),
  ]:
    var problems: seq[string]
    discard scan([NimPage, ("docs/indent.md", "- prose\n" & line)], problems)
    let expected =
      if problem.len > 0:
        @["docs/indent.md:2: " & problem]
      else:
        @[]
    if problems != expected:
      mismatches.add line.escape & "\n  expected: " & $expected & "\n  got: " & $problems
  doAssert mismatches.len == 0, "example rules:\n" & mismatches.join("\n")

block allowed_fences:
  let text = [
    "```nim", "block:", "    discard", "```", "```sh", "exit 1", "```", "```text",
    "\tprose", "```", "```nim fragment", "discard unknown", "```",
  ].join("\n")
  for lineEnd in ["\n", "\r\n"]:
    var problems: seq[string]
    let all = scan([("docs/examples.md", text.replace("\n", lineEnd))], problems)
    doAssert problems.len == 0, "valid fences were reported:\n" & problems.join("\n")
    doAssert all ==
      @[
        Example(page: "docs/examples.md", line: 1, code: "block:\n    discard\n"),
        Example(
          page: "docs/examples.md", line: 11, fragment: true, code: "discard unknown\n"
        ),
      ], "Nim example contents, lines or fragment flags differ"

block refused_fences:
  for line in [
    "  ```nim", "    ```nim", "\t```nim", "> ```nim", "- ```nim", "1. ```nim", "```Nim",
    "``` nim", "```nim ", "```{.nim}", "~~~nim", "````nim", "```python", "```",
    "Here is ```nim in prose.", "<!-- ```nim -->",
  ]:
    var problems: seq[string]
    discard scan([NimPage, ("docs/bad.md", "\n" & line)], problems)
    doAssert problems == @["docs/bad.md:2: " & FenceProblem],
      "nonstandard fence was not diagnosed: " & line.escape & "\n" & problems.join("\n")

block refused_inside_block:
  var problems: seq[string]
  let text = ["```text", "```nim", "~~~", "  ```", "``` ", "```"].join("\n")
  discard scan([NimPage, ("docs/code.md", text)], problems)
  var expected: seq[string]
  for number in 2 .. 5:
    expected.add "docs/code.md:" & $number & ": " & FenceProblem &
      " (block open since line 1)"
  doAssert problems == expected,
    "bad line inside block was not diagnosed:\n" & problems.join("\n")

block refused_file_read:
  let read = "var r = openPdf(readFile(\"report.pdf\"))"
  for line in [
    read, "discard readFile \"report.pdf\"", "discard \"report.pdf\".readFile"
  ]:
    var problems: seq[string]
    let text = ["```nim", "discard", line, "```"].join("\n")
    discard scan([("docs/read.md", text)], problems)
    doAssert problems == @["docs/read.md:3: " & FileProblem],
      "file read was not diagnosed: " & line & "\n" & problems.join("\n")
  # The line may be shown, in a block that does not run.
  for opening in ["```nim fragment", "```text"]:
    var problems: seq[string]
    discard
      scan([NimPage, ("docs/read.md", [opening, read, "```"].join("\n"))], problems)
    doAssert problems.len == 0, opening & " was refused:\n" & problems.join("\n")

block list_fence:
  var problems: seq[string]
  let text =
    ["- ```sh", "  echo ok", "  ```", "", "```nim", "discard missing", "```"].join("\n")
  let all = scan([("docs/list.md", text)], problems)
  doAssert problems ==
    @["docs/list.md:1: " & FenceProblem, "docs/list.md:3: " & FenceProblem],
    "list fence or closer was not diagnosed:\n" & problems.join("\n")
  let scratch = createTempDir("nimPDFio-list-", "")
  defer:
    removeDir(scratch)
  let failures = checkExamples(all, scratch)
  doAssert failures.len == 1, "broken Nim example after the list was skipped"
  doAssert "undeclared identifier" in failures[0] and
    "docs/list.md:5 (exit " in failures[0], failures[0]

block unfenced_code:
  var problems: seq[string]
  discard
    scan([NimPage, ("docs/indent.md", "  prose\n    discard\n\tdiscard")], problems)
  doAssert problems ==
    @["docs/indent.md:2: " & IndentProblem, "docs/indent.md:3: " & IndentProblem],
    "unfenced code was not diagnosed:\n" & problems.join("\n")

block unclosed_block:
  var problems: seq[string]
  let all = scan([("docs/open.md", "\n```nim\ndiscard missing"), NimPage], problems)
  doAssert problems == @["docs/open.md:2: block is still open at the end of the page"],
    "unclosed block was not diagnosed:\n" & problems.join("\n")
  doAssert all == @[Example(page: "README.md", line: 1, code: "discard\n")],
    "an unclosed block was collected or swallowed the next page"

block no_examples:
  for text in ["", "\r", " \v\f", "```text\nplain text\n```"]:
    var problems: seq[string]
    doAssert scan([("docs/empty.md", text)], problems).len == 0
    doAssert problems == @["0 documentation examples checked"],
      "empty guide was accepted"

block compiler_line:
  let scratch = createTempDir("nimPDFio-line-", "")
  defer:
    removeDir(scratch)
  # A fragment is compiled too: one that is only parsed exits with 0 here.
  for fragment in [false, true]:
    let example =
      Example(page: "page.md", line: 12, code: "discard nosuch()\n", fragment: fragment)
    let failures = checkExamples(@[example], scratch / $fragment)
    doAssert failures.len == 1 and "example.nim(13," in failures[0],
      "compiler line was not the page line, fragment " & $fragment & ":\n" &
        failures.join("\n")

block fragment_compiled_not_run:
  let scratch = createTempDir("nimPDFio-fragment-", "")
  defer:
    removeDir(scratch)
  # `nim check` accepts the first program. The second fails only when it is run.
  let failures = checkExamples(
    @[
      Example(
        page: "copy.md",
        line: 1,
        fragment: true,
        code: "var s = \"a\"\necho ensureMove(s)\n",
      ),
      Example(page: "run.md", line: 1, fragment: true, code: "quit 1\n"),
    ],
    scratch,
  )
  doAssert failures.len == 1 and "cannot move 's'" in failures[0] and
    "copy.md:1 (exit " in failures[0], "fragments: " & failures.join("\n")

block os_modules:
  for name in ["os", "dirs", "files", "paths"]:
    doAssert importsOs("import std/[options,\n  " & name & "]\n"), "missed " & name
  doAssert not importsOs("import tempfiles\nlet logos = 0\n"), "matched part of a name"

block job_count:
  doAssert exampleJobs("4") == 4 and exampleJobs("8") == 8 and exampleJobs("16") == 8
  doAssert exampleJobs("") == 4 and exampleJobs("many") == 4
  doAssert exampleJobs("0") == 1 and exampleJobs("-2") == 1

type ShortReads = ref object of Stream
  inner: Stream

proc shortRead(stream: Stream, buffer: var string, slice: Slice[int]): int =
  ShortReads(stream).inner.readDataStr(buffer, slice.a .. min(slice.b, slice.a + 2))

block child_output:
  let text = "a short read is no end of the output\n"
  let stream = ShortReads(readDataStrImpl: shortRead, inner: newStringStream(text))
  doAssert stream.readToEnd() == text, "child output was cut off after a short read"

block example_queue:
  let scratch = createTempDir("nimPDFio-queue-", "")
  defer:
    removeDir(scratch)
  let waitsForLast = """
import std/[os, times]
let deadline = epochTime() + 120
while not fileExists("../released") and epochTime() < deadline:
  sleep 10
doAssert fileExists("../released"), "last example was held in the queue"
quit "first example failed"
"""
  let examples = @[
    Example(page: "first.md", line: 2, code: waitsForLast),
    Example(page: "second.md", line: 4, code: "discard missingFromExample\n"),
    Example(page: "third.md", line: 1, code: "discard\n"),
    Example(page: "fourth.md", line: 1, code: "discard\n"),
    Example(page: "fifth.md", line: 1, code: "writeFile(\"../released\", \"\")\n"),
  ]
  let failures = runExamples(exampleCommands(examples, scratch), scratch, 2)
  doAssert failures.len == 2, failures.join("\n")
  doAssert "first example failed" in failures[0] and "first.md:2 (exit " in failures[0],
    "first example did not finish before reporting:\n" & failures.join("\n")
  doAssert "undeclared identifier" in failures[1] and "second.md:4 (exit " in failures[
    1
  ], "second example was not reported in page order:\n" & failures.join("\n")

block windows_check:
  # The guide's program before the fix: `walkFiles` may raise OSError on Windows, and
  # `ask` may raise PdfError alone. Linux compiles it, so only the Windows check refuses it.
  when not defined(windows):
    let oldProgram = [
      "import std/[options,", "  os]", "import nimPDFio",
      "import nimPDFio/draw/[interpret, list]",
      "proc fontsIn(folder: string): StandIns =", "  result = StandIns()",
      "  result.ask = proc(wish: FontWish): Option[StandIn] =",
      "    result = none(StandIn)", "    for path in walkFiles(folder / \"*.ttf\"):",
      "      if path.splitFile.name == wish.name:", "        try:",
      "          result = some(initStandIn(readFile(path), wish.styles))",
      "        except IOError, PdfError:",
      "          echo \"cannot use \", path, \": \", getCurrentExceptionMsg()",
    ].join("\n")
    let scratch = createTempDir("nimPDFio-windows-", "")
    defer:
      removeDir(scratch)
    let failures = checkExamples(
      @[Example(page: "old.md", line: 1, fragment: true, code: oldProgram)], scratch
    )
    doAssert failures.len == 1 and "old.md:1 --os:windows check (exit " in failures[0],
      "the Windows check did not refuse the old program:\n" & failures.join("\n")

block documentation:
  let started = epochTime()
  var pages: seq[string]
  for path in walkDirRec(Root / "docs"):
    if path.endsWith(".md"):
      pages.add path.relativePath(Root / "docs").replace(DirSep, '/')
  pages.sort()
  var sources = @[(name: "README.md", text: readFile(Root / "README.md"))]
  for page in pages:
    let name = "docs/" & page
    sources.add (name, readFile(Root / name))
  var problems: seq[string]
  let all = scan(sources, problems)
  doAssert problems.len == 0, problems.join("\n")
  doAssert all.anyIt(it.page == "README.md" and not it.fragment),
    "README.md has no runnable Nim example"

  let scratch = createTempDir("nimPDFio-guide-", "")
  defer:
    removeDir(scratch)
  let failures = checkExamples(all, scratch)
  doAssert failures.len == 0, failures.join("\n")
  echo all.len,
    " documentation examples checked in ",
    formatFloat(epochTime() - started, ffDecimal, 2),
    "s"
