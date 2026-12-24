## With either build-mode guard removed, the first compiler error is wrong or absent.
## With the include removed from a part, that part's first error is its own, not the guard's.
## With the JavaScript check widened to every backend, `nim objc` is refused.
## With the nimscript exemption removed, `nim e` gets the memory message.
## Without a library's path, the consumer cannot find that library's package.
## Restoring mapread's math import brings back an unused import warning.

import std/[assertions, os, osproc, strutils, tempfiles]

const Root = currentSourcePath().parentDir.parentDir
const BackendError = "nimPDFio builds with C or C++, not JavaScript."
const MemoryError = "nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc."
# The libraries of nim.cfg: a consumer built in the temp folder needs their paths.
const Libraries = [
  "deps/bearssl", "deps/checksums/src", "deps/nimcrypto", "deps/nimdeflate/src",
  "deps/nimjpegio/src",
]

proc compile(
    source, backend: string, options: openArray[string]
): (string, string, int) =
  ## Runs the compiler on the consumer with the library's paths; returns the command, its
  ## output and its exit code.
  var args = @[getCurrentCompilerExe(), backend, "--hints:off", "--parallelBuild:1"]
  args.add "--path:" & Root / "src"
  for library in Libraries:
    args.add "--path:" & Root / library
  args.add @["--nimcache:" & source.parentDir / "cache", "--outdir:" & source.parentDir]
  args = args & @options & @[source]
  let command = quoteShellCommand(args)
  let (output, code) = execCmdEx(command, workingDir = Root)
  (command, output, code)

proc check(source, backend: string, options: openArray[string], error = "") =
  let (command, output, code) = compile(source, backend, options)
  if error.len == 0:
    doAssert code == 0, command & ":\n" & output
    for line in output.splitLines:
      doAssert not (" Warning: " in line and "src/nimPDFio" in line.replace('\\', '/')),
        output
  else:
    doAssert code != 0, command & " unexpectedly compiled " & readFile(source)
    for line in output.splitLines:
      if "Error:" in line:
        doAssert line.endsWith("Error: " & error), "unexpected first error:\n" & output
        return
    doAssert false, "no compiler error:\n" & output

proc notRefused(source, backend: string, options: openArray[string]) =
  ## The backend may still fail in the library's own code; only our two refusals are barred.
  let (command, output, _) = compile(source, backend, options)
  doAssert BackendError notin output and MemoryError notin output,
    command & ":\n" & output

proc main() =
  let scratch = createTempDir("nimPDFio-buildmodes-", "")
  defer:
    removeDir(scratch)
  let source = scratch / "consumer.nim"
  writeFile(source, "import nimPDFio\n")
  for target in ["windows", "macosx"]:
    check(source, "c", ["--compileOnly", "--os:" & target])
  for module in [
    "nimPDFio", "nimPDFio/lexer", "nimPDFio/write/fontface",
    "nimPDFio/write/fontobjects", "nimPDFio/write/filelines", "nimPDFio/images/png",
    "nimPDFio/images/dct", "nimPDFio/content", "nimPDFio/document",
    "nimPDFio/filewriter", "nimPDFio/[filewriter, objects, reader]",
  ]:
    writeFile(source, "import " & module & "\n")
    check(source, "c", ["--mm:refc"], MemoryError)
    check(source, "js", [], BackendError)
    # Not refused: the guard names JavaScript only, and `nim e` skips the memory check.
    check(source, "objc", ["--compileOnly"])
    notRefused(source, "e", [])
    notRefused(source, "e", ["--mm:orc"])
  # Full builds take minutes on a loaded machine, so only the two modules below get them.
  for module in ["nimPDFio", "nimPDFio/lexer"]:
    writeFile(source, "import " & module & "\n")
    for mode in ["--mm:arc", "--mm:orc", "--mm:atomicArc"]:
      check(source, "c", [mode])
    check(source, "cpp", ["--mm:orc"])

main()
