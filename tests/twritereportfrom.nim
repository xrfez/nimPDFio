## A report by `from nimPDFio import` and a list of names. The list needs `toReportPart`:
## `paragraph`, `row` and `endTable` call it where they are used.
##
## Seen to fail: without `export report` in nimPDFio.nim this file did not compile
## (undeclared identifier: 'initReport').

from nimPDFio import initReport, PageA4, paragraph, bold, toReportPart, finish, take

import std/assertions

var r = initReport(PageA4)
r.paragraph("a ", bold("b"), 3)
r.finish()
doAssert r.take().len > 0
