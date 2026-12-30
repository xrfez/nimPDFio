## With either build-mode guard removed, the first compiler error is wrong or absent.
## With the 64-bit guard removed, `--cpu:i386` stops at limits.nim with "value out of range".
## With the 64-bit guard's nimscript exemption removed, `nim e --cpu:i386` gets its message.
## With the include moved below an import in a part that the guide names, or missing there,
## or added to a part that nobody names, the list of doors differs.
## With the JavaScript check widened to every backend, `nim objc` is refused.
## With the nimscript exemption removed, `nim e` gets the memory message.
## Without a library's path, the consumer cannot find that library's package.
## Without `--noNimblePath` in compilerPaths the installed package is found; without
## `--skipParentCfg` the nim.cfg above the consumer is read. With the path of a feature's
## package given unasked, the consumer that imports bearssl compiles; with it left out when
## asked, the same consumer is refused. With a path of the lock in neither list of
## compilerpaths, or a path in them that the lock lacks, checkLockPaths fails.
## The consumer that must compile without a warning imports every part the README and the
## guide name, not the root alone. Restoring an unused import in one of them, such as
## cff's math, charstring2's geometry, compositefont's sfnt or painter's math, brings the
## warning back, and `check` fails on any warning.
##
## The guard is promised for the root module and for each part that the README or the guide
## names (docs/limits.md says so). Reading the files proves where it stands: Nim compiles an
## import where it stands, so an include that is a file's first statement comes before every
## other error. Each compiler run costs seconds, so only runs that can fail on their own are
## made: the three refusals on the root, one on a part in a subfolder, `nim e`, and two allowed
## builds that each carry a backend, a platform and a memory manager (C++ with arc for
## Windows, Objective-C with atomicArc for macOS). The suite builds the root with orc and C.
## The backend probes stop after code generation. The binary probe finds Liberation's
## font bytes when the consumer calls liberationFace, and fails if that call is included
## in the root-only consumer. CI links and runs a test with C++ and one with arc.

import
  std/
    [algorithm, assertions, json, os, osproc, parseutils, sequtils, strutils, tempfiles]
import ./compilerpaths

const Root = currentSourcePath().parentDir.parentDir
const BackendError = "nimPDFio builds with C or C++, not JavaScript."
const MemoryError = "nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc."
const Bits64Error = "nimPDFio needs a 64-bit target."
proc doorsNamed(): seq[string] =
  ## The parts that the README and the guide name, as files under src/ without `.nim`.
  ## A name is `nimPDFio/` and a path, or `nimPDFio/dir/[a, b]`; what is no file is no part,
  ## and neither is a link to a source file, which ends in `.nim`.
  const Prefix = "nimPDFio/"
  let pages =
    @[Root / "README.md", Root / "docs" / "index.md", Root / "docs" / "limits.md"] &
    toSeq(walkFiles(Root / "docs" / "guide" / "*.md"))
  result = @["nimPDFio"]
  for page in pages:
    let text = readFile(page)
    var at = text.find(Prefix)
    while at >= 0:
      let start = at + Prefix.len
      let stop = start + text.skipWhile({'a' .. 'z', '0' .. '9', '_', '/'}, start)
      let path = text[at ..< stop]
      var names = @[path]
      if text.continuesWith("[", stop):
        let close = text.find(']', stop)
        doAssert close > stop, page & ": no ] after " & path
        names = text[stop + 1 ..< close].split(',').mapIt(path & it.strip)
      if not text.continuesWith(".nim", stop):
        for name in names:
          if fileExists(Root / "src" / name & ".nim") and name notin result:
            result.add name
      at = text.find(Prefix, stop)
  result.sort()

proc namedConsumer(): string =
  ## A program that imports every part the README and the guide name, and exports each so
  ## the import is used. A warning is then one of those parts, not of this program.
  result = ""
  for name in doorsNamed():
    result.add "import " & name & "\nexport " & name.lastPathPart & "\n"

proc isGuard(line: string): bool =
  line.startsWith("include ") and line.endsWith("buildmode")

proc doorsGuarded(): seq[string] =
  ## The files under src/ that include the guard. It must be their first statement.
  result = @[]
  let sources = Root / "src"
  for file in walkDirRec(sources):
    if file.endsWith(".nim"):
      let lines = readFile(file).splitLines
      if lines.anyIt(it.isGuard):
        let name = file.relativePath(sources).changeFileExt("").replace('\\', '/')
        var first = 0
        while lines[first].len == 0 or lines[first].startsWith("#"):
          inc first
        doAssert lines[first].isGuard, name & ": the guard is not the first statement"
        result.add name
  result.sort()

proc compile(
    source, backend: string, options: openArray[string]
): (string, string, int) =
  ## Runs the compiler on the consumer with `compilerPaths`; returns the command, its output and its exit code.
  var args = @[getCurrentCompilerExe(), backend, "--hints:off", "--parallelBuild:1"]
  args.add compilerPaths()
  args.add @["--nimcache:" & source.parentDir / "cache", "--outdir:" & source.parentDir]
  args = args & @options & @[source]
  let command = quoteShellCommand(args)
  let (output, code) = execCmdEx(command, workingDir = Root)
  (command, output, code)

proc check(source, backend: string, options: openArray[string], error = "") =
  let (command, output, code) = compile(source, backend, options)
  if error.len == 0:
    doAssert code == 0, command & ":\n" & output
    doAssert " Warning: " notin output, command & ":\n" & output
  else:
    doAssert code != 0, command & " unexpectedly compiled " & readFile(source)
    for line in output.splitLines:
      if "Error:" in line:
        doAssert line.endsWith("Error: " & error), "unexpected first error:\n" & output
        return
    doAssert false, "no compiler error:\n" & output

proc notRefused(source, backend: string, options: openArray[string]) =
  ## The backend may still fail in the library's own code; only our three refusals are barred.
  let (command, output, _) = compile(source, backend, options)
  doAssert BackendError notin output and MemoryError notin output and
    Bits64Error notin output, command & ":\n" & output

proc checkLockPaths() =
  ## A package that joins or leaves the lock is put in, or taken from, one of the two lists.
  var locked: seq[string]
  for line in parseFile(Root / "atlas.lock")["nimcfg"]:
    let text = line.getStr
    if text.startsWith("--path:\"deps/"):
      locked.add text["--path:".len .. ^1].strip(chars = {'"'})
  let listed = @InstalledPaths & @SignaturesPaths
  doAssert sorted(listed) == sorted(locked),
    "put each new path of atlas.lock in InstalledPaths (plain requires) or SignaturesPaths " &
      "(the feature) of tests/compilerpaths.nim, and take out what the lock lacks. " &
      "Only in the lock: " & $locked.filterIt(it notin listed) & "; only in the lists: " &
      $listed.filterIt(it notin locked)

proc checkFeaturePackage(scratch: string) =
  ## A feature's package is found only by a consumer that asks for the feature.
  let source = scratch / "feature.nim"
  writeFile(source, "import nimPDFio\nimport bearssl\n")
  var args =
    @[getCurrentCompilerExe(), "c", "--compileOnly", "--hints:off", "--warnings:off"]
  args.add "--nimcache:" & scratch / "feature-cache"
  let plain = execCmdEx(quoteShellCommand(args & compilerPaths() & source))
  doAssert plain.exitCode != 0 and "cannot open file: bearssl" in plain.output,
    "without the feature:\n" & plain.output
  let paths = compilerPaths(signatures = true)
  let asked = execCmdEx(quoteShellCommand(args & paths & source))
  doAssert asked.exitCode == 0, "with the feature:\n" & asked.output

proc checkNothingElseFound(scratch: string) =
  ## The consumer sees neither an installed package nor a nim.cfg of a folder above it.
  # The compiler's own nim.cfg names the packages under the home folder.
  let home = scratch / "home"
  let package = home / ".nimble" / "pkgs2" / "installed-1.0.0-" & '0'.repeat(40)
  createDir(package)
  writeFile(package / "installed.nim", "")
  let folder = scratch / "above" / "consumer"
  createDir(folder)
  writeFile(folder.parentDir / "nim.cfg", "--define:readFromAbove\n")
  let variables = ["HOME", "USERPROFILE"]
  let before = variables.mapIt((name: it, set: existsEnv(it), value: getEnv(it)))
  defer:
    for variable in before:
      if variable.set:
        putEnv(variable.name, variable.value)
      else:
        delEnv(variable.name)
  for name in variables:
    putEnv(name, home)
  let source = folder / "consumer.nim"
  writeFile(source, "import installed\n")
  check(source, "check", [], "cannot open file: installed")
  writeFile(source, "when defined(readFromAbove):\n  {.error: \"read\".}\n")
  check(source, "check", [])

proc checkBundledFontBytes(source: string) =
  let
    binary = source.changeFileExt(ExeExt)
    fontDir = Root / "src" / "nimPDFio" / "standins"
    options = ["-d:release", "--opt:size", "--out:" & binary]
  var fingerprints: seq[string] = @[]
  for path in walkFiles(fontDir / "*.ttf"):
    fingerprints.add readFile(path)[0 ..< 128]
  doAssert fingerprints.len == 12
  const
    RootOnly = "import nimPDFio\necho sfHelvetica.textWidth(10, \"Test\")\n"
    OneFace = "import nimPDFio/liberation\necho liberationFace().name\n"
  writeFile(source, RootOnly & OneFace)
  check(source, "c", options)
  let withFont = readFile(binary)
  doAssert fingerprints.countIt(it in withFont) == 1, "one face should link one font"

  writeFile(source, RootOnly)
  check(source, "c", options)
  let rootOnlyBinary = readFile(binary)
  doAssert fingerprints.countIt(it in rootOnlyBinary) == 0,
    "root-only binary contains Liberation"
  echo "Root-only binary ",
    rootOnlyBinary.len, " bytes, with one face ", withFont.len, " bytes"

proc main() =
  doAssert doorsGuarded() == doorsNamed(),
    "guarded: " & $doorsGuarded() & "\nnamed in the README and the guide: " &
      $doorsNamed()
  let scratch = createTempDir("nimPDFio-buildmodes-", "")
  defer:
    removeDir(scratch)
  # The compiler prints the warnings of a module only when it belongs to the program's own
  # package. In a folder with this nimble file the program is in nimPDFio's package, so the
  # warnings of the library show, as they do in the project. The root import does not
  # compile draw/ or picture/.
  writeFile(scratch / "nimPDFio.nimble", "")
  let source = scratch / "consumer.nim"
  writeFile(source, namedConsumer())
  check(source, "cpp", ["--compileOnly", "--os:windows", "--mm:arc"])
  check(source, "objc", ["--compileOnly", "--os:macosx", "--mm:atomicArc"])
  writeFile(source, "import nimPDFio\ndiscard initPdfDocument()\n")
  check(source, "c", ["--mm:refc"], MemoryError)
  check(source, "js", [], BackendError)
  check(source, "check", ["--cpu:i386", "--os:linux"], Bits64Error)
  check(source, "check", ["--cpu:i386", "--os:windows"], Bits64Error)
  check(source, "check", ["--cpu:arm64", "--os:linux"])
  # Not refused: `nim e` skips the memory check and the size of int.
  notRefused(source, "e", [])
  notRefused(source, "e", ["--cpu:i386"])
  writeFile(source, "import nimPDFio/doc/pages\n")
  check(source, "js", [], BackendError)
  check(source, "check", ["--cpu:i386", "--os:linux"], Bits64Error)
  checkNothingElseFound(scratch)
  checkLockPaths()
  checkFeaturePackage(scratch)
  checkBundledFontBytes(source)

main()
