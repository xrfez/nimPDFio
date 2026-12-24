## Guard test: contrib/devcontainer, the container for people who use this repository, keeps up with
## CI, whose job `container` builds the image and runs the suite in it. Each guard, and the change
## that was seen to break it:
## - ci.yml and the Dockerfile use the same nph: another `ARG NPH_VERSION`.
## - ci.yml and the Dockerfile use the same Nim: another `ARG NIM_VERSION`.
## - The Dockerfile has every system package CI installs: mupdf-tools taken out of it. (A line of
##   ci.yml that ends in `# container: not needed` is left out: a job the container does not do.)
## - The Dockerfile has fontconfig and openssl, which tests look for and CI's machines come with:
##   each taken out of it.
## - The folder's README names the Dockerfile's Nim: another version in that README.
## - The root README links to the folder's README: the link taken out.
## - CI builds the image: the job's `docker build` line taken out of ci.yml.
## - Checking the raw line makes build_line miss a trailing comment and count a commented command.

import std/[assertions, os, strutils]

proc page(path: string): string =
  ## The file with LF line ends, whatever the checkout made of them.
  readFile(path).replace("\r\n", "\n")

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

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = page(folder / "Dockerfile")
  let ci = page(root / ".github" / "workflows" / "ci.yml")

  var nim, nph = ""
  for line in dockerfile.splitLines:
    if line.startsWith("ARG NIM_VERSION="):
      nim = line.split('=')[1].strip
    elif line.startsWith("ARG NPH_VERSION="):
      nph = line.split('=')[1].strip
  doAssert nim.len > 0, "the Dockerfile has no ARG NIM_VERSION"
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"
  var seen = 0
  for line in ci.splitLines:
    let at = line.find("nim-version:")
    if at >= 0:
      let version =
        line[at + "nim-version:".len .. ^1].strip(chars = {' ', '\'', '"', '}'})
      doAssert version == nim, "ci.yml uses Nim " & version & ", the Dockerfile " & nim
      inc seen
  doAssert seen > 0, "ci.yml names no nim-version"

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
