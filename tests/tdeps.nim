## Guard test for tools/deps.nim check: the nimble file's `requires` and atlas.lock must agree,
## on throwaway projects: direct and transitive requirements locked, every entry required, URLs
## matched with their owner (forge aliases too), commit pins kept, locked project feature
## requirements followed, locked packages' features followed when selected, comments and blank
## lines inside lists handled, the recorded nimble file present;
## and `deps add`'s report on a package's own requirements; deps.unused excusing a locked
## package's requirement, never the project's own, and failing when stale.
## A line of nim.cfg outside the Atlas section must be in the lock's copy too: `atlas rep` would
## put the lock's lines in nim.cfg's place; `nim r tools/deps.nim regen` takes nim.cfg's into the
## lock. CI lost `--path:"src"` when the lock held the section alone.
## Seen to fail: without those both-ways words in check; without the outside-section comparison
## in check (check passes); without pinning the whole file in regen or in add (the lock's copy
## is the section alone).
## A lock whose copy has no section: without the refusal, each regen adds the lock's lines to
## nim.cfg again.
## `regen` never writes a damaged nim.cfg into the lock: without an end mark it refuses, and a
## missing file comes back from the lock's copy; a real `add` keeps the project's own lines, and
## a define inside the section. Misplaced marks, in either file, stop `check`, `regen` and
## `add`. Seen to fail with each of these removed from the tool: the restore, either refusal of
## damaged marks, the look before `add` clones or its skip with --dry, the look for a section,
## the failure or the guard of the section comparison in check, the order of the two marks, and
## the section's other lines in setPathLines.
## An emptied nim.cfg (no line with more than blanks, or a byte-order mark alone) comes back
## like a missing one, with a word: when only a missing file did, `regen` and `add` took its
## lack of lines into the lock and `check` passed afterwards. Seen to fail without the
## strip, without the byte-order mark's bytes, and without the word.
## The path regressions fail if a bare tilde ends a target, `~=` stays attached to a target,
## or backslashes stop delimiting names.
## Under AddressSanitizer, returning a slice of the stripped target leaked the original
## string in the locked transitive requirement case.
## Without `run`'s leak assertion, a leak on a path where the tool is expected to fail
## passed, its exit code taken for the refusal.
## Skipping project features leaves their locked entries unrequired. Including absent project
## features makes the omitted feature case fail. Skipping unlocked direct requirements makes
## the missing direct requirement case pass.
##
## Submodules, on local repositories: fetched (nested ones too) in the clone `sync` or `add`
## has just made, never in a folder that was there, and `check` names one that is off.
## Seen to fail: without either call of fetchSubmodules or without --recursive (files
## missing); without `if fresh` in sync, or with a fetch where `add` reuses a folder (the
## user's commit left, their file overwritten); without either .gitmodules test (a git call
## more, which fails outside a repository); without the `-`, the `+` or the exit code in
## submoduleProblems (check passes, or does not name the link).
## Removing the upper bound of an xrfez dependency makes the next-minor check fail.

import std/[json, os, osproc, sequtils, strscans, strutils]

block siblingVersionBounds:
  const nimble = staticRead("../nimPDFio.nimble")
  const prefix = "requires \"https://github.com/xrfez/"
  var count = 0
  for line in nimble.splitLines:
    let requirement = line.strip
    if requirement.startsWith(prefix):
      let (matched, _, minor, patch, upper) =
        requirement.scanTuple(prefix & "$+ >= 0.$i.$i & < 0.$i.0\"$.")
      doAssert matched and upper == minor + 1 and patch >= 0,
        "xrfez dependency needs a next-minor upper bound: " & requirement
      inc count
  doAssert count >= 2, "expected xrfez requirements for nimJPEGio and nimDeflate"

type Dep = tuple[key, url, nimble: string]
  ## nimble: the package's own nimble text ("" = none)

proc git(dir: string, args: varargs[string]): string {.discardable.} =
  ## Runs git in `dir` as a test user; returns its trimmed output.
  let all =
    @["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t"] &
    @["-c", "init.defaultBranch=main"] & @args
  let (output, code) = execCmdEx("git " & all.map(quoteShell).join(" "))
  doAssert code == 0, all.join(" ") & ":\n" & output
  output.strip

proc commitFile(repo, name, text: string): string {.discardable.} =
  ## Commits `name` holding `text`, with all else that changed, in `repo` (made when it is
  ## not there); returns the commit. No line end in `text`: git may change it on Windows.
  if not dirExists(repo):
    createDir(repo)
    git(repo, "init", "-q")
  writeFile(repo / name, text)
  git(repo, "add", "-A")
  git(repo, "commit", "-q", "-m", name)
  git(repo, "rev-parse", "HEAD")

proc lockAt(root, url, commit: string) =
  ## A project in `root` that locks the package at `url`, in deps/vendor, at `commit`.
  createDir(root)
  let cfg = [
    "############# begin Atlas config section ##########", "--noNimblePath",
    "--path:\"deps/vendor\"", "############# end Atlas config section   ##########", "",
  ]
  let item = %*{"dir": "$deps/vendor", "url": url, "commit": commit, "version": ""}
  writeFile(root / "atlas.lock", $ %*{"items": {"vendor": item}, "nimcfg": cfg})
  writeFile(root / "nim.cfg", cfg.join("\n"))

type
  Tool = proc(command, root: string): (string, int)
    ## Runs the tool on the project in `root`; returns its output and exit code.
  Package = object
    ## The package vendor has the submodule csrc, which has the submodule nested.
    vendor, sources, inner: string ## the repositories
    first, second: string ## vendor's commits
    code: string
      ## the commit of csrc that `first` links; `second` links the default head

proc makePackage(base: string): Package =
  result = Package(
    vendor: base & "/vendor", sources: base & "/sources", inner: base & "/inner"
  )
  commitFile(result.inner, "n.c", "inner")
  commitFile(result.sources, "code.c", "one")
  git(result.sources, "submodule", "add", "-q", result.inner, "nested")
  result.code = commitFile(result.sources, "code.c", "one, nested")
  commitFile(result.sources, "code.c", "two")
  commitFile(result.vendor, "vendor.nimble", "")
  git(result.vendor, "submodule", "add", "-q", result.sources, "csrc")
  git(result.vendor / "csrc", "checkout", "-q", result.code)
  result.first = commitFile(result.vendor, "v", "first")
  git(result.vendor / "csrc", "checkout", "-q", "main")
  result.second = commitFile(result.vendor, "v", "second")

proc checkNames(tool: Tool, root, what: string) =
  ## `check` fails, names `what` and says what to do.
  let (o, c) = tool("check", root)
  doAssert c == 1 and what in o and "move deps/vendor aside" in o, what & ":\n" & o
  doAssert "delete" notin o, o

proc testNewClones(tool: Tool, p: Package, root: string) =
  ## `sync` at a commit that is not the default head, and `add`, with --dry and without.
  lockAt(root, p.vendor, p.first)
  let csrc = root / "deps" / "vendor" / "csrc"
  var (o, c) = tool("sync", root)
  doAssert c == 0 and readFile(csrc / "code.c") == "one, nested", o
  doAssert readFile(csrc / "nested" / "n.c") == "inner", o
  (o, c) = tool("check", root)
  doAssert c == 0, "a package just synced:\n" & o

  let added = root & "-added"
  createDir(added / "deps")
  writeFile(added / "atlas.lock", "{}")
  writeFile(added / "nim.cfg", "--path:\"src\"\n")
  (o, c) = tool("add " & quoteShell(p.vendor) & " --dry", added)
  doAssert c == 0 and toSeq(walkDir(added / "deps")).len == 0, o
  (o, c) = tool("add " & quoteShell(p.vendor), added)
  doAssert c == 0 and readFile(added / "deps/vendor/csrc/code.c") == "two", o
  doAssert readFile(added / "deps/vendor/csrc/nested/n.c") == "inner", o
  let locked = parseFile(added / "atlas.lock")["nimcfg"].getElems.mapIt(it.getStr)
  doAssert locked == readFile(added / "nim.cfg").splitLines and
    "--path:\"src\"" in locked, "the lock's copy of nim.cfg: " & $locked
  (o, c) = tool("check", added)
  doAssert c == 0, "a package just added:\n" & o

proc testExistingFolder(tool: Tool, p: Package, root: string) =
  ## In a folder that was there, what the user has in a submodule stays: a commit on no
  ## branch, and a file in an emptied one.
  lockAt(root, p.vendor, p.first)
  let vendor = root / "deps" / "vendor"
  let csrc = vendor / "csrc"
  var (o, c) = tool("sync", root)
  doAssert c == 0, o
  let mine = commitFile(csrc, "code.c", "mine")
  (o, c) = tool("sync", root)
  doAssert c == 0 and git(csrc, "rev-parse", "HEAD") == mine, o
  tool.checkNames(root, "+" & mine & " csrc")

  git(vendor, "submodule", "deinit", "-q", "-f", "csrc")
  createDir(csrc)
  writeFile(csrc / "code.c", "own")
  (o, c) = tool("sync", root)
  doAssert c == 0 and readFile(csrc / "code.c") == "own", "sync, same commit:\n" & o
  tool.checkNames(root, "-" & p.code & " csrc")
  lockAt(root, p.vendor, p.second)
  (o, c) = tool("sync", root)
  doAssert c == 0 and "moved vendor" in o, o
  doAssert readFile(csrc / "code.c") == "own", "sync, another commit:\n" & o

  writeFile(root / "atlas.lock", "{}")
  for dry in [" --dry", ""]:
    (o, c) = tool("add " & quoteShell(p.vendor) & dry, root)
    doAssert c == 0 and "reuse deps/vendor" in o, o
    doAssert readFile(csrc / "code.c") == "own", "add" & dry & ", reused:\n" & o
  tool.checkNames(root, " csrc")

  # A link that .gitmodules does not know: git cannot tell, so check does not pass.
  git(vendor, "update-index", "--add", "--cacheinfo", "160000," & p.code & ",lost")
  tool.checkNames(root, "lost")

proc testNoSubmodules(tool: Tool, p: Package, root: string) =
  ## A package without submodules costs no git call more.
  lockAt(root, p.inner, git(p.inner, "rev-parse", "HEAD"))
  let trace = root & "-trace"
  putEnv("GIT_TRACE", trace)
  let (syncOut, syncCode) = tool("sync", root)
  let (checkOut, checkCode) = tool("check", root)
  delEnv("GIT_TRACE")
  doAssert syncCode == 0 and checkCode == 0, syncOut & checkOut
  let calls = readFile(trace)
  doAssert "clone" in calls and "submodule" notin calls, calls

proc testFailedFetch(tool: Tool, p: Package, root: string) =
  ## Submodules that cannot be fetched: `add` leaves nothing; `sync` fails, and `check`
  ## names what its clone lacks.
  moveDir(p.sources, p.sources & "-gone")
  createDir(root / "deps")
  writeFile(root / "atlas.lock", "{}")
  var (o, c) = tool("add " & quoteShell(p.vendor), root)
  doAssert c == 1 and "nothing was changed" in o, o
  doAssert toSeq(walkDir(root / "deps")).len == 0, "a failed add left its clone"
  lockAt(root, p.vendor, p.first)
  (o, c) = tool("sync", root)
  doAssert c == 1 and "submodule update" in o, o
  tool.checkNames(root, "-" & p.code & " csrc")

proc testUnmarkedCfg(tool: Tool, root: string) =
  ## A lock whose copy of nim.cfg has no Atlas section is refused; both files stay.
  createDir(root)
  let cfg = "--define:ours\n"
  let lock = $ %*{"items": {}, "nimcfg": cfg.splitLines}
  writeFile(root / "nim.cfg", cfg)
  writeFile(root / "atlas.lock", lock)
  for command in ["regen", "check", "add " & quoteShell(root & "-none")]:
    let (o, c) = tool(command, root)
    doAssert c == 1 and "has no Atlas section" in o, command & ":\n" & o
    doAssert readFile(root / "nim.cfg") == cfg and readFile(root / "atlas.lock") == lock,
      command & " wrote a file"
  removeFile(root / "nim.cfg")
  let (o, c) = tool("regen", root)
  doAssert c == 1 and not fileExists(root / "nim.cfg"), "restored it:\n" & o

proc main() =
  let fx = getTempDir() / "nimPDFio-tdeps-" & $getCurrentProcessId()
  removeDir(fx)
  createDir(fx)
  let tool = fx / "deps".addFileExt(ExeExt)
  let src = currentSourcePath().parentDir.parentDir / "tools" / "deps.nim"
  # Built as the tester builds the tests (its --flags), in a cache of its own.
  let (cout, ccode) = execCmdEx(
    quoteShell(getCurrentCompilerExe()) & " c --hints:off --warnings:off " &
      getEnv("NIM_TEST_FLAGS") & " --nimcache:" & quoteShell(fx / "cache") & " -o:" &
      quoteShell(tool) & " " & quoteShell(src)
  )
  doAssert ccode == 0, cout
  var n = 0
  const
    beginMark = "############# begin Atlas config section ##########"
    endMark = "############# end Atlas config section   ##########"
    emptySection = @[beginMark, "--noNimblePath", endMark, ""]

  proc run(args: string): (string, int) =
    result = execCmdEx(quoteShell(tool) & " " & args)
    # LeakSanitizer can exit with the same code as an expected command failure.
    doAssert "LeakSanitizer: detected memory leaks" notin result[0], result[0]

  # A project whose nim.cfg, paths and nimble copy agree with its lock, so only `requires`
  # can make check fail. Returns check's output and exit code.
  proc check(
      nimble: string,
      deps: seq[Dep],
      keepNimble = true,
      nimbleName = "proj.nimble",
      commit = "0".repeat(40),
      unused = "",
  ): (string, int) =
    inc n
    let root = fx / ("p" & $n)
    var cfg = @["############# begin Atlas config section ##########", "--noNimblePath"]
    let items = newJObject()
    for d in deps:
      createDir(root / "deps" / d.key)
      if d.nimble.len > 0:
        writeFile(root / "deps" / d.key / d.key & ".nimble", d.nimble)
      items[d.key] =
        %*{"dir": "$deps/" & d.key, "url": d.url, "commit": commit, "version": ""}
      cfg.add "--path:\"deps/" & d.key & "\""
    cfg.add ["############# end Atlas config section   ##########", ""]
    createDir(root)
    let lock = %*{
      "items": items,
      "nimcfg": cfg,
      "nimbleFile": {"filename": "proj.nimble", "content": nimble.split('\n')},
    }
    writeFile(root / "atlas.lock", lock.pretty)
    writeFile(root / "nim.cfg", cfg.join("\n"))
    if keepNimble:
      writeFile(root / nimbleName, nimble)
    if unused.len > 0:
      writeFile(root / "deps.unused", unused)
    run("check --root:" & quoteShell(root))

  const winim = "https://github.com/khchen/winim"
  let child: Dep = ("child", "https://github.com/a/child", "")
  try:
    var (o, c) = check(
      "requires \"nim >= 2.0\"\nrequires \"" & winim & " >= 3.9\"\n",
      @[("winim", winim, "requires \"child\"\n"), child],
    )
    doAssert c == 0, "a locked transitive requirement:\n" & o

    block wholeCfg:
      let root = fx / ("p" & $n)
      let section = readFile(root / "nim.cfg")
      let whole = "# ours\n--path:\"src\"\n\n" & section & "\n--define:after\n"
      writeFile(root / "nim.cfg", whole)
      (o, c) = run("check --root:" & quoteShell(root))
      doAssert c == 1 and "outside the Atlas section" in o and
        "`atlas rep` would put the lock's lines in nim.cfg's place" in o and
        "`nim r tools/deps.nim regen` takes nim.cfg's into the lock" in o,
        "lines the lock does not have:\n" & o
      (o, c) = run("regen --root:" & quoteShell(root))
      doAssert c == 0 and readFile(root / "nim.cfg") == whole,
        "regen changed the project's own lines:\n" & o
      var locked: seq[string]
      for line in parseFile(root / "atlas.lock")["nimcfg"]:
        locked.add line.getStr
      doAssert locked.join("\n") == whole, "the lock's copy: " & $locked
      (o, c) = run("check --root:" & quoteShell(root))
      doAssert c == 0, "check after regen:\n" & o

      # nim.cfg gone: the lock's copy comes back, the project's own lines with it.
      let lockText = readFile(root / "atlas.lock")
      removeFile(root / "nim.cfg")
      (o, c) = run("regen --root:" & quoteShell(root))
      doAssert c == 0 and readFile(root / "nim.cfg") == whole,
        "a missing nim.cfg was not restored:\n" & o
      doAssert readFile(root / "atlas.lock") == lockText, "regen changed the lock"

      # nim.cfg emptied (a write cut short, an editor's empty save): as when it is gone.
      for emptied in ["", " \n\t\n", "\n\n", "\r\n\r\n", "\xEF\xBB\xBF", "\r\r"]:
        writeFile(root / "nim.cfg", emptied)
        (o, c) = run("check --root:" & quoteShell(root))
        doAssert c == 1 and "fix: deps regen" in o,
          "check of an emptied nim.cfg, " & emptied.escape & ":\n" & o
        (o, c) = run("regen --root:" & quoteShell(root))
        doAssert c == 0 and readFile(root / "nim.cfg") == whole,
          "an emptied nim.cfg was not restored, " & emptied.escape & ":\n" & o
        doAssert "nim.cfg was missing or empty" in o, "restored without a word:\n" & o
        doAssert readFile(root / "atlas.lock") == lockText,
          "regen took an emptied nim.cfg into the lock, " & emptied.escape

      # No end mark: what is the project's own cannot be told; nothing is written.
      let cut =
        whole.replace("############# end Atlas config section   ##########\n", "")
      writeFile(root / "nim.cfg", cut)
      (o, c) = run("regen --root:" & quoteShell(root))
      doAssert c == 1 and "has Atlas marks at line 4." in o,
        "regen took a damaged nim.cfg:\n" & o
      doAssert readFile(root / "nim.cfg") == cut and
        readFile(root / "atlas.lock") == lockText, "a refused regen wrote something"
      writeFile(root / "nim.cfg", whole)

    (o, c) =
      check("requires \"winim\"\n", @[("winim", winim, "requires \"child >= 1\"\n")])
    doAssert c == 1 and "winim" in o and "child" in o,
      "an unlocked transitive requirement:\n" & o

    (o, c) = check("requires \"winim\", \"missing\"\n", @[("winim", winim, "")])
    doAssert c == 1 and "missing" in o, "an unlocked direct requirement:\n" & o

    (o, c) = check("requires \"winim\"\n", @[("winim", winim, ""), child])
    doAssert c == 1 and "child" in o, "an entry nothing requires:\n" & o

    (o, c) = check(
      "requires \"https://github.com/other-owner/winim\"\n", @[("winim", winim, "")]
    )
    doAssert c == 1 and "other-owner" in o,
      "another owner's URL matched the lock:\n" & o

    (o, c) =
      check("requires \"git@github.com:KHCHEN/winim.git\"\n", @[("winim", winim, "")])
    doAssert c == 0, "the ssh form of the locked URL:\n" & o

    (o, c) = check(
      "requires \"winim\"\nfeature \"extras\":\n  requires \"child\"\n\n" &
        "task t, \"\":\n  discard\n",
      @[("winim", winim, "feature \"x\":\n  requires \"y\"\n")],
    )
    doAssert c == 0, "an unselected feature's requirement counted:\n" & o

    let rootFeature = "feature \"extras\":\n  requires \"child\"\n"
    let featureChild: Dep = (child.key, child.url, "requires \"winim\"\n")
    (o, c) = check(rootFeature, @[featureChild, ("winim", winim, "")])
    doAssert c == 0, "a project feature's locked requirement and its dependency:\n" & o

    (o, c) = check(rootFeature, @[featureChild])
    doAssert c == 1 and
      "child (child.nimble) requires winim but the lock has no winim" in o,
      "a project feature's locked requirement was skipped:\n" & o

    (o, c) =
      check("requires \"winim\" # previously \"oldpkg\"\n", @[("winim", winim, "")])
    doAssert c == 0, "a comment read as a requirement:\n" & o

    (o, c) = check("requires \"winim#head\"\n", @[("winim", winim, "")])
    doAssert c == 0, "a # inside the string:\n" & o

    (o, c) = check("requires \"winim\"\n", @[("winim", winim, "")], keepNimble = false)
    doAssert c == 1 and "proj.nimble" in o,
      "a missing nimble file the lock records:\n" & o

    (o, c) = check(
      "requires \"winim\"\n", @[("winim", winim, "")], nimbleName = "other.nimble"
    )
    doAssert c == 1 and "proj.nimble" in o,
      "another nimble file stood in for the recorded one:\n" & o

    let extras = "feature \"extras\":\n  requires \"child\"\n"
    (o, c) = check("requires \"winim >= 3.9 [extras]\"\n", @[("winim", winim, extras)])
    doAssert c == 1 and "child" in o,
      "a selected feature's requirement was skipped:\n" & o
    (o, c) =
      check("requires \"winim >= 3.9 [extras]\"\n", @[("winim", winim, extras), child])
    doAssert c == 0, "a selected feature's locked requirement:\n" & o

    (o, c) = check(
      "requires \"winim\",\n  # a note\n\n  \"missing\"\n", @[("winim", winim, "")]
    )
    doAssert c == 1 and "missing" in o, "a comment line ended a requires list:\n" & o
    (o, c) = check(
      "requires(\n  \"winim\", # a note\n  \"missing\"\n)\n", @[("winim", winim, "")]
    )
    doAssert c == 1 and "missing" in o, "a parenthesised list:\n" & o
    (o, c) = check(
      "#[\nrequires \"obsolete\"\n]#\nrequires \"winim\"\n", @[("winim", winim, "")]
    )
    doAssert c == 0, "a requirement inside a block comment counted:\n" & o

    (o, c) = check("requires \"gh:other-owner/winim\"\n", @[("winim", winim, "")])
    doAssert c == 1 and "other-owner" in o, "a forge alias lost its owner:\n" & o
    (o, c) = check("requires \"gh:khchen/winim >= 3.9\"\n", @[("winim", winim, "")])
    doAssert c == 0, "the forge alias of the locked URL:\n" & o

    (o, c) = check(
      "requires \"winim\", \"https://github.com/other-owner/nim\"\n",
      @[("winim", winim, "")],
    )
    doAssert c == 1 and "other-owner/nim" in o,
      "a repository called nim passed as the compiler:\n" & o

    (o, c) =
      check("requires \"winim#" & "1".repeat(40) & "\"\n", @[("winim", winim, "")])
    doAssert c == 1 and "1".repeat(40) in o,
      "a commit pin other than the locked one:\n" & o
    (o, c) = check(
      "requires \"winim#" & "a".repeat(40) & "\"\n",
      @[("winim", winim, "")],
      commit = "A".repeat(40),
    )
    doAssert c == 0, "a commit pin of the locked commit:\n" & o

    # deps.unused: a locked package's requirement the project never builds.
    let gui = "requires \"child\", \"glfw\", \"https://github.com/x/vulkan\"\n"
    (o, c) = check(
      "requires \"winim\"\n",
      @[("winim", winim, gui), child],
      unused =
        "# backends\nwinim glfw   # SDL only\nwinim https://github.com/x/vulkan.git\n",
    )
    doAssert c == 0 and "2 requirement(s)" in o,
      "deps.unused excuses a locked package's requirements:\n" & o
    (o, c) = check(
      "requires \"winim\"\n", @[("winim", winim, gui), child], unused = "winim glfw\n"
    )
    doAssert c == 1 and "vulkan" in o and "deps.unused" in o,
      "only the listed requirement is excused:\n" & o
    (o, c) = check(
      "requires \"winim\", \"glfw\"\n", @[("winim", winim, "")], unused = "proj glfw\n"
    )
    doAssert c == 1 and "proj.nimble requires" in o,
      "the project's own requirement is never excused:\n" & o
    (o, c) =
      check("requires \"winim\"\n", @[("winim", winim, "")], unused = "winim glfw\n")
    doAssert c == 1 and "line 1" in o, "a stale deps.unused line:\n" & o
    (o, c) = check(
      "requires \"winim\"\n",
      @[("winim", winim, "requires \"child\"\n"), child],
      unused = "winim child\n",
    )
    doAssert c == 1 and "in the lock after all" in o,
      "a listed requirement that is locked:\n" & o
    (o, c) = check("requires \"winim\"\n", @[("winim", winim, "")], unused = "winim\n")
    doAssert c == 1 and "want" in o, "a malformed deps.unused line:\n" & o

    # add: a package a/foo that requires b/foo is not "in the lock" because of its own name.
    let repo = fx / "RUNNER~1" / "foo"
    createDir(repo)
    writeFile(repo / "foo.nimble", "requires \"https://github.com/b/foo\"\n")
    let git =
      "git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -C " &
      quoteShell(repo)
    for cmd in [" init -q", " add -A", " commit -q -m x"]:
      let (gout, gcode) = execCmdEx(git & cmd)
      doAssert gcode == 0, gout
    discard check("", @[])
    let addRoot = fx / ("p" & $n)
    (o, c) = run("add " & quoteShell(repo) & " --dry --root:" & quoteShell(addRoot))
    doAssert " -> deps/foo," in o, "add cut the path at RUNNER~1:\n" & o
    doAssert c == 0 and "NOT IN THE LOCK" in o,
      "add counted b/foo as the package itself:\n" & o

    discard check("", @[("foo", "https://github.com/a/foo", ""), ("foo~", "", "")])
    let root = fx / ("p" & $n)
    createDir(root / "deps" / "occupied")
    writeFile(root / "deps" / "occupied" / "keep", "")
    for target in [
      "https://github.com/a/foo", "gh:a/foo", "/home/a/foo", r"C:\Users\a\foo",
      r"C:\Users\RUNNER~1\foo", "C:\\Users\\a\\foo\\",
    ]:
      for suffix in ["", "~= 1.2", " ~= 1.2", ">= 1.0", " >= 1.0", "#head", " #head"]:
        let req = target & suffix
        (o, c) = run(
          "add " & quoteShell(req) & " --dry --dir:occupied --root:" & quoteShell(root)
        )
        doAssert c != 0 and "foo is already in the lock" in o,
          "add did not find the locked package for " & req & ":\n" & o
    (o, c) = run(
      "add " & quoteShell(r"C:\Users\a\foo~") & " --dry --dir:occupied --root:" &
        quoteShell(root)
    )
    doAssert c != 0 and "foo~ is already in the lock" in o,
      "add did not keep the trailing tilde:\n" & o

    # A real add, with nim.cfg there, gone and emptied: the project's own lines stay in both
    # files.
    for state in ["there", "gone", "emptied"]:
      discard check("", @[])
      let root = fx / ("p" & $n)
      let own = "--path:\"src\"\n"
      let define = "--define:\"feature.foo.x\""
      writeFile(
        root / "nim.cfg",
        own & readFile(root / "nim.cfg").replace(endMark, define & "\n" & endMark),
      )
      let given = parseFile(root / "atlas.lock")
      given["nimcfg"] = %readFile(root / "nim.cfg").split("\n")
      writeFile(root / "atlas.lock", given.pretty(2))
      (o, c) = run("regen --root:" & quoteShell(root))
      doAssert c == 0, o
      if state == "gone":
        removeFile(root / "nim.cfg")
      elif state == "emptied":
        writeFile(root / "nim.cfg", "")
      (o, c) = run("add " & quoteShell(repo) & " --root:" & quoteShell(root))
      doAssert c == 0, "add:\n" & o
      let cfg = readFile(root / "nim.cfg")
      doAssert cfg.startsWith(own) and "--path:\"deps/foo\"" in cfg,
        "add, nim.cfg " & state & ":\n" & cfg
      doAssert cfg.count(define) == 1, "add lost the section's define:\n" & cfg
      var locked: seq[string]
      for line in parseFile(root / "atlas.lock")["nimcfg"]:
        locked.add line.getStr
      doAssert locked.join("\n") == cfg, "the lock's copy after add: " & $locked

    block atlasMarks:
      const
        own = "--path:\"src\""
        fileMarks = "nim.cfg has Atlas marks at "
        lockMarks = "atlas.lock's nimcfg has Atlas marks at "
        rule =
          "Expected no Atlas marks or exactly one begin mark followed by one end mark."
      for (cfg, locked, fault) in [
        (@[beginMark, own], emptySection, fileMarks & "line 1"),
        (@[endMark, own, beginMark], emptySection, fileMarks & "line 1, line 3"),
        (
          @[endMark, own] & emptySection,
          emptySection,
          fileMarks & "line 1, line 3, line 5",
        ),
        (
          @[beginMark, own] & emptySection,
          emptySection,
          fileMarks & "line 1, line 3, line 5",
        ),
        (
          emptySection & @[beginMark],
          emptySection,
          fileMarks & "line 1, line 3, line 5",
        ),
        (@[own, endMark], emptySection, fileMarks & "line 2"),
        (
          emptySection & emptySection,
          emptySection,
          fileMarks & "line 1, line 3, line 5, line 7",
        ),
        (emptySection, @[own, beginMark], lockMarks & "line 2"),
        (
          emptySection,
          @[beginMark] & emptySection,
          lockMarks & "line 1, line 2, line 4",
        ),
      ]:
        discard check("", @[])
        let root = fx / ("p" & $n)
        let lock = parseFile(root / "atlas.lock")
        lock["nimcfg"] = %locked
        let lockText = lock.pretty
        let cfgText = cfg.join("\n")
        writeFile(root / "atlas.lock", lockText)
        writeFile(root / "nim.cfg", cfgText)
        for cmd in ["check", "regen", "add " & quoteShell(repo)]:
          (o, c) = run(cmd & " --root:" & quoteShell(root))
          doAssert c == 1 and (fault & ". " & rule) in o,
            cmd & " missed " & fault & ":\n" & o
          doAssert "fix: deps regen" notin o, "check suggested a refused regen:\n" & o
          doAssert readFile(root / "nim.cfg") == cfgText and
            readFile(root / "atlas.lock") == lockText, cmd & " changed a file"
          doAssert not dirExists(root / "deps" / "foo"), "a refused add left deps/foo"
        (o, c) = run("add " & quoteShell(repo) & " --dry --root:" & quoteShell(root))
        doAssert c == 0, "a dry add of a damaged project:\n" & o

      discard check("", @[])
      let root = fx / ("p" & $n)
      let lock = parseFile(root / "atlas.lock")
      lock["nimcfg"] = %*[own, beginMark]
      writeFile(root / "atlas.lock", lock.pretty)
      writeFile(root / "nim.cfg", endMark)
      (o, c) = run("check --root:" & quoteShell(root))
      doAssert c == 1 and (fileMarks & "line 1") in o and (lockMarks & "line 2") in o,
        "check missed one of two faults:\n" & o
      (o, c) = run("regen --root:" & quoteShell(root))
      doAssert c == 1 and (lockMarks & "line 2") in o,
        "regen missed the lock fault:\n" & o
      removeFile(root / "nim.cfg")
      (o, c) = run("regen --root:" & quoteShell(root))
      doAssert c == 1 and not fileExists(root / "nim.cfg"),
        "restored a damaged copy:\n" & o

    # Submodules: git refuses local ones unless told, and then has no network either.
    putEnv("GIT_ALLOW_PROTOCOL", "file")
    let onProject: Tool = proc(command, root: string): (string, int) =
      run(command & " --root:" & quoteShell(root))
    let package = makePackage(fx.replace('\\', '/') & "/sub")
    testNewClones(onProject, package, fx / "new")
    testExistingFolder(onProject, package, fx / "existing")
    testNoSubmodules(onProject, package, fx.replace('\\', '/') & "/plain")
    testFailedFetch(onProject, package, fx / "failed")
    testUnmarkedCfg(onProject, fx / "unmarked")
  finally:
    removeDir(fx)

main()
