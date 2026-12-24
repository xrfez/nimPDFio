# Checks the compiler configuration before loading the PDF modules.

when defined(js):
  {.error: "nimPDFio builds with C or C++, not JavaScript.".}
# The VM of `nim e` reports no memory manager, so the check cannot see one there.
elif not (
  defined(nimscript) or compileOption("mm", "orc") or compileOption("mm", "arc") or
  compileOption("mm", "atomicArc")
):
  {.error: "nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc.".}
