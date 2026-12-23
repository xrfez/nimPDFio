## Compares the module list of docs/architecture.md with src/ in both directions.
## The old list, which lacked inflate.nim and others, failed as "Missing from
## docs/architecture.md". A line for a src/obsolete.nim that does not exist failed
## as "Missing from src". Only lines that open with a src/ path are the list: taking
## every backticked .nim name failed on tests/tguardimports.nim in a sentence.

import std/[algorithm, assertions, os, sequtils, sets, strutils]

block architectureModules:
  let root = currentSourcePath().parentDir.parentDir
  var modules, listed: HashSet[string]
  for path in walkDirRec(root / "src", relative = true):
    if path.endsWith(".nim"):
      modules.incl "src/" & path.replace(DirSep, '/')

  for line in lines(root / "docs" / "architecture.md"):
    if line.startsWith("- `src/"):
      listed.incl line.split('`')[1]

  let missing = sorted(toSeq(modules - listed))
  let stale = sorted(toSeq(listed - modules))
  doAssert modules == listed,
    "Missing from docs/architecture.md: " & missing.join(", ") & "\nMissing from src: " &
      stale.join(", ")
