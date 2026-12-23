## Guard test: every Nim file is formatted as `nim fmt` leaves it
## (nimpretty --indent:2 --maxLineLen:100). Fix a failure with `nim fmt`.

import std/[os, osproc, strutils]

proc main*() =
  let root = currentSourcePath().parentDir.parentDir
  let tmp = getTempDir() / "nimPDFio-tformat-" & $getCurrentProcessId()
  var bad: seq[string]
  for dir in ["src", "tests", "tools"]:
    for f in walkDirRec(root / dir):
      if not f.endsWith(".nim"):
        continue
      let rel = f.relativePath(root)
      let outFile = tmp / rel
      createDir(outFile.parentDir)
      let (output, code) = execCmdEx("nimpretty --indent:2 --maxLineLen:100 --out:" &
        quoteShell(outFile) & " " & quoteShell(f))
      doAssert code == 0, "nimpretty failed on " & rel & ":\n" & output
      if readFile(outFile) != readFile(f):
        bad.add rel
  removeDir(tmp)
  doAssert bad.len == 0, "not formatted (run `nim fmt`): " & bad.join(", ")

when isMainModule:
  main()
