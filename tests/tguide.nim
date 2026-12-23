## Misspelling a proc in the README or adding a broken example under docs/ fails this test.
## A nonzero exit, a fragment syntax error, and missing or stale index entries also fail it.
## An indented, quoted or capitalised nim fence was skipped and the run still passed.
## A documentation set with no example passed. Without the leading blank lines, the
## compiler named a line in the temporary file instead of the page's line.

import
  std/[
    algorithm, assertions, os, osproc, parseutils, sequtils, streams, strutils,
    tempfiles, times,
  ]

const Root = currentSourcePath().parentDir.parentDir

type
  Fence = object
    marker: string
    info: seq[string]
    indent: int

  Example = object
    page, code: string
    line: int
    fragment: bool

proc mentionsNimFence(line: string): bool =
  var i = 0
  while i < line.len:
    if line[i] in {'`', '~'}:
      let mark = line[i]
      var j = i + 1
      while j < line.len and line[j] == mark:
        inc j
      if j - i >= 3:
        var k = j
        while k < line.len and line[k] in {' ', '\t'}:
          inc k
        if k + 3 <= line.len and line[k ..< k + 3].toLowerAscii == "nim":
          if k + 3 == line.len or not line[k + 3].isAlphaNumeric:
            return true
      i = j
    else:
      inc i

proc fenceAt(line: string): Fence =
  let start = line.skipWhile({' '})
  if start < 4 and start < line.len and line[start] in {'`', '~'}:
    var stop = start
    while stop < line.len and line[stop] == line[start]:
      inc stop
    if stop - start >= 3:
      result = Fence(
        marker: line[start ..< stop],
        info: line.substr(stop).splitWhitespace(),
        indent: start,
      )

iterator examples(page: string): Example =
  var
    opened: Fence
    example: Example
    number = 0
  for line in lines(Root / page):
    inc number
    let fence = fenceAt(line)
    if opened.marker.len == 0:
      opened = fence
      if fence.info.len > 0 and fence.info[0] == "nim":
        example = Example(
          page: page, line: number, fragment: fence.info == @["nim", "fragment"]
        )
    elif fence.marker.startsWith(opened.marker) and fence.info.len == 0:
      if example.line > 0:
        yield example
        reset(example)
      reset(opened)
    elif example.line > 0:
      var start = 0
      while start < min(opened.indent, line.len) and line[start] == ' ':
        inc start
      example.code.add line.substr(start) & "\n"
  if example.line > 0:
    yield example

proc linesOf(page: string): seq[string] =
  for line in lines(Root / page):
    result.add line

proc skippedNimFences(pageLines: openArray[string]): seq[int] =
  var opened: Fence
  var number = 0
  for line in pageLines:
    inc number
    let fence = fenceAt(line)
    if opened.marker.len == 0:
      let taken = fence.marker.len > 0 and fence.info.len > 0 and fence.info[0] == "nim"
      if fence.marker.len > 0:
        opened = fence
      if mentionsNimFence(line) and not taken:
        result.add number
    elif fence.marker.startsWith(opened.marker) and fence.info.len == 0:
      reset(opened)

proc emptyGuideProblem(count: int): string =
  result = ""
  if count == 0:
    result = "0 documentation examples checked"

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
  var args = @[
    "--hints:off",
    "--warnings:off",
    "--path:" & Root / "src",
    "--nimcache:" & dir / "cache",
    "--outdir:" & dir,
    "--parallelBuild:1",
  ]
  if example.fragment:
    let check = dir / "check.nim"
    writeFile(
      check,
      "import std/macros\nstatic: discard parseStmt(staticRead(\"example.nim\"))\n",
    )
    args = @["check"] & args & @[check]
  else:
    args = @["c", "-r"] & args & @[source]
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

block skipped_fences:
  var problems: seq[string]
  if skippedNimFences(["    ```nim", "discard broken", "    ```"]) != @[1]:
    problems.add "indented nim fence was skipped"
  if skippedNimFences(["> ```nim", "discard broken", "> ```"]) != @[1]:
    problems.add "quoted nim fence was skipped"
  if skippedNimFences(["```Nim", "discard broken", "```"]) != @[1]:
    problems.add "capitalised nim fence was skipped"
  if skippedNimFences(["        ```NIM", "discard broken", "        ```"]) != @[1]:
    problems.add "deeply indented NIM fence was skipped"
  if skippedNimFences(["> > ```nim", "discard broken", "> > ```"]) != @[1]:
    problems.add "nested quote nim fence was skipped"
  if skippedNimFences(["```nim", "echo 1", "```"]).len != 0:
    problems.add "a taken nim fence was reported"
  if skippedNimFences(["``` nim", "echo 1", "```"]).len != 0:
    problems.add "a spaced nim fence was reported"
  doAssert problems.len == 0, problems.join("\n")

block no_examples:
  doAssert emptyGuideProblem(0) == "0 documentation examples checked",
    "empty guide was accepted"

block compiler_line:
  let scratch = createTempDir("nimPDFio-line-", "")
  defer:
    removeDir(scratch)
  let example = Example(page: "page.md", line: 12, code: "discard nosuch()\n")
  let child = startExample(example, scratch)
  defer:
    child.close()
  let output = child.outputStream.readAll()
  let code = child.waitForExit()
  doAssert code != 0 and "example.nim(13," in output,
    "compiler line was not the page line:\n" & output

block documentation:
  let started = epochTime()
  var pages: seq[string]
  for path in walkDirRec(Root / "docs"):
    if path.endsWith(".md"):
      pages.add path.relativePath(Root / "docs").replace(DirSep, '/')
  pages.sort()
  var all: seq[Example]
  for example in examples("README.md"):
    all.add example
  for page in pages:
    for example in examples("docs/" & page):
      all.add example

  var skipped: seq[string]
  for n in skippedNimFences(linesOf("README.md")):
    skipped.add "README.md:" & $n & " unopened nim fence"
  for page in pages:
    let path = "docs/" & page
    for n in skippedNimFences(linesOf(path)):
      skipped.add path & ":" & $n & " unopened nim fence"
  doAssert skipped.len == 0, skipped.join("\n")
  let empty = emptyGuideProblem(all.len)
  doAssert empty.len == 0, empty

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
