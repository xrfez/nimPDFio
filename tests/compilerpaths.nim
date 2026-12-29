## The compiler switches for a program that a test writes and compiles outside tests/, where
## tests/config.nims does not reach.

import std/[json, os, sequtils, strutils]
import ../tools/deps

const Root = currentSourcePath().parentDir.parentDir

proc foldersLeftOut(lock: JsonNode, features: openArray[string]): seq[string] =
  ## The folders, each ending in `/`, of the locked packages that nimPDFio.nimble requires
  ## only in features not among `features`.
  var others: seq[string]
  for requirement in requirementsOf(Root / "nimPDFio.nimble"):
    if requirement.feature.len > 0 and requirement.feature notin features:
      others.add packageOf(requirement.text)
  for _, item in lock["items"]:
    if packageOf(item["url"].getStr) in others:
      result.add item["dir"].getStr.replace("$deps", "deps") & "/"

proc compilerPaths*(features: openArray[string] = []): seq[string] =
  ## Gives the switches with which a program finds this library and what an install of it
  ## brings: the packages of its plain `requires`, and those of `features`, each where
  ## atlas.lock has it. It finds neither an installed package nor a nim.cfg of a folder
  ## above it.
  let lock = parseFile(Root / "atlas.lock")
  let leftOut = foldersLeftOut(lock, features)
  # Not nim.cfg: it has the path of every locked package.
  result = @["--skipParentCfg:on", "--noNimblePath", "--path:" & Root / "src"]
  for line in lock["nimcfg"]:
    let text = line.getStr
    if text.startsWith("--path:"):
      let dir = text["--path:".len .. ^1].strip(chars = {'"'})
      if not leftOut.anyIt((dir & "/").startsWith(it)):
        result.add "--path:" & Root / dir
