## The compiler switches for a program that a test writes and compiles outside tests/, where
## tests/config.nims does not reach.

import std/[json, os, strutils]

const Root = currentSourcePath().parentDir.parentDir

proc compilerPaths*(): seq[string] =
  ## Gives the switches with which a program finds this library and the dependencies of
  ## atlas.lock, and neither an installed package nor a nim.cfg of a folder above it.
  # Not from nim.cfg: `atlas rep` writes that file anew, without its src line.
  result = @["--skipParentCfg:on", "--noNimblePath", "--path:" & Root / "src"]
  for line in parseFile(Root / "atlas.lock")["nimcfg"]:
    let text = line.getStr
    if text.startsWith("--path:"):
      result.add "--path:" & Root / text["--path:".len .. ^1].strip(chars = {'"'})
