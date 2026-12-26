## Guard test for the 800-line limit on text files under src/. Removing the limit check
## makes the in-memory 801-line file pass the guard. Counting bytes of the bundled TTFs as
## text makes their binary newline bytes trip the limit.

import std/[algorithm, assertions, os, strutils]

const MaxLines = 800

proc sizeIssue(path, text: string): string =
  var count = 0
  for line in text.splitLines(keepEol = true):
    if line.len > 0:
      inc count
  if count > MaxLines:
    result = path & ": " & $count & " lines (limit " & $MaxLines & ")"

proc examples() =
  let atLimit = "line\r\n".repeat(MaxLines)
  block withinLimit:
    doAssert sizeIssue("src/empty.nim", "") == ""
    doAssert sizeIssue("src/at-limit.nim", atLimit) == ""
    doAssert sizeIssue("src/no-final-newline.nim", "\n".repeat(MaxLines - 1) & "last") ==
      ""
  block overLimit:
    doAssert sizeIssue("src/over-limit.nim", atLimit & "last") ==
      "src/over-limit.nim: 801 lines (limit 800)", "801-line file accepted"
    doAssert sizeIssue("src/blank-lines.nim", "\n".repeat(MaxLines + 1)) ==
      "src/blank-lines.nim: 801 lines (limit 800)"

proc main*() =
  ## Checks the size guard's fixtures and the text files under src.
  examples()
  let src = currentSourcePath().parentDir.parentDir / "src"
  var issues: seq[string]
  for path in walkDirRec(src, relative = true):
    if not path.endsWith(".ttf"):
      let issue = sizeIssue("src/" & path.replace(DirSep, '/'), readFile(src / path))
      if issue.len > 0:
        issues.add issue
  issues.sort()
  doAssert issues.len == 0, "\n" & issues.join("\n")

when isMainModule:
  main()
