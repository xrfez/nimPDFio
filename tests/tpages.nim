## A link to a missing file or heading, an unlinked page and stale API text fail this test.
## The old scanner accepted an absent heading and read a title or sample code as a filename.
## Stripping every pragma and copying effects and singly exported names as-is broke the API fixture.
## Guide examples are checked independently in tguide.nim.
## The API text keeps every module of a root import that nph breaks after the folder's slash:
## a blank after the slash dropped doc/pages and doc/bookmarks from docs/api.md unnoticed.
## A root that re-exports a module with no file under src/ fails with that module named.
## Removing the package version, the 0.1.0 heading or the changelog link each fails this
## test.
## Restoring the longer README failed the 150-line limit.
## Taking the SECURITY.md line out of docs/index.md failed with "SECURITY.md cannot be
## reached".
## An entry of docs/api.md without a text of its own fails. `nim jsondoc` drops the comment
## of a routine that returns `var` or `lent` and ends in a bare expression. With `r.doc` in
## place of `result = r.doc` in write/report.nim: "Entries of
## docs/api.md without text: document".

import std/[assertions, os, sets, sequtils, strscans, strutils, tempfiles, uri]
from std/unicode import Rune, `$`, `==`, isAlpha, runes, size, toLower
import ../tools/apidoc

const ReadmeLines = 150

iterator proseLines(page: string): string =
  var fenced = false
  for line in lines(page):
    if line.startsWith("```"):
      fenced = not fenced
    elif not fenced:
      yield line

proc backtickEnd(line: string, start: int): int =
  result = start
  while result < line.len and line[result] == '`':
    inc result

proc linkDestination(line: string, start: int): tuple[target: string, next: int] =
  var first = start
  while first < line.len and line[first] in Whitespace:
    inc first
  var stop = first
  let bracketed = first < line.len and line[first] == '<'
  if bracketed:
    inc first
    stop = line.find('>', first)
    if stop < 0:
      return ("", start)
  else:
    var depth = 0
    while stop < line.len and line[stop] notin Whitespace:
      case line[stop]
      of '(':
        inc depth
      of ')':
        if depth == 0:
          break
        dec depth
      else:
        discard
      inc stop
  var close = stop + ord(bracketed)
  let endOfTarget = close
  while close < line.len and line[close] in Whitespace:
    inc close
  if close > endOfTarget and close < line.len and line[close] in {'"', '\'', '('}:
    let quote =
      if line[close] == '(':
        ')'
      else:
        line[close]
    close = line.find(quote, close + 1)
    if close < 0:
      return ("", start)
    inc close
    while close < line.len and line[close] in Whitespace:
      inc close
  result = ("", start)
  if close < line.len and line[close] == ')':
    result = (line.substr(first, stop - 1), close + 1)

proc links(page: string): seq[string] =
  ## Local inline link destinations, including fragments, outside code.
  for line in page.proseLines:
    var i = 0
    while i < line.len:
      if line[i] == '`':
        let after = line.backtickEnd(i)
        var close = line.find('`', after)
        let width = after - i
        i = after
        while close >= 0:
          let stop = line.backtickEnd(close)
          if stop - close == width:
            i = stop
            break
          close = line.find('`', stop)
      elif line.continuesWith("](", i):
        let (target, next) = line.linkDestination(i + 2)
        if target.len > 0 and ':' notin target and not target.startsWith("//"):
          result.add target
        i = next
      else:
        inc i

proc headings(page: string): HashSet[string] =
  ## GitHub-style anchors for the ATX headings used by the guides.
  for line in page.proseLines:
    let title = line.strip(trailing = false, chars = {'#'})
    let level = line.len - title.len
    if level in 1 .. 6 and title.startsWith(" "):
      let trimmed = title.strip
      let bare = trimmed.strip(trailing = true, leading = false, chars = {'#'})
      let text = if bare.endsWith(" "): bare.strip else: trimmed
      var name = ""
      for letter in text.runes:
        if letter == Rune(' '):
          name.add '-'
        elif letter.isAlpha or letter.size > 1 or char(letter) in Digits + {'-', '_'}:
          name.add $letter.toLower
      var anchor = name
      var suffix = 0
      while anchor in result:
        inc suffix
        anchor = name & "-" & $suffix
      result.incl anchor

proc linkTarget(page, link: string): string =
  let path = link.split('#', maxsplit = 1)[0]
  result =
    if path.len == 0:
      page
    else:
      normalizedPath(page.parentDir / decodeUrl(path, false))

proc linkProblem(page, link: string): string =
  let target = page.linkTarget(link)
  let fragment = link.find('#')
  if not (fileExists(target) or dirExists(target)):
    result = "which is not there"
  elif fragment >= 0 and fragment + 1 < link.len and target.endsWith(".md"):
    if decodeUrl(link.substr(fragment + 1), false) notin target.headings:
      result = "a heading that is not there"

func entriesWithoutText(api: string): seq[string] =
  ## The entries that have a signature and perhaps the line on errors, but no doc comment.
  result = @[]
  var
    entry = ""
    fenced = false
  for line in api.splitLines & "#":
    if line.startsWith("```"):
      fenced = not fenced
    elif not fenced and line.startsWith("#"):
      if entry.len > 0:
        result.add entry
      entry =
        if line.startsWith("### "):
          line.split('`')[1]
        else:
          ""
    elif not fenced and line.len > 0 and not line.startsWith("Raises: ") and
        line != "Raises nothing.":
      entry = ""

block entriesOfTheApi:
  const Signature = "\n\n```text\nproc # x\n```\n"
  let api =
    "# API\n\nEverything.\n\n## a\n\n### `bare`" & Signature &
    "\nRaises: ValueError.\n\n### `told`" & Signature &
    "\nRaises `ValueError` for none.\n\nRaises: ValueError.\n\n### `quiet`" & Signature &
    "\nRaises nothing.\n\n## b\n\n### `last`" & Signature
  doAssert api.entriesWithoutText == @["bare", "quiet", "last"],
    "entries without text: " & $api.entriesWithoutText

block inlineLinks:
  let scratch = createTempDir("nimPDFio-link-fixture-", "")
  defer:
    removeDir(scratch)
  let page = scratch / "page.md"
  let other = scratch / "other page.md"
  writeFile(
    page,
    """
# A heading with `code`!
# A heading with `code`!
[here](#a-heading-with-code) [again](#a-heading-with-code-1)
[there](<other page.md#caf%C3%A9> "A title (with parentheses)")
[there again](other%20page.md#caf%C3%A9 'A title')
`[missing](absent.md)`
``shown: `[missing](absent.md)``
```text
# A heading in a fence
[missing](absent.md)
```
[absent](#a-heading-in-a-fence)
[external](https://example.com/page#some-heading)
""",
  )
  writeFile(other, "# Café ##\n")
  let links = page.links
  doAssert "other page.md#caf%C3%A9" in links and "other%20page.md#caf%C3%A9" in links,
    "the link scanner should read destinations with titles"
  doAssert "absent.md" notin links, "the link scanner should skip sample code"
  doAssert links ==
    @[
      "#a-heading-with-code", "#a-heading-with-code-1", "other page.md#caf%C3%A9",
      "other%20page.md#caf%C3%A9", "#a-heading-in-a-fence",
    ], "the link scanner should keep local destinations"
  for link in links[0 ..^ 2]:
    doAssert page.linkProblem(link).len == 0, "should resolve " & link
  doAssert page.linkProblem(links[^1]) == "a heading that is not there",
    "the link checker should reject a missing heading"

when not defined(windows): # the compiler words some effects by platform
  block apiSignature:
    let scratch = createTempDir("nimPDFio-api-fixture-", "")
    defer:
      removeDir(scratch)
    let src = scratch / "src"
    createDir(src)
    writeFile(
      src / "nimPDFio.nim",
      """
import owner, relay
import masked except chosen
from decoy import unrelated
export owner except chosen
export chosen, forwarded
""",
    )
    writeFile(
      src / "owner.nim",
      """
const chosen* = 1
proc blocked*() {.error: "Use current instead".}
proc old*() {.deprecated: "Use current instead, please. See {.error.}".} = discard
proc ordered*() {.raises: [ValueError, IOError].} = discard
proc unique*() {.raises: [ValueError, ValueError].} = discard
""",
    )
    writeFile(
      src / "decoy.nim",
      """
const
  chosen* = 2
  unrelated* = 3
""",
    )
    writeFile(src / "masked.nim", "const chosen* = 4\n")
    writeFile(src / "relay.nim", "import upstream\nexport forwarded\n")
    writeFile(src / "upstream.nim", "const forwarded* = 5\n")
    let api = apiText(scratch)
    var failures: seq[string]
    if "proc blocked(" in api:
      failures.add "the API lists an error pragma declaration"
    let oldSignature =
      """proc old() {.deprecated: "Use current instead, please. See {.error.}".}"""
    if "\n" & oldSignature & "\n" notin api:
      failures.add "the API drops the deprecated pragma"
    if "Raises: IOError, ValueError." notin api:
      failures.add "the API should sort the errors"
    if "Raises: ValueError." notin api:
      failures.add "the API should list each error once"
    if "chosen = 1" notin api or "chosen = 2" in api or "chosen = 4" in api:
      failures.add "the API should list the singly exported name from its own module"
    if "## upstream" notin api or "forwarded = 5" notin api:
      failures.add "the API should follow a singly exported name through a re-export"
    doAssert failures.len == 0, failures.join("\n")

proc apiOfRoot(rootText: string): string =
  ## The API text of a project whose root is `rootText`, next to doc/pages and doc/bookmarks.
  let scratch = createTempDir("nimPDFio-api-root-", "")
  defer:
    removeDir(scratch)
  createDir(scratch / "src" / "nimPDFio" / "doc")
  writeFile(scratch / "src" / "nimPDFio.nim", rootText)
  writeFile(
    scratch / "src" / "nimPDFio" / "doc" / "pages.nim",
    "## Pages.\n\nproc pageShown*(a: int): int =\n  ## Shows a page.\n  a\n",
  )
  writeFile(
    scratch / "src" / "nimPDFio" / "doc" / "bookmarks.nim",
    "## Bookmarks.\n\nproc markShown*(a: int): int =\n  ## Marks a page.\n  a\n",
  )
  result = apiText(scratch)

block importForms:
  # Each way nph breaks the root's import of doc/ keeps both modules in the API text.
  const Forms = [
    "import nimPDFio/doc/[pages, bookmarks]\n",
    "import\n  nimPDFio/doc/[pages, bookmarks]\n",
    "import nimPDFio/doc/[\n  pages,\n  bookmarks,\n]\n",
    "import\n  nimPDFio/doc/\n    [pages, bookmarks]\n",
    "import\n  nimPDFio/doc/\n    pages\nimport nimPDFio/doc/bookmarks\n",
    "from\n  nimPDFio/doc/\n    pages import pageShown\nimport nimPDFio/doc/bookmarks\n",
  ]
  for form in Forms:
    let api = apiOfRoot(form & "export pages, bookmarks\n")
    doAssert "`pageShown`" in api, "the API loses doc/pages in the form:\n" & form
    doAssert "`markShown`" in api, "the API loses doc/bookmarks in the form:\n" & form

block exportedWithoutFile:
  # The root re-exports std/strutils, which has no file under src/: the tool stops and names it.
  var message = ""
  try:
    discard apiOfRoot(
      "import std/strutils\nimport nimPDFio/doc/[pages, bookmarks]\n" &
        "export strutils, pages, bookmarks\n"
    )
  except AssertionDefect as error:
    message = error.msg
  doAssert "std/strutils" in message,
    "the API should name the module that has no file, got: " & message

block changelogVersion:
  let root = currentSourcePath().parentDir.parentDir
  var version = ""
  for line in lines(root / "nimPDFio.nimble"):
    if line.scanf("version$s=$s\"$+\"", version):
      break
  doAssert version.len > 0, "nimPDFio.nimble has no package version"

  var unreleased = false
  var listed = false
  for line in proseLines(root / "CHANGELOG.md"):
    if line.startsWith("## "):
      unreleased = line == "## Not released yet"
    if line == "## " & version or (unreleased and line == "### " & version):
      listed = true
      break
  doAssert listed, "CHANGELOG.md has no heading for version " & version

block documentationPages:
  let root = currentSourcePath().parentDir.parentDir
  let index = root / "docs" / "index.md"
  var pages = @[root / "README.md", root / "CHANGELOG.md", root / "SECURITY.md"]
  for page in walkDirRec(root / "docs"):
    if page.endsWith(".md"):
      pages.add page

  for page in pages:
    for link in page.links:
      let problem = page.linkProblem(link)
      doAssert problem.len == 0,
        page.relativePath(root) & " links to " & link & ", " & problem

  var reached = [index].toHashSet
  var next = @[index]
  while next.len > 0:
    let page = next.pop
    for link in page.links:
      let target = page.linkTarget(link)
      if target.endsWith(".md") and fileExists(target) and
          not reached.containsOrIncl(target):
        next.add target
  for page in pages[1 .. ^1]:
    doAssert page in reached,
      page.relativePath(root) & " cannot be reached from docs/index.md"

  let readme = root / "README.md"
  var lineCount = 0
  for line in lines(readme):
    inc lineCount
  doAssert lineCount <= ReadmeLines,
    "README.md has over " & $ReadmeLines & " lines: move detail to docs/"
  doAssert readme.links.anyIt(readme.linkTarget(it) == index),
    "README.md does not lead to docs/index.md"

  when not defined(windows): # the compiler words some effects by platform
    let api = apiText(root)
    doAssert "\nRaises:  " notin api, "the API should put one space after Raises:"
    let bare = api.entriesWithoutText
    doAssert bare.len == 0, "Entries of docs/api.md without text: " & bare.join(", ")
    doAssert readFile(root / "docs" / "api.md") == api,
      "docs/api.md is out of date: run `nim apidoc`"
