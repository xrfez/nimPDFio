## Guard test: contrib/devcontainer, the container for people who use this repository, keeps up with
## CI, whose job `container` builds the image and runs the suite in it. Each guard, and the change
## that was seen to break it:
## - ci.yml and the Dockerfile use the same nph: another `ARG NPH_VERSION`.
## - ci.yml and the Dockerfile use the same Nim: NIM_VERSION, NIM_NIGHTLY and the three
##   NIM_SHA256_ values differ between ci.yml's `env:` and the Dockerfile's `ARG`s: one digit
##   changed in either.
## - Each checksum of Nim is 64 hexadecimal digits in both files: one digit added to one of them.
## - Nim comes from the same addresses in both files: nim-lang.org, then the nightlies on GitHub,
##   for Linux x64, Linux arm64 and Windows x64: one character changed in any of them, in either.
## - The Dockerfile has every system package CI installs: mupdf-tools taken out of it. (A line of
##   ci.yml that ends in `# container: not needed` is left out: a job the container does not do.)
## - The Dockerfile has fontconfig and openssl, which tests look for and CI's machines come with:
##   each taken out of it.
## - The folder's README names the Dockerfile's Nim: another version in that README.
## - The root README links to the folder's README: the link taken out.
## - CI builds the image: the job's `docker build` line taken out of ci.yml.
## - Checking the raw line makes build_line miss a trailing comment and count a commented command.
## - Searching whole text makes commented_pin and commented_download count names in comments.
## - ci.yml takes Nim from its `env:` block alone: `setup-nim-action` or `nim-version:` added to it.
## - ci.yml has one line `NIM_VERSION:`: a second one added.
## - Each get() of Nim, in ci.yml and in the Dockerfile, has one `sha256sum --check --strict -
##   && return 0` line: one such line taken out of ci.yml.

import std/[assertions, os, sequtils, strutils]

proc page(path: string): string =
  ## The file with LF line ends, whatever the checkout made of them.
  readFile(path).replace("\r\n", "\n")

proc setting(text, start: string): string =
  ## What follows `start` on the first line that begins with it, without quotes; else "".
  result = ""
  for line in text.splitLines:
    if line.startsWith(start):
      result = line[start.len .. ^1].strip(chars = {' ', '\'', '"'})
      break

proc addresses(text: string): seq[string] =
  ## The quoted addresses `text` gets an archive of Nim from, in their order.
  result = @[]
  for part in text.split('"'):
    if part.startsWith("https://") and "/nim-${NIM_VERSION}" in part:
      result.add part

proc wrongSize(text: string): seq[string] =
  ## The lines of `text` that set a `NIM_..SHA256..` value which is not 64 hexadecimal digits.
  result = @[]
  for line in text.splitLines:
    let words = line.strip.multiReplace(("ARG ", ""), (": ", "=")).split('=')
    if words[0].startsWith("NIM_") and "SHA256" in words[0] and words.len == 2:
      if words[1].len != 64 or not words[1].allCharsInSet(HexDigits):
        result.add line.strip

proc linesStarting(text, start: string): int =
  ## The lines of `text` that begin with `start` once their leading spaces are left out.
  result = 0
  for line in text.splitLines:
    if line.strip(leading = true, trailing = false).startsWith(start):
      inc result

proc installed(text: string): seq[string] =
  ## The packages of every `apt-get install` and `apt install` in `text`, with options before or
  ## after `install`, continuation lines included and comments left out.
  for line in text.replace("\\\n", " ").splitLines:
    if "# container: not needed" in line:
      continue
    for command in line.multiReplace(("&&", ";"), ("|", ";")).split(';'):
      var manager, install = false
      for word in command.splitWhitespace:
        if word.startsWith("#"):
          break
        elif install and not word.startsWith("-"):
          result.add word
        elif word in ["apt", "apt-get"]:
          manager = true
        elif manager and word == "install":
          install = true

proc buildsContainer(ci: string): bool =
  for line in ci.splitLines:
    let command = line.split('#', maxsplit = 1)[0].strip
    if "docker build " in command:
      if command.endsWith(" contrib/devcontainer"):
        return true

block build_line:
  const Build = "docker build -t nimpdfio-dev contrib/devcontainer"
  let found = buildsContainer("      - run: " & Build & " # builds the image")
  let comment = buildsContainer("      - run: echo skipped # " & Build)
  let wholeComment = buildsContainer("      # - run: " & Build)
  doAssert (found, comment, wholeComment) == (true, false, false),
    "expected a build with a trailing comment and no builds in comments, got " &
      $(found, comment, wholeComment)

func activeLines(text: string): string =
  for line in text.splitLines:
    if not line.strip(leading = true, trailing = false).startsWith("#"):
      result.add line & "\n"

proc checkNimPin(text: string) =
  let ci = text.activeLines
  doAssert "setup-nim-action" notin ci and "nim-version:" notin ci,
    "ci.yml pins Nim in setup-nim-action or nim-version:, not in its env: block"

proc checkDownloads(source: string) =
  let text = source.activeLines
  const Check = "sha256sum --check --strict - && return 0"
  let gets = text.count("get() {")
  doAssert gets > 0 and text.count(Check) == gets,
    "each get() of Nim needs one `" & Check & "`, got " & $text.count(Check) & " for " &
      $gets & " get()"

block commented_pin:
  checkNimPin("  # setup-nim-action used to read nim-version:\n")

block commented_download:
  checkDownloads("  # get() {\nget() {\nsha256sum --check --strict - && return 0\n}\n")

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = page(folder / "Dockerfile")
  let ci = page(root / ".github" / "workflows" / "ci.yml")

  let
    nim = dockerfile.setting("ARG NIM_VERSION=")
    nph = dockerfile.setting("ARG NPH_VERSION=")
  doAssert nim.len > 0, "the Dockerfile has no ARG NIM_VERSION"
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"

  for text in [dockerfile, ci]:
    doAssert text.wrongSize.len == 0, "not a SHA-256: " & text.wrongSize.join(", ")
  checkNimPin(ci)
  doAssert ci.linesStarting("NIM_VERSION:") == 1,
    "ci.yml has " & $ci.linesStarting("NIM_VERSION:") &
      " lines NIM_VERSION:, expected one"
  for text in [dockerfile, ci]:
    checkDownloads(text)
  for name in [
    "NIM_VERSION", "NIM_NIGHTLY", "NIM_SHA256_LINUX_X64", "NIM_SHA256_LINUX_ARM64",
    "NIM_SHA256_WINDOWS_X64",
  ]:
    let
      here = dockerfile.setting("ARG " & name & "=")
      used = ci.setting("  " & name & ": ")
    doAssert here.len > 0, "the Dockerfile has no ARG " & name
    doAssert used == here, name & ": ci.yml has " & used & ", the Dockerfile " & here
  # Windows takes its archive from the same two places, under a name of its own at each.
  let linux = dockerfile.addresses
  doAssert linux.len == 2, "the Dockerfile does not name two places for Nim"
  let expected =
    linux &
    @[
      linux[0].replace("-${a}.tar.xz", "_x64.zip"),
      linux[1].replace("-${a}.tar.xz", "-windows_x64.zip"),
    ]
  # Two Linux jobs in ci.yml name the same two places again.
  doAssert ci.addresses.deduplicate == expected,
    "ci.yml gets Nim from " & $ci.addresses & ", the Dockerfile from " & $linux

  let there = dockerfile.installed
  for package in ci.installed:
    doAssert package in there, "CI installs " & package & ", the Dockerfile does not"
  for (program, package) in [("fc-match", "fontconfig"), ("openssl", "openssl")]:
    doAssert package in there, "the Dockerfile lacks " & package & " for " & program

  doAssert nim in readFile(folder / "README.md"),
    "contrib/devcontainer/README.md does not name Nim " & nim
  doAssert "contrib/devcontainer/README.md" in page(root / "README.md"),
    "README.md does not link to contrib/devcontainer/README.md"
  doAssert buildsContainer(ci),
    "no job of ci.yml runs `docker build` on contrib/devcontainer"

main()
