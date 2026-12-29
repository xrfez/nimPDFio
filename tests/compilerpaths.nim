## The compiler switches for a program that a test writes and compiles outside tests/, where
## tests/config.nims does not reach.

import std/[json, os, sequtils, strutils]
import ../tools/deps

const Root = currentSourcePath().parentDir.parentDir

proc packagesLeftOut*(
    requirements: openArray[Requirement], features: openArray[string]
): seq[string] =
  ## Gives the packages named only by features not among `features`. A package a plain
  ## `requires` names is never among them, also when a feature names it too.
  var plain: seq[string]
  for requirement in requirements:
    if requirement.feature.len == 0:
      plain.add packageOf(requirement.text)
  for requirement in requirements:
    if requirement.feature.len > 0 and requirement.feature notin features:
      let name = packageOf(requirement.text)
      if name notin plain:
        result.add name

proc foldersLeftOut(lock: JsonNode, features: openArray[string]): seq[string] =
  ## The folders, each ending in `/`, of the locked packages that nimPDFio.nimble requires
  ## only in features not among `features`.
  let others = packagesLeftOut(requirementsOf(Root / "nimPDFio.nimble"), features)
  for _, item in lock["items"]:
    if packageOf(item["url"].getStr) in others:
      result.add item["dir"].getStr.replace("$deps", "deps") & "/"

proc compilerPaths*(features: openArray[string] = []): seq[string] =
  ## Gives the switches with which a program finds this library and what an install of it
  ## brings: the packages of its plain `requires`, and those of `features`, each where
  ## atlas.lock has it. A package a plain `requires` names is included even when a feature
  ## names it too. It finds neither an installed package nor a nim.cfg of a folder above it.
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
