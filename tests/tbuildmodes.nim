## With either build-mode guard removed, the first compiler error is wrong or absent.
## Restoring mapread's math import brings back an unused import warning.

import std/[assertions, os, osproc, strutils, tempfiles]

const Root = currentSourcePath().parentDir.parentDir
const BackendError = "nimPDFio builds with C or C++, not JavaScript."
const MemoryError = "nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc."

proc check(source, backend: string, options: openArray[string], error = "") =
  let args =
    @[
      getCurrentCompilerExe(),
      backend,
      "--hints:off",
      "--parallelBuild:1",
      "--path:" & Root / "src",
      "--nimcache:" & source.parentDir / "cache",
      "--outdir:" & source.parentDir,
    ] & @options & @[source]
  let (output, code) = execCmdEx(quoteShellCommand(args), workingDir = Root)
  if error.len == 0:
    doAssert code == 0, args.join(" ") & ":\n" & output
    for line in output.splitLines:
      doAssert not (" Warning: " in line and "src/nimPDFio" in line.replace('\\', '/')),
        output
  else:
    doAssert code != 0, args.join(" ") & " unexpectedly compiled " & readFile(source)
    for line in output.splitLines:
      if "Error:" in line:
        doAssert line.endsWith("Error: " & error), "unexpected first error:\n" & output
        return
    doAssert false, "no compiler error:\n" & output

proc main() =
  let scratch = createTempDir("nimPDFio-buildmodes-", "")
  defer:
    removeDir(scratch)
  let source = scratch / "consumer.nim"
  writeFile(source, "import nimPDFio\n")
  for target in ["windows", "macosx"]:
    check(source, "c", ["--compileOnly", "--os:" & target])
  for module in ["nimPDFio", "nimPDFio/lexer"]:
    writeFile(source, "import " & module & "\n")
    check(source, "c", ["--mm:refc"], MemoryError)
    check(source, "js", [], BackendError)
    for mode in ["--mm:arc", "--mm:orc", "--mm:atomicArc"]:
      check(source, "c", [mode])
    check(source, "cpp", ["--mm:orc"])

main()
