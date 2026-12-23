## Initially initPdfWriter was missing. Dropping the drained byte count
## breaks the xref checks. Each refusal was also removed separately.

import std/[assertions, importutils, strutils]
import nimPDFio

block offsetsAcrossTakes:
  var w = initPdfWriter()
  let root = w.reserve()
  doAssert root == PdfRef(num: 1)
  let data = w.add(toPdf(PdfDict(), "binary\0\nendobj\n\xFF"))
  var pdf = w.take()
  doAssert pdf.startsWith("%PDF-1.7\n%")
  for i in 10 .. 13:
    doAssert ord(pdf[i]) > 127
  doAssert pdf[14] == '\n'
  doAssert "2 0 obj\n<</Length " in pdf
  doAssert w.take() == ""

  var catalog: PdfDict
  catalog["Type"] = toPdf(PdfName("Catalog"))
  catalog["Metadata"] = toPdf(data)
  w.put(root, toPdf(catalog))
  let second = w.take()
  doAssert second.startsWith("1 0 obj\n<</Type/Catalog/Metadata 2 0 R>>\nendobj\n")
  pdf.add second
  let info = w.add(toPdf(PdfDict()))
  w.finish(root, info)
  pdf.add w.take()
  doAssert w.take() == ""

  let start = pdf.rfind("startxref\n") + "startxref\n".len
  let xref = parseInt(pdf[start ..< pdf.find('\n', start)])
  doAssert pdf.endsWith("startxref\n" & $xref & "\n%%EOF\n")
  let header = "xref\n0 4\n"
  doAssert pdf.continuesWith(header, xref)
  var pos = xref + header.len
  doAssert pdf.continuesWith("0000000000 65535 f \n", pos)
  for i in 1 .. 3:
    pos += 20
    let digits = pdf[pos ..< pos + 10]
    doAssert digits.allCharsInSet(Digits)
    doAssert pdf.continuesWith(" 00000 n \n", pos + 10)
    doAssert pdf.continuesWith($i & " 0 obj\n", parseInt(digits)), "wrong object offset"
  doAssert pdf.continuesWith("trailer\n<</Size 4/Root 1 0 R/Info 3 0 R>>\n", pos + 20)

block missingObject:
  var w = initPdfWriter("1.4")
  let root = w.add(toPdf(PdfDict()))
  let later = w.reserve()
  doAssertRaises PdfValueError:
    w.finish(root)
  w.put(later, toPdf(true))
  w.finish(root)
  let pdf = w.take()
  doAssert pdf.startsWith("%PDF-1.4\n")
  doAssert pdf.count("\nxref\n") == 1
  doAssert "/Info" notin pdf

block oneWritePerReservation:
  var w = initPdfWriter()
  let root = w.reserve()
  doAssertRaises AssertionDefect:
    w.put(PdfRef(num: 1, gen: 1), toPdf())
  doAssertRaises AssertionDefect:
    w.put(PdfRef(num: 2), toPdf())
  w.put(root, toPdf(PdfDict()))
  doAssertRaises AssertionDefect:
    w.put(root, toPdf(false))
  doAssertRaises PdfValueError:
    w.finish(PdfRef(num: 2))
  doAssertRaises PdfValueError:
    w.finish(root, PdfRef(num: 2))
  w.finish(root)
  doAssertRaises AssertionDefect:
    discard w.reserve()
  doAssertRaises AssertionDefect:
    discard w.add(toPdf())
  doAssertRaises AssertionDefect:
    w.put(root, toPdf())
  doAssertRaises AssertionDefect:
    w.finish(root)

block failedSerialization:
  var w = initPdfWriter()
  let root = w.reserve()
  discard w.take()
  doAssertRaises PdfValueError:
    w.put(root, toPdf(NaN))
  doAssertRaises PdfValueError:
    discard w.add(toPdf(NaN))
  doAssert w.take() == ""
  w.put(root, toPdf(PdfDict()))
  doAssert w.add(toPdf(42)).num == 2
  w.finish(root)

block largeOffsets:
  # Simulate an already drained prefix without allocating ten gigabytes.
  privateAccess(PdfWriter)
  var w = initPdfWriter()
  discard w.take()
  w.taken = 9_999_999_999'i64
  let root = w.add(toPdf(PdfDict()))
  var tooLarge = w
  discard tooLarge.add(toPdf(true))
  doAssertRaises PdfValueError:
    tooLarge.finish(root)
  w.finish(root)
  doAssert "9999999999 00000 n \n" in w.take()
