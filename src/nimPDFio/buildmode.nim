## Checks the compiler configuration before loading the PDF modules.

when not (defined(c) or defined(cpp)):
  {.error: "nimPDFio builds with C or C++, not JavaScript.".}
elif not (
  compileOption("mm", "orc") or compileOption("mm", "arc") or
  compileOption("mm", "atomicArc")
):
  {.error: "nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc.".}
