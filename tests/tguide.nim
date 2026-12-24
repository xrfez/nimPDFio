## Misspelling a proc in the README or adding a broken example under docs/ fails this test.
## A nonzero exit, a fragment that does not compile, and missing or stale index entries
## also fail it.
## Nonstandard fence lines, unfenced indented code, unclosed blocks, and a guide with no Nim
## example fail. Treating an indented list closer as an opener skipped the next Nim block.
## A block that runs and reads a file fails: beside a reader's own files, an example that
## wrote its input before reading it replaced their report.pdf. Without the refusal in
## `scan`, or with fragments refused as well, refused_file_read fails.
## A `nim fragment` block is a whole program that is compiled and never run, so it may
## name a file of the reader's. Full Nim blocks are compiled and run.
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

const ReadProblem =
  "an example that runs reads no file: it makes its bytes in memory, and the line that " &
  "reads a file stands in a ```nim fragment block"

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
      elif opened == 0 and (line.startsWith("    ") or line.startsWith('\t')):
        problems.add name & ":" & $number & ": indented code must be in a fenced block"
      elif example.line != 0:
        # Without the parenthesis, as `readFile "x"` and `"x".readFile` read one too.
        if not example.fragment and "readFile" in line:
          problems.add name & ":" & $number & ": " & ReadProblem
        example.code.add line & "\n"
    if opened != 0:
      problems.add name & ":" & $opened & ": block is still open at the end of the page"
  if result.len == 0:
    problems.add "0 documentation examples checked"

proc checkIndex(pages: seq[string]) =
  var unlisted = pages.filterIt(it != "index.md")
  var problems: seq[string]
  for line in lines(Root / "docs" / "index.md"):
    let link = line.find("](")
    if line.startsWith("- [") and link >= 0 and line.endsWith(")"):
      let path = line[link + 2 ..< line.high]
      let pos = unlisted.find(path)
      if pos >= 0:
        unlisted.delete(pos)
      else:
        problems.add "unexpected or repeated entry: " & path
  for path in unlisted:
    problems.add "unlisted page: " & path
  doAssert problems.len == 0, "docs/index.md\n" & problems.join("\n")

proc startExample(example: Example, dir: string): Process =
  createDir(dir)
  let source = dir / "example.nim"
  # Leading blank lines make the compiler's line number the page's line.
  writeFile(source, "\n".repeat(example.line) & example.code)
  # Every example goes through the whole compiler: `nim check` stops before the pass
  # that refuses a copy, and accepts a program that `nim c` rejects.
  var args = @[
    "c",
    "--hints:off",
    "--warnings:off",
    "--path:" & Root / "src",
    "--path:" & Root / "deps" / "nimdeflate" / "src",
    "--path:" & Root / "deps" / "nimjpegio" / "src",
    "--nimcache:" & dir / "cache",
    "--outdir:" & dir,
    "--parallelBuild:1",
  ]
  if not example.fragment:
    args.add "-r"
  args.add source
  result = startProcess(
    getCurrentCompilerExe(), workingDir = dir, args = args, options = {poStdErrToStdOut}
  )

proc checkExamples(all: seq[Example], scratch: string): seq[string] =
  # Bound the number of compilers on a shared machine. Each owns its directory and cache.
  const Jobs = 4
  var first = 0
  while first < all.len:
    var children: seq[Process]
    try:
      for i in first ..< min(first + Jobs, all.len):
        children.add startExample(all[i], scratch / $i)
    finally:
      for i, child in children:
        defer:
          child.close()
        let output = child.outputStream.readAll()
        let code = child.waitForExit()
        if code != 0:
          let example = all[first + i]
          result.add output & example.page & ":" & $example.line & " (exit " & $code &
            ")"
    first += Jobs

const NimPage = (name: "README.md", text: "```nim\ndiscard\n```")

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
    doAssert problems == @["docs/read.md:3: " & ReadProblem],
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
    @[
      "docs/indent.md:2: indented code must be in a fenced block",
      "docs/indent.md:3: indented code must be in a fenced block",
    ], "unfenced code was not diagnosed:\n" & problems.join("\n")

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

  let scratch = createTempDir("nimPDFio-guide-", "")
  defer:
    removeDir(scratch)
  let failures = checkExamples(all, scratch)
  doAssert failures.len == 0, failures.join("\n")
  checkIndex(pages)
  echo all.len,
    " documentation examples checked in ",
    formatFloat(epochTime() - started, ffDecimal, 2),
    "s"
