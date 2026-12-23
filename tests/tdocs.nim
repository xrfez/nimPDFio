## Compares the module list of docs/architecture.md with src/ in both directions.
## The old list, which lacked inflate.nim and others, failed as "Missing from
## docs/architecture.md". A line for a src/obsolete.nim that does not exist failed
## as "Missing from src". Only lines that open with a src/ path are the list: taking
## every backticked .nim name failed on tests/tguardimports.nim in a sentence.
## A path listed twice was accepted. Duplicating the lexer.nim line in
## docs/architecture.md failed as "Repeated in docs/architecture.md:
## src/nimPDFio/lexer.nim".

import std/[algorithm, assertions, os, sequtils, sets, strutils]

proc addModuleLine(
    line: string, listed: var HashSet[string], repeated: var seq[string]
) =
  if line.startsWith("- `src/"):
    let path = line.split('`')[1]
    let again = listed.containsOrIncl(path)
    if again:
      repeated.add path

block architectureModules:
  let root = currentSourcePath().parentDir.parentDir
  var modules: HashSet[string]
  for path in walkDirRec(root / "src", relative = true):
    if path.endsWith(".nim"):
      modules.incl "src/" & path.replace(DirSep, '/')

  var listed = initHashSet[string]()
  var repeated: seq[string] = @[]
  for line in lines(root / "docs" / "architecture.md"):
    addModuleLine(line, listed, repeated)
  doAssert repeated.len == 0, "Repeated in docs/architecture.md: " & repeated.join(", ")

  let missing = sorted(toSeq(modules - listed))
  let stale = sorted(toSeq(listed - modules))
  doAssert modules == listed,
    "Missing from docs/architecture.md: " & missing.join(", ") & "\nMissing from src: " &
      stale.join(", ")

block pathListedTwice:
  var listed = initHashSet[string]()
  var repeated: seq[string] = @[]
  let line = "- `src/nimPDFio/lexer.nim` reads tokens."
  addModuleLine(line, listed, repeated)
  addModuleLine(line, listed, repeated)
  doAssert repeated == @["src/nimPDFio/lexer.nim"],
    "a path listed twice was not reported"
