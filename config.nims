# Build configuration and task orchestrator for nimPDFio. Run tasks as `nim <task>`.
# -d:release is passed per task, never globally: a global define would make `nim test`
# and `nim nimDebug` release builds. Never use --incremental:on (segfaults on Nim 2.4.x).

import std/[os, strutils]

switch("outdir", "bin")

const
  main = "src/nimPDFio.nim"
  zigcc = "tools/zigcc"
  zig = " --cc:clang --clang.exe:" & zigcc & " --clang.linkerexe:" & zigcc & " "

task nimRelease, "Native host-optimised binary (march=native)":
  selfExec "c -d:release -d:danger --opt:speed --passC:-march=native " & main

task nimPortable, "Portable binary for baseline x86-64 CPUs, stripped":
  selfExec "c -d:release --opt:speed --passC:-march=x86-64 --passC:-mtune=generic --passL:-s " &
    main

task nimDebug, "Debug binary: symbols, line and stack traces":
  selfExec "c --debugger:native --lineTrace:on --stackTrace:on " & main

task zigRelease, "Native binary through zig cc (-O3, native CPU)":
  selfExec "c" & zig &
    "-d:release -d:danger --opt:speed --passC:-O3 --passC:-mcpu=native " & main

task zigPortable, "Portable binary through zig cc (baseline CPU, stripped)":
  selfExec "c" & zig & "-d:release --opt:speed --passC:-mcpu=baseline --passL:-s " & main

task zigDebug, "Debug binary through zig cc":
  selfExec "c" & zig & "--debugger:native " & main

task winRelease, "Cross-compile the Windows .exe with zig cc (no MinGW)":
  selfExec "c" & zig & "--os:windows --cpu:amd64 -d:release --opt:speed " &
    "--passC:'-target x86_64-windows-gnu' --passL:'-target x86_64-windows-gnu' " &
    "-o:bin/nimPDFio.exe " & main

proc wordsAfter(task: string): string =
  ## What stands on the command line after the task's name, quoted for the shell.
  result = ""
  var seen = false
  for i in 1 .. paramCount():
    if seen:
      result.add " " & quoteShell(paramStr(i))
    elif cmpIgnoreStyle(paramStr(i), task) == 0:
      seen = true

task bench, "Benchmark synthetic PDFs against installed PDF tools: [job substring]":
  selfExec "r -d:release --threads:off --debuginfo:on --linedir:on --hints:off --warnings:off " &
    "--passC:-march=x86-64-v3 --outdir:.scratch/bench tools/bench.nim" &
    wordsAfter("bench")

task fuzz, "Build and run one fuzz target of tests/fuzz: <target> [seconds]":
  selfExec "r --hints:off --warnings:off tools/fuzz.nim" & wordsAfter("fuzz")

task fuzzAll, "Build and run every fuzz target in turn: [seconds]":
  selfExec "r --hints:off --warnings:off tools/fuzz.nim --all" & wordsAfter("fuzzAll")

task test, "Run the test suite (tests/t*.nim, in parallel; names narrow it)":
  # Everything after the word "test" on the command line goes to the tester.
  var args = ""
  var seen = false
  for i in 1 .. paramCount():
    if seen:
      args.add " " & quoteShell(paramStr(i))
    elif paramStr(i) == "test":
      seen = true
  selfExec "c -r --hints:off --warnings:off -o:tests/tester tests/tester.nim" & args

task asan, "Run the tests under AddressSanitizer (clang)":
  selfExec "c -r --hints:off --warnings:off -o:tests/tester tests/tester.nim " &
    "--flags:'--cc:clang -d:useMalloc -d:noSignalHandler --debugger:native " &
    "--passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address'"

task fmt, "Format every Nim file with nph (only when no one is editing them)":
  exec "nph src tests tools"

task docs, "HTML documentation into htmldocs/":
  selfExec "doc --project --outdir:htmldocs " & main

task depsStatus,
  "Each locked dependency: locked vs checked-out commit, mounts, local changes":
  selfExec "r --hints:off --warnings:off tools/deps.nim status"

task depsSync, "Check out every unmounted dependency at its locked commit":
  selfExec "r --hints:off --warnings:off tools/deps.nim sync"

task depsCheck, "nim.cfg, atlas.lock, the nimble file and deps/ agree":
  selfExec "r --hints:off --warnings:off tools/deps.nim check"

task apidoc, "Write docs/api.md from the doc comments (tests/tpages.nim checks it)":
  selfExec "r --hints:off --warnings:off tools/apidoc.nim"
