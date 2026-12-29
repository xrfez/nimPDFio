# Checks the compiler configuration before loading the PDF modules.
#
# Included as the first statement of the root module and of each part that the README or
# the guide names; tests/tbuildmodes.nim keeps that list equal to what they name. Nim
# compiles an import where it stands, so only a first statement comes before every other error.

when defined(js):
  {.error: "nimPDFio builds with C or C++, not JavaScript.".}
# The VM of `nim e` reports no memory manager, so the check cannot see one there.
# The size of int is asked, not the processor's name: on a 32-bit int some pictures come
# out wrong or the program ends. `nim e` runs a script in the compiler, not code for the
# target, so with --cpu:i386 its VM still has a 4-byte int and must not be refused here.
elif not defined(nimscript) and sizeof(int) != 8:
  {.error: "nimPDFio needs a 64-bit target.".}
elif not (
  defined(nimscript) or compileOption("mm", "orc") or compileOption("mm", "arc") or
  compileOption("mm", "atomicArc")
):
  {.error: "nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc.".}
