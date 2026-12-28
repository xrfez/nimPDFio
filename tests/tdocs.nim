## Compares the module list of docs/architecture.md with src/ in both directions.
## The old list, which lacked inflate.nim and others, failed as "Missing from
## docs/architecture.md". A line for a src/obsolete.nim that does not exist failed
## as "Missing from src". Only lines that open with a src/ path are the list: taking
## every backticked .nim name failed on tests/tguardimports.nim in a sentence.
## A path listed twice was accepted. Duplicating the lexer.nim line in
## docs/architecture.md failed as "Repeated in docs/architecture.md:
## src/nimPDFio/lexer.nim".
## The old install text failed bearsslInstall: README.md did not name
## nimPDFio/crypto/pubkey, and a public page still showed [signatures]. Dropping
## "no longer installed" from CHANGELOG.md fails the same way, as does a module
## doc that does not name the nim-bearssl line.
## docs/limits.md keeps what these four questions hold. Each failed as said here:
## - Every field of `PdfLimits` has a row in the table with the column "Field". Without the
##   row of maxForms: "Fields of PdfLimits without a row in docs/limits.md: maxForms". A name
##   in a sentence or in another table is not enough: the page still spoke of maxCachedBytes
##   when its row was gone.
## - Every exported error type under src/ is named in backticks. With `PdfEncodingError`,
##   which stdfonts.nim declares, taken out: "Error types that docs/limits.md does not name:
##   PdfEncodingError".
## - No other limit is named, in a table, a sentence or an example. With `maxClipDepth` in a
##   sentence: "No fields of PdfLimits, but named in docs/limits.md: maxClipDepth". A row for
##   it failed the same way, and so did `MaxClipDepth`.
## - What a column "The message names" quotes is a string literal in another test. With
##   `FooDecode` changed to `BarDecode`: "Messages in docs/limits.md that no test asserts:
##   BarDecode". A cell without backticks is reported whole. The line of dashes under the
##   headings is no row: written `| --- | --- | --- |` it failed as "Messages in
##   docs/limits.md that no test asserts: ---".
## Keeping `type ` in a standalone declaration's name made standaloneError fail as
## "standalone error declaration was missed".

import std/[algorithm, assertions, os, sequtils, sets, strutils]
import nimPDFio/limits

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

func isRule(cell: string): bool =
  ## Whether a cell belongs to the line of dashes under a table's headings.
  cell.len > 0 and cell.allCharsInSet({'-', ':'})

func columnCells(page, heading: string): seq[string] =
  ## The cells below `heading` in every table of the page that has such a column, without
  ## the line of dashes under the headings.
  result = @[]
  var inTable = false
  var column = -1
  for line in page.splitLines():
    if line.startsWith("|"):
      let cells = line.split('|').mapIt(it.strip)
      if not inTable:
        inTable = true
        column = cells.find(heading)
      elif column in 0 ..< cells.len and not cells[column].isRule:
        result.add cells[column]
    else:
      inTable = false

func rowNames(page: string): HashSet[string] =
  ## The names in backticks that open the cells of the column "Field".
  result = initHashSet[string]()
  for cell in page.columnCells("Field"):
    if cell.startsWith("`"):
      result.incl cell.split('`')[1]

func limitNames(page: string): HashSet[string] =
  ## The words of a page that are spelled like a limit, such as maxDepth or MaxPdfDepth.
  result = initHashSet[string]()
  for word in page.split(AllChars - IdentChars):
    if word.len > 3 and word[0] in {'m', 'M'} and word.continuesWith("ax", 1) and
        word[3] in UppercaseLetters:
      result.incl word

func quotedMessages(page: string): seq[string] =
  ## What stands in backticks in the columns headed "The message names". A cell that
  ## quotes nothing is given whole, so that no test can hold it.
  result = @[]
  for cell in page.columnCells("The message names"):
    let parts = cell.split('`')
    if parts.len < 3:
      result.add cell
    for i in countup(1, parts.high, 2):
      result.add parts[i]

func errorTypes(source: string): HashSet[string] =
  ## The exported types of a module whose names end in `Error`.
  result = initHashSet[string]()
  for line in source.splitLines():
    var declaration = line.strip
    declaration.removePrefix("type ")
    let name = declaration.split('*', maxsplit = 1)[0]
    if name.endsWith("Error") and declaration.startsWith(name & "* = object of "):
      result.incl name

block standaloneError:
  let errors = errorTypes(
    """
type
  PdfError* = object of CatchableError

type PdfExtraError* = object of PdfError
"""
  )
  doAssert errors == ["PdfError", "PdfExtraError"].toHashSet,
    "standalone error declaration was missed"

block limitsPage:
  let root = currentSourcePath().parentDir.parentDir
  let page = readFile(root / "docs" / "limits.md")
  var fields = initHashSet[string]()
  for name, _ in PdfLimits().fieldPairs:
    fields.incl name
  let missing = sorted(toSeq(fields - rowNames(page)))
  doAssert missing.len == 0,
    "Fields of PdfLimits without a row in docs/limits.md: " & missing.join(", ")
  let others = sorted(toSeq(limitNames(page) - fields))
  doAssert others.len == 0,
    "No fields of PdfLimits, but named in docs/limits.md: " & others.join(", ")

  var errors = initHashSet[string]()
  for path in walkDirRec(root / "src"):
    if path.endsWith(".nim"):
      errors.incl errorTypes(readFile(path))
  doAssert ["PdfError", "PdfLimitError", "PdfEncodingError"].toHashSet <= errors,
    "error types under src/ were not found"
  let unnamed = sorted(toSeq(errors).filterIt("`" & it & "`" notin page))
  doAssert unnamed.len == 0,
    "Error types that docs/limits.md does not name: " & unnamed.join(", ")

block limitsPageMessages:
  let tests = currentSourcePath().parentDir
  let quoted = quotedMessages(readFile(tests.parentDir / "docs" / "limits.md"))
  doAssert "encryption" in quoted and "wOFF" in quoted,
    "the tables of refusals were not found in docs/limits.md"
  var sources = ""
  for path in walkFiles(tests / "t*.nim"):
    if path.extractFilename != "tdocs.nim":
      sources.add readFile(path)
  let unasserted = quoted.filterIt(escape(it) notin sources)
  doAssert unasserted.len == 0,
    "Messages in docs/limits.md that no test asserts: " & unasserted.join(", ")

proc moduleDoc(text: string): string =
  for line in text.splitLines:
    if line.startsWith("##") or (result.len > 0 and line.len == 0):
      result.add line
      result.add '\n'
    elif result.len > 0:
      break

block bearsslInstall:
  let root = currentSourcePath().parentDir.parentDir
  const
    BearLine = "requires \"https://github.com/status-im/nim-bearssl >= 0.3.1\""
    Modules = ["nimPDFio/crypto/pubkey", "nimPDFio/crypto/chain"]
  let pages =
    [root / "README.md", root / "CHANGELOG.md", root / "docs" / "architecture.md"]
  for page in pages:
    let text = readFile(page)
    for module in Modules:
      doAssert module in text, page.extractFilename & " does not name " & module
    doAssert BearLine in text,
      page.extractFilename & " does not give the nim-bearssl line"
  let changelog = readFile(root / "CHANGELOG.md")
  doAssert "no longer installed" in changelog,
    "CHANGELOG.md does not say nim-bearssl is no longer installed"
  let readme = readFile(root / "README.md")
  doAssert ">= 0.2.0" in readme and ">= 0.3.0" in readme and "[signatures]" notin readme,
    "README.md does not say what holds before 0.3.0 and from 0.3.0 on"
  var shown: seq[string] = @[]
  for page in pages:
    if "[signatures]" in readFile(page):
      shown.add page.extractFilename
  for path in walkDirRec(root / "docs"):
    if path.endsWith(".md") and "[signatures]" in readFile(path):
      shown.add path.extractFilename
  doAssert shown.len == 0, "public pages still show [signatures]: " & shown.join(", ")
  for module in ["pubkey", "chain"]:
    let doc =
      moduleDoc(readFile(root / "src" / "nimPDFio" / "crypto" / (module & ".nim")))
    doAssert BearLine in doc, module & ".nim does not say which package to require"
