## Writes docs/api.md: every symbol `import nimPDFio` brings in, with its signature and its doc comment,
## as plain text for an editor, a repository page or a coding agent. The source is the doc comments:
## change those, then run `nim apidoc`. tests/tpages.nim fails when the page is out of date.
##
##   nim apidoc          # or: nim r tools/apidoc.nim
##
## The public symbols follow the exports of src/nimPDFio.nim and the modules it re-exports.
## Signatures keep deprecations and omit declarations with the error pragma. Each exception
## appears once in alphabetical order.

import std/[algorithm, json, os, osproc, sequtils, strutils, tables, tempfiles]

const Main = "nimPDFio"

type Exported = object
  modules: OrderedTable[string, seq[string]]
    ## path below src/ → the names it leaves out
  symbols: seq[tuple[module, name: string]]

proc statements(source, keyword: string): seq[string] =
  ## Each top-level `keyword` statement of `source` on one line, without the keyword.
  var open = false
  for raw in source.splitLines:
    let line = raw.split('#')[0]
    if line == keyword or line.startsWith(keyword & " "):
      result.add line[keyword.len .. ^1].strip
      open = true
    elif open and line.startsWith(" ") and line.strip.len > 0:
      result[^1].add " " & line.strip
    elif line.strip.len > 0:
      open = false

proc importPath(module, path: string): string =
  let resolved =
    if path.startsWith("."):
      module.parentDir / path
    else:
      path
  result = normalizedPath(resolved).replace(DirSep, '/')

proc unbroken(path: string): string =
  ## A module path without the blanks and line ends that nph leaves where it breaks an import.
  for c in path:
    if c notin Whitespace:
      result.add c

proc imported(source, module: string, only = ""): OrderedTable[string, string] =
  ## Each module `source` imports, by the name it has there: `import a/[b, c as d]` gives
  ## b → a/b and d → a/c.
  for text in source.statements("import"):
    var folder = ""
    let halves = text.split(" except ", maxsplit = 1)
    if only.len > 0 and halves.len == 2 and only in halves[1].split(',').mapIt(it.strip):
      continue
    for part in halves[0].replace("[", "[,").split(','):
      let item = part.strip
      if item.endsWith("["):
        folder = item[0 .. ^2]
        continue
      let words = item.strip(chars = {']', ' '}).split(" as ")
      if words[0].len > 0:
        let path = importPath(module, unbroken(folder & words[0]))
        result[unbroken(words[^1]).split('/')[^1]] = path
      if item.endsWith("]"):
        folder = ""

  for text in source.statements("from"):
    let keyword = text.find(" import ")
    if keyword >= 0:
      let path = unbroken(text[0 ..< keyword])
      let names = text.substr(keyword + " import ".len).split(',').mapIt(it.strip)
      if only.len == 0 or only in names:
        result[path.split('/')[^1]] = importPath(module, path)

proc exported(source, module: string): Exported =
  let modules = source.imported(module)
  for text in source.statements("export"):
    let halves = text.split(" except ")
    let left =
      if halves.len == 2:
        halves[1].split(',').mapIt(it.strip)
      else:
        @[]
    for item in halves[0].split(','):
      let name = item.strip.strip(chars = {'`'})
      let dot = name.find('.')
      if name in modules:
        result.modules[modules[name]] = left
      elif dot >= 0:
        result.symbols.add (
          modules[name[0 ..< dot]], name[dot + 1 .. ^1].strip(chars = {'`'})
        )
      else:
        result.symbols.add ("", name)

proc plain(html: string): string =
  ## The doc comment of `nim jsondoc`, back from HTML to Markdown.
  var text = html.multiReplace(
    ("<tt class=\"docutils literal\">", "`"),
    ("<tt>", "`"),
    ("</tt>", "`"),
    ("<li>", "\n- "),
    ("</p>", "\n\n"),
    ("<strong>", "**"),
    ("</strong>", "**"),
    ("<em>", "*"),
    ("</em>", "*"),
    ("<pre", "\n```text\n<pre"),
    ("</pre>", "\n```\n"),
  )
  while true:
    let first = text.find('<')
    let last = text.find('>', first + 1)
    if first < 0 or last < 0:
      break
    text.delete(first .. last)
  text = text.multiReplace(
    ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")
  )
  while "\n\n\n" in text:
    text = text.replace("\n\n\n", "\n\n")
  text.strip

proc signature(entry: JsonNode): (string, string) =
  ## The declaration, keeping deprecation notices, and its documented exceptions.
  var code = entry["code"].getStr.strip
  var deprecated, raises: string
  let pragmas = entry{"signature", "pragmas"}.getElems
  for item in pragmas:
    let pragma = item.getStr
    let name = pragma.split(':', maxsplit = 1)[0]
    case name
    of "error":
      return ("", "")
    of "deprecated":
      deprecated = pragma
    of "raises":
      let errors = pragma.substr("raises: [".len, pragma.len - 2)
      let names = errors.split(',').mapIt(it.strip).deduplicate.sorted
      raises =
        if names == @[""]:
          "Raises nothing."
        else:
          "Raises: " & names.join(", ") & "."
    else:
      discard
  if pragmas.len > 0:
    let first = pragmas[0].getStr.split(':', maxsplit = 1)[0]
    var start = code.rfind("{.")
    while start > 0:
      var key = start + 2
      while key < code.len and code[key] in Whitespace:
        inc key
      if code.continuesWith(first, key):
        code = code.substr(0, start - 1).strip
        break
      start = code.rfind("{.", last = start - 1)
    if deprecated.len > 0:
      code.add " {." & deprecated & ".}"
  result = (code, raises)

proc section(title: string, entries: seq[JsonNode]): string =
  for entry in entries:
    let (code, raises) = entry.signature
    if code.len == 0:
      continue
    if result.len == 0:
      result = "\n## " & title & "\n"
    result.add "\n### `" & entry["name"].getStr.strip(chars = {'`'}) & "`\n\n```text\n" &
      code & "\n```\n"
    let description = entry{"description"}.getStr.plain
    if description.len > 0:
      result.add "\n" & description & "\n"
    if raises.len > 0:
      result.add "\n" & raises & "\n"

proc addEntries(
    entries: var seq[JsonNode],
    candidates: seq[JsonNode],
    only: string,
    excluded: seq[string],
) =
  for entry in candidates:
    let name = entry["name"].getStr.strip(chars = {'`'})
    if (only.len == 0 or name == only) and name notin excluded and entry notin entries:
      entries.add entry

proc collect(
    src, module: string,
    available: Table[string, seq[JsonNode]],
    sections: var Table[string, seq[JsonNode]],
    excluded: seq[string],
    only = "",
) =
  sections.mgetOrPut(module, @[]).addEntries(
    available.getOrDefault(module), only, excluded
  )
  let source = readFile(src / module.addFileExt("nim"))
  let public = source.exported(module)
  for path, omitted in public.modules:
    doAssert path in available,
      module & " exports " & path & ", which has no file in src/"
    collect(src, path, available, sections, excluded & omitted, only)
  for (path, name) in public.symbols:
    if (only.len == 0 or name == only) and name notin excluded:
      if path.len > 0:
        if path in available:
          collect(src, path, available, sections, excluded, name)
      else:
        # Prefer declarations visible in this module. Otherwise follow the imports'
        # public exports to find a declaration re-exported through another module.
        let imports = toSeq(source.imported(module, name).values)
        let owners = imports.filterIt(
          available.getOrDefault(it).anyIt(
            it["name"].getStr.strip(chars = {'`'}) == name
          )
        )
        if owners.len > 0:
          for owner in owners:
            sections.mgetOrPut(owner, @[]).addEntries(available[owner], name, @[])
        else:
          for imported in imports:
            if imported in available:
              collect(src, imported, available, sections, excluded, name)

proc apiText*(root: string): string =
  ## The text of docs/api.md for the project at `root`.
  let src = root / "src"
  let main = src / Main.addFileExt("nim")
  let scratch = createTempDir(Main & "-apidoc-", "")
  defer:
    removeDir(scratch)
  let (output, code) = execCmdEx(
    quoteShellCommand(
      [
        getCurrentCompilerExe(),
        "jsondoc",
        "--project",
        "--docCmd:skip",
        "--hints:off",
        "--warnings:off",
        "--nimcache:" & scratch / "cache",
        "--outdir:" & scratch / "json",
        main,
      ]
    ),
    workingDir = root,
  )
  doAssert code == 0, "nim jsondoc failed:\n" & output

  result =
    "# " & Main & ": the API\n\nEverything `import " & Main &
    "` gives you. Written by `nim apidoc` from the doc comments in `src/`: change those, not this page.\n" &
    "For tasks and examples start at [index.md](index.md).\n"
  var available: Table[string, seq[JsonNode]]
  for path in walkDirRec(scratch / "json"):
    if path.endsWith(".json") and path.extractFilename != "theindex.json":
      let title =
        path.relativePath(scratch / "json").changeFileExt("").replace(DirSep, '/')
      available[title] = parseFile(path){"entries"}.getElems

  var sections: Table[string, seq[JsonNode]]
  collect(src, Main, available, sections, @[])
  var titles = toSeq(sections.keys)
  titles.sort
  for title in titles:
    result.add section(title, sections[title])

when isMainModule:
  let root = currentSourcePath().parentDir.parentDir
  createDir(root / "docs")
  writeFile(root / "docs" / "api.md", apiText(root))
  echo "docs/api.md written"
