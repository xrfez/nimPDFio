## A link to a missing file, an unlinked page and stale API text each fail this test.
## Guide examples are checked independently in tguide.nim.

import std/[assertions, os, sets, strutils]
import ../tools/apidoc

# The current README needs 180 lines until its rewrite.
const ReadmeLines = 180

proc links(page: string): seq[string] =
  ## The files the Markdown links of `page` name, code blocks left out.
  var fenced = false
  for line in lines(page):
    if line.startsWith("```"):
      fenced = not fenced
    elif not fenced:
      var at = line.find("](")
      while at >= 0:
        let stop = line.find(')', at + 2)
        if stop < 0:
          break
        let anchor = line.find('#', at + 2, stop - 1)
        let target = line[at + 2 ..< (if anchor < 0: stop else: anchor)]
        if target.len > 0 and ":" notin target:
          result.add target
        at = line.find("](", stop + 1)

block documentationPages:
  let root = currentSourcePath().parentDir.parentDir
  let index = root / "docs" / "index.md"
  var pages = @[root / "README.md"]
  for page in walkDirRec(root / "docs"):
    if page.endsWith(".md"):
      pages.add page

  for page in pages:
    for link in page.links:
      let target = page.parentDir / link
      doAssert fileExists(target) or dirExists(target),
        page.relativePath(root) & " links to " & link & ", which is not there"

  var reached = [index].toHashSet
  var next = @[index]
  while next.len > 0:
    let page = next.pop
    for link in page.links:
      let target = normalizedPath(page.parentDir / link)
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
  doAssert "docs/index.md" in readme.links, "README.md does not lead to docs/index.md"

  when not defined(windows): # the compiler words some effects by platform
    doAssert readFile(root / "docs" / "api.md") == apiText(root),
      "docs/api.md is out of date: run `nim apidoc`"
