## Misspelling a proc in the README or adding a broken example under docs/ fails this test.
## A nonzero exit, a fragment syntax error, and missing or stale index entries also fail it.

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
  writeFile(source, example.code)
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
