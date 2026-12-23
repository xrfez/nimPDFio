## With the public entry module still on the scaffold, `toPdf` fails to compile.

import std/assertions
import nimPDFio

proc main*() =
  let value = toPdf(42)
  doAssert value.kind == pkInt
  doAssert value.intVal == 42

when isMainModule:
  main()
