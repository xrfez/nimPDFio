# Checks the compiler configuration before loading the PDF modules.
#
# Included as the first statement of the root module and of each part that the README or
# the guide names; tests/tbuildmodes.nim keeps that list equal to what they name. Nim
# compiles an import where it stands, so only a first statement comes before every other error.

when defined(js):
  {.error: "nimPDFio builds with C or C++, not JavaScript.".}
# The VM of `nim e` reports no memory manager, so the check cannot see one there.
elif not (
  defined(nimscript) or compileOption("mm", "orc") or compileOption("mm", "arc") or
  compileOption("mm", "atomicArc")
):
  {.error: "nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc.".}
