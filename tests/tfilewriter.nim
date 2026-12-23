## Initially initPdfWriter was missing. Dropping the drained byte count
## breaks the xref checks. Each refusal was also removed separately.
## A default writer had no header. Removing the initialization assertion gave
## operation-specific errors or returned bytes. Omitting put's state check
## changed its error message. With the old temporary body the peak test fails.
## Without room set aside for the stream's data and a margin it fails too. Growing
## that room by no more than one stream needs, or moving to new room when the old
## has enough, fails roomGrowsByHalf.
## Omitting room for a small stream, or a margin of 2,048 bytes or more, fails
## smallChunksStaySmall.
## Omitting rollback leaves an object prefix after a rejected stream dictionary.

import std/[assertions, importutils, strutils]
import nimPDFio

template rejectsState(expected: string, body: untyped) =
  block:
    var message = ""
    try:
      body
    except AssertionDefect as e:
      message = e.msg
    doAssert message.endsWith(expected), "wrong PDF writer assertion: " & message

block useWithoutInit:
  var w: PdfWriter
  const Uninitialized = "PDF writer not initialized"
  rejectsState(Uninitialized):
    discard w.reserve()
  rejectsState(Uninitialized):
    discard w.add(toPdf())
  rejectsState(Uninitialized):
    w.put(PdfRef(num: 1), toPdf())
  rejectsState(Uninitialized):
    w.finish(PdfRef(num: 1))
  rejectsState(Uninitialized):
    discard w.take()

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
  static:
    doAssert not compiles(initPdfWriter("1.4")), "writer version still configurable"
  var w = initPdfWriter()
  let root = w.add(toPdf(PdfDict()))
  let later = w.reserve()
  doAssertRaises PdfValueError:
    w.finish(root)
  w.put(later, toPdf(true))
  w.finish(root)
  let pdf = w.take()
  doAssert pdf.startsWith("%PDF-1.7\n")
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
  rejectsState("PDF writer already finished"):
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

block failedStreamSerialization:
  var w = initPdfWriter()
  let stream = w.reserve()
  var invalid: PdfDict
  invalid["Invalid"] = toPdf(NaN)
  doAssertRaises PdfValueError:
    w.put(stream, toPdf(invalid, "should never be written"))
  doAssert w.take() == "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n",
    "rejected stream left bytes in the writer"
  w.put(stream, toPdf(PdfDict(), "valid"))
  doAssert w.take() == "1 0 obj\n<</Length 5>>\nstream\nvalid\nendstream\nendobj\n"

when declared(getMaxMem):
  proc writeLargeStream() =
    var w = initPdfWriter()
    let size = 8 * 1024 * 1024
    let stream = toPdf(PdfDict(), repeat('x', size))
    let baseline = getOccupiedMem()
    discard w.add(stream)
    let peak = getMaxMem() - baseline
    # One copy, in the pending string. Growing that string again for the object's
    # end needs 2.5 times the stream, a separate serialized body more still.
    doAssert peak < size div 2 * 3, "a large stream was held twice: " & $peak
    doAssert w.take().len > size

  block streamPeak:
    writeLargeStream()

block roomGrowsByHalf:
  # Room for exactly one more object would move every earlier stream each time.
  privateAccess(PdfWriter)
  var w = initPdfWriter()
  discard w.add(toPdf(PdfDict(), repeat('x', 4 * 1024 * 1024)))
  let before = w.pending.len
  discard w.add(toPdf(PdfDict(), repeat('y', 128 * 1024)))
  doAssert w.pending.capacity >= before div 2 * 3, "room grew by one object only"
  let start = addr w.pending[0]
  discard w.add(toPdf(PdfDict(), repeat('z', 128 * 1024)))
  doAssert addr(w.pending[0]) == start, "pending bytes moved though there was room"

block smallChunksStaySmall:
  # A program may keep the chunk of each of many small pages.
  var w = initPdfWriter()
  discard w.take()
  discard w.add(toPdf(PdfDict(), "q\nQ"))
  let chunk = w.take()
  doAssert chunk.capacity >= 1024, "a small stream had no margin: " & $chunk.capacity
  doAssert chunk.capacity < 2048,
    "a small stream got a large stream's margin: " & $chunk.capacity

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
