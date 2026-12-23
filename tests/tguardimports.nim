## Checks the library layers using the imports Nim resolves on this platform.
## It misses untaken `when` branches, `include` of a shared file, imports in
## pragma blocks and chains through modules outside src/.
## The rule examples fail if edit/ loses its Sides entry, its modules cannot
## import each other or a crossing is reported again within the same group.
## compilerExample fails if other options count as paths or if genDepend
## cannot find guarddep through a path relative to nim.cfg.

import
  std/[
    algorithm, assertions, os, osproc, sequtils, sets, streams, strutils, tables,
    tempfiles,
  ]

type
  Side {.pure.} = enum
    Shared
    Root
    Writing
    Reading
    Edit
    Optional

  SideEntry = tuple[path: string, side: Side]
  Arrow = tuple[source, target: string]

# Paths are relative to src/, without .nim. A trailing slash covers a directory.
# The longest match wins. New shared modules need no entry.
const Sides = [
  ("nimPDFio", Root),
  ("nimPDFio/write/", Writing),
  ("nimPDFio/content", Writing),
  ("nimPDFio/document", Writing),
  ("nimPDFio/filewriter", Writing),
  ("nimPDFio/serialize", Writing),
  ("nimPDFio/stdfonts", Writing),
  ("nimPDFio/read/", Reading),
  ("nimPDFio/lexer", Reading),
  ("nimPDFio/parser", Reading),
  ("nimPDFio/paint/", Reading),
  ("nimPDFio/edit/", Edit),
]

type
  Dependencies = object
    entries: HashSet[string]
    arrows: seq[Arrow]

  Issue = object
    rank: tuple[shared: bool, distance: int]
    message: string

proc sideOf(path: string, sides: openArray[SideEntry]): Side =
  result = Shared
  var longest = 0
  for (name, side) in sides:
    if name.len > longest and
        (path == name or (name.endsWith('/') and path.startsWith(name))):
      longest = name.len
      result = side

proc modulePath(path, projectDir, src: string): string =
  let relative =
    absolutePath(path.replace('\\', '/'), projectDir).relativePath(src, '/')
  if relative == ".." or relative.startsWith("../") or relative.isAbsolute:
    result = ""
  else:
    result = relative

proc readDependencies(dot, projectDir, src: string): Dependencies =
  const separator = "\" -> \""
  for raw in dot.splitLines():
    let line = raw.strip()
    let split = line.find(separator)
    if line.startsWith('"') and split > 0 and line.endsWith("\";"):
      let target =
        modulePath(line.substr(split + separator.len, line.len - 3), projectDir, src)
      if target.len > 0:
        let source = line.substr(1, split - 1)
        if source == "all":
          result.entries.incl target
        else:
          let importer = modulePath(source, projectDir, src)
          if importer.len > 0:
            result.arrows.add (importer, target)

proc configPaths(root: string): seq[string] =
  # Nim resolves relative paths from the folder containing nim.cfg.
  for line in lines(root / "nim.cfg"):
    if line.startsWith("--path:"):
      result.add absolutePath(line["--path:".len .. ^1].strip(chars = {'"'}), root)

proc compilerOutput(projectDir: string, paths: openArray[string]): string =
  let cache = projectDir / "cache"
  createDir(cache)
  let child = startProcess(
    getCurrentCompilerExe(),
    workingDir = projectDir,
    args =
      @[
        "genDepend",
        "--skipParentCfg",
        "--hints:off",
        "--warnings:off",
        "--nimcache:" & cache,
      ] & paths.mapIt("--path:" & it) & (projectDir / "all.nim"),
    options = {poStdErrToStdOut},
  )
  defer:
    child.close()
  result = child.outputStream.readAll()
  # genDepend writes all.dot before it tries to run Graphviz.
  discard child.waitForExit()

proc checkedDependencies(
    projectDir, src, output: string, modules: openArray[string]
): seq[Arrow] =
  let dot = projectDir / "all.dot"
  if not fileExists(dot):
    raise newException(ValueError, "nim genDepend produced no all.dot:\n" & output)
  let graph = readDependencies(readFile(dot), projectDir, src)
  for path in modules:
    if path notin graph.entries:
      raise newException(
        ValueError, "nim genDepend did not list src/" & path & ".nim\n" & output
      )
  result = graph.arrows

proc dependencies(root, projectDir: string): seq[Arrow] =
  let src = root / "src"
  var modules: seq[string]
  for file in walkDirRec(src):
    if file.endsWith(".nim"):
      modules.add file.relativePath(src, '/').changeFileExt("")
  modules.sort()
  var source = ""
  for i, path in modules:
    let file = src / path & ".nim"
    source.add "import " & file.replace(DirSep, '/').escape() & " as m" & $i & "\n"
  createDir(projectDir)
  writeFile(projectDir / "all.nim", source)
  let output = compilerOutput(projectDir, configPaths(root))
  result = checkedDependencies(projectDir, src, output, modules)

proc crossing(origin, target: Side): string =
  if origin == Shared and target != Shared:
    result = "a shared module reaches a different group"
  elif origin == Writing and target == Reading:
    result = "the writing side reaches the reading side"
  elif origin == Reading and target == Writing:
    result = "the reading side reaches the writing side"
  elif origin notin {Root, Edit} and target == Edit:
    result = "only the root may reach edit/"
  elif origin == Root and target == Optional:
    result = "the root reaches an optional module"

proc record(
    issues: var Table[Arrow, Issue],
    arrow: Arrow,
    side: Side,
    path: seq[string],
    reason: string,
    otherPath: seq[string] = @[],
) =
  # Prefer the shortest named importer so a shared bridge still shows the side it connects.
  let rank = (shared: side == Shared, distance: path.len)
  if arrow notin issues or rank < issues[arrow].rank:
    var message = "src/" & path[0] & ".nim: " & reason & ": " & path.join(" -> ")
    if otherPath.len > 0:
      message.add " and " & otherPath.join(" -> ")
    if side == Shared:
      message.add " (if it belongs to a side, name it in Sides)"
    issues[arrow] = Issue(rank: rank, message: message)

proc checkReach(
    origin: string,
    imports: Table[string, seq[string]],
    sides: openArray[SideEntry],
    issues: var Table[Arrow, Issue],
) =
  let side = sideOf(origin, sides)
  var
    visited = [origin].toHashSet()
    paths = @[@[origin]]
    next = 0
    writingPath, readingPath: seq[string] = @[]
  while next < paths.len:
    let path = paths[next]
    inc next
    let source = path[^1]
    let sourceSide = sideOf(source, sides)
    for target in imports.getOrDefault(source):
      let targetSide = sideOf(target, sides)
      let chain = path & target
      if sourceSide != targetSide:
        let reason = crossing(side, targetSide)
        if reason.len > 0:
          issues.record((source, target), side, chain, reason)
      if target notin visited:
        visited.incl target
        paths.add chain
        if side == Optional:
          if targetSide == Writing and writingPath.len == 0:
            writingPath = chain
          elif targetSide == Reading and readingPath.len == 0:
            readingPath = chain
  if writingPath.len > 0 and readingPath.len > 0:
    let arrow = (readingPath[^2], readingPath[^1])
    issues.record(
      arrow, side, readingPath, "an optional module reaches both sides", writingPath
    )

proc violations(arrows: openArray[Arrow], sides: openArray[SideEntry]): seq[string] =
  var
    imports: Table[string, seq[string]]
    origins: seq[string]
    issues: Table[Arrow, Issue]
  for (source, target) in arrows:
    imports.mgetOrPut(source, @[]).add target
  for source, targets in imports.mpairs:
    origins.add source
    targets.sort()
  origins.sort()
  for origin in origins:
    checkReach(origin, imports, sides, issues)
  for issue in issues.values:
    result.add issue.message
  result.sort()

proc ruleExamples() =
  doAssert sideOf("nimPDFio/edit/a", Sides) == Edit, "edit/ missing from Sides"
  const sides = [
    ("root", Root),
    ("write/", Writing),
    ("read/", Reading),
    ("edit/", Edit),
    ("read/optional/", Optional),
  ]
  block sharedStaysShared:
    let issues = violations([("shared", "read/a")], sides)
    doAssert issues.len == 1, "shared import of reader accepted"
    doAssert issues[0].endsWith("if it belongs to a side, name it in Sides)")
  block writerCannotReachReader:
    let issues = violations(
      [
        ("write/upstream", "write/a"),
        ("write/a", "bridge"),
        ("bridge", "read/a"),
        ("read/a", "read/b"),
      ],
      sides,
    )
    doAssert issues ==
      @[
        "src/write/a.nim: the writing side reaches the reading side: write/a -> bridge -> read/a"
      ], "writer's indirect import of reader did not yield one crossing"
  block readerCannotReachWriter:
    doAssert violations([("read/a", "write/a")], sides).len == 1,
      "reader import of writer accepted"
  block onlyRootReachesEdit:
    let issues = violations([("write/a", "root"), ("root", "edit/a")], sides)
    doAssert issues ==
      @["src/write/a.nim: only the root may reach edit/: write/a -> root -> edit/a"],
      "writer's indirect import of edit accepted"
  block editIsOneGroup:
    let issues = violations([("edit/a", "bridge"), ("bridge", "edit/b")], sides)
    doAssert issues.len == 1, "expected one violation for the shared bridge"
    doAssert issues[0].startsWith("src/bridge.nim: a shared module") and
      issues[0].endsWith("name it in Sides)"), issues[0]
  block rootCannotReachOptional:
    let issues = violations([("root", "read/a"), ("read/a", "read/optional/a")], sides)
    doAssert issues.len == 1 and "root -> read/a -> read/optional/a" in issues[0],
      "root's indirect import of optional module accepted"
  block optionalReachesAtMostOneSide:
    let issues =
      violations([("read/optional/a", "read/a"), ("read/optional/a", "write/a")], sides)
    doAssert issues.len == 1 and "an optional module reaches both sides" in issues[0],
      "optional module importing both sides accepted"
  block allowedImports:
    doAssert violations(
      [
        ("root", "edit/a"),
        ("edit/a", "edit/b"),
        ("root", "read/a"),
        ("edit/a", "read/a"),
        ("edit/a", "write/a"),
        ("write/a", "write/b"),
        ("write/b", "write/a"),
        ("write/a", "shared"),
        ("read/a", "shared"),
        ("shared", "shared2"),
        ("read/optional/a", "write/a"),
      ],
      sides,
    ).len == 0, "a permitted import was rejected"

proc dotExample(projectDir: string) =
  let src = projectDir / "src"
  let dot = """
digraph all {
"all" -> "src/a";
"src/a" -> "src\b";
"src2/outside" -> "src/a";
"""
  let graph = readDependencies(dot, projectDir, src)
  doAssert graph.entries == ["a"].toHashSet() and graph.arrows == @[("a", "b")],
    "DOT reader lost an import or included an external module"

  createDir(projectDir)
  block missingDot:
    doAssertRaises ValueError:
      discard checkedDependencies(projectDir, src, "compiler failed", ["a"])
  writeFile(projectDir / "all.dot", dot)
  block missingEntry:
    doAssertRaises ValueError:
      discard checkedDependencies(projectDir, src, "", ["a", "b"])

proc compilerExample(projectDir: string) =
  let src = projectDir / "src"
  let pkg = src / "guardfixture"
  let imported = ["qualified", "included", "templateTarget", "macroTarget", "taken"]
  createDir(pkg)
  for name in imported:
    writeFile(pkg / name & ".nim", "")
  writeFile(pkg / "untaken.nim", "")
  writeFile(pkg / "imports.inc", "import ./included\n")
  createDir(projectDir / "deps" / "dep")
  writeFile(projectDir / "deps" / "dep" / "guarddep.nim", "")
  writeFile(
    projectDir / "nim.cfg",
    """
--path:"src"
--noNimblePath
--path:"deps/dep"
""",
  )
  doAssert configPaths(projectDir).len == 2, "expected only the two --path entries"
  writeFile(
    pkg / "caller.nim",
    """
import std/macros
import guarddep
import pkg/guardfixture/qualified
include "imports.inc"
template loadTemplate() =
  import ./templateTarget
loadTemplate()
macro loadMacro(): untyped =
  quote do:
    import ./macroTarget
loadMacro()
when true:
  import ./taken
else:
  import ./untaken
""",
  )
  # Keep all.nim away from nim.cfg so Nim cannot pick up the paths on its own.
  let arrows = dependencies(projectDir, projectDir / "run")
  for name in imported:
    doAssert ("guardfixture/caller", "guardfixture/" & name) in arrows,
      "nim genDepend missed the import of " & name
  doAssert ("guardfixture/caller", "guardfixture/untaken") notin arrows,
    "nim genDepend listed the import in an untaken when"

proc main() =
  let tmp = createTempDir("nimpdfio-imports-", "")
  defer:
    removeDir(tmp)
  ruleExamples()
  dotExample(tmp / "dot example")
  compilerExample(tmp / "compiler example")
  let root = currentSourcePath().parentDir.parentDir
  let issues = violations(dependencies(root, tmp / "library"), Sides)
  doAssert issues.len == 0, "\n" & issues.join("\n")

when isMainModule:
  main()
