## The compiler switches for a program that a test writes and compiles outside tests/, where
## tests/config.nims does not reach.

import std/os

const
  Root = currentSourcePath().parentDir.parentDir
  # Both lists are kept by hand: tbuildmodes fails unless together they are the lock's paths.
  InstalledPaths* = [
    "deps/checksums/src", "deps/nimcrypto", "deps/nimdeflate/src", "deps/nimjpegio/src"
  ] ## The paths of the packages that the plain `requires` of nimPDFio.nimble name.
  SignaturesPaths* = ["deps/bearssl"]
    ## The path of the package that only its `feature "signatures"` names.

proc compilerPaths*(signatures = false): seq[string] =
  ## Gives the switches with which a program finds this library and the packages an install
  ## of it brings; with `signatures`, the package of that feature too. It finds neither an
  ## installed package nor a nim.cfg of a folder above it.
  result = @["--skipParentCfg:on", "--noNimblePath", "--path:" & Root / "src"]
  for dir in InstalledPaths:
    result.add "--path:" & Root / dir
  if signatures:
    for dir in SignaturesPaths:
      result.add "--path:" & Root / dir
