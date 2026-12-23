## The package's public entry point compiles and answers.

import nimPDFio

proc main*() =
  doAssert greeting("Nim") == "Hello, Nim"

when isMainModule:
  main()
