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
## An example that imports std/os is also checked with `nim check --os:windows`, which
## fails for a program that walkFiles on Windows could make raise OSError beyond its `try`.
## Removing that check fails windows_check.
## Without the leading blank lines, the compiler reports the temporary file's line.
## A fragment sent to `nim check` accepted `ensureMove` of a copied string. Running
## every fragment executed `quit 1`.

import
  std/[algorithm, assertions, os, osproc, sequtils, streams, strutils, tempfiles, times]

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

func libraryPaths(): seq[string] =
  @[
    "--path:" & Root / "src",
    "--path:" & Root / "deps" / "checksums" / "src",
    "--path:" & Root / "deps" / "nimdeflate" / "src",
    "--path:" & Root / "deps" / "nimjpegio" / "src",
    "--path:" & Root / "deps" / "checksums" / "src",
    "--path:" & Root / "deps" / "nimcrypto",
  ]

func importsOs(code: string): bool =
  # Also finds `os` in a list, as in `import std/[options, os]`.
  for line in code.splitLines():
    if line.startsWith("import ") or line.startsWith("from "):
      for token, isIdentifier in line.tokenize(IdentChars):
        if isIdentifier and token == "os":
          return true

proc startExample(example: Example, dir: string): Process =
  createDir(dir)
  let source = dir / "example.nim"
  # Leading blank lines make the compiler's line number the page's line.
  writeFile(source, "\n".repeat(example.line) & example.code)
  # Every example goes through the whole compiler: `nim check` stops before the pass
  # that refuses a copy, and accepts a program that `nim c` rejects.
  var args =
    @["c", "--hints:off", "--warnings:off"] & libraryPaths() &
    @["--nimcache:" & dir / "cache", "--outdir:" & dir, "--parallelBuild:1"]
  if not example.fragment:
    args.add "-r"
  args.add source
  result = startProcess(
    getCurrentCompilerExe(), workingDir = dir, args = args, options = {poStdErrToStdOut}
  )

proc startWindowsCheck(dir: string): Process =
  # On Windows `walkFiles` may raise OSError where Linux raises nothing, so a program that
  # compiles here can fail there. It checks the source that startExample wrote in dir.
  result = startProcess(
    getCurrentCompilerExe(),
    workingDir = dir,
    args =
      @["check", "--os:windows", "--hints:off", "--warnings:off"] & libraryPaths() &
      @["--nimcache:" & dir / "windows-cache", dir / "example.nim"],
    options = {poStdErrToStdOut},
  )

proc checkExamples(all: seq[Example], scratch: string): seq[string] =
  # Bound the number of compilers on a shared machine. Each owns its directory and cache.
  # An example that imports std/os is also checked for Windows, beside its compile.
  const Jobs = 4
  var first = 0
  while first < all.len:
    var children: seq[Process]
    var labels: seq[string]
    try:
      for i in first ..< min(first + Jobs, all.len):
        let dir = scratch / $i
        let place = all[i].page & ":" & $all[i].line
        children.add startExample(all[i], dir)
        labels.add place
        if all[i].code.importsOs and not defined(windows):
          children.add startWindowsCheck(dir)
          labels.add place & " --os:windows check"
    finally:
      for i, child in children:
        defer:
          child.close()
        let output = child.outputStream.readAll()
        let code = child.waitForExit()
        if code != 0:
          result.add output & labels[i] & " (exit " & $code & ")"
    first += Jobs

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
    let child = startExample(example, scratch / $fragment)
    defer:
      child.close()
    let output = child.outputStream.readAll()
    let code = child.waitForExit()
    doAssert code != 0 and "example.nim(13," in output,
      "compiler line was not the page line, fragment " & $fragment & ":\n" & output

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

block windows_check:
  # The guide's program before the fix: `walkFiles` may raise OSError on Windows, and
  # `ask` may raise PdfError alone. Linux compiles it, so only the Windows check refuses it.
  when not defined(windows):
    let oldProgram = [
      "import std/[options, os]", "import nimPDFio",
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
