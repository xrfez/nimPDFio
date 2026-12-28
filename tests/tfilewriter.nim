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
## Data of a borrowed stream: a string made of it on the way fails borrowedPeak, a
## /Length of the caller's borrowedBytes, and a missing rollback in `put` or `add`
## borrowedRefused. Without a check of the writer's state useWithoutInit,
## oneWritePerReservation and borrowedRefused fail.
## A header that says 1.7 whatever the version fails eachVersion.
## Repeated entries that hold one of the table, or /Root, /Info, /ID or /Encrypt, fail
## repeatedTrailer: each part of the list was left out.
## Without the check of either half of an identity emptyIdentity fails, and with the
## halves swapped, or written as literal strings, identity does.

import std/[assertions, importutils, options, strutils]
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
    discard w.add(PdfDict(), "data")
  rejectsState(Uninitialized):
    w.put(PdfRef(num: 1), PdfDict(), "data")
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

block eachVersion:
  # The header is all that differs, and the default is 1.7.
  const Headers = [
    pdf14: "%PDF-1.4\n",
    pdf15: "%PDF-1.5\n",
    pdf16: "%PDF-1.6\n",
    pdf17: "%PDF-1.7\n",
    pdf20: "%PDF-2.0\n",
  ]
  for version, header in Headers:
    var w = initPdfWriter(version)
    doAssert w.take() == header & "%\xE2\xE3\xCF\xD3\n"
  var default = initPdfWriter()
  doAssert default.take() == "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n"

block identity:
  const Id = PdfFileId(original: "\0(\\)\xFF", current: "new")
  var plain, named = initPdfWriter()
  let
    root = plain.add(toPdf(PdfDict()))
    info = plain.add(toPdf(PdfDict()))
  doAssert named.add(toPdf(PdfDict())) == root
  doAssert named.add(toPdf(PdfDict())) == info
  plain.finish(root, info)
  named.finish(root, info, some(Id))
  let
    without = plain.take()
    pdf = named.take()
    entry = "/ID[<00285C29FF><6E6577>]"
  doAssert "trailer\n<</Size 3/Root 1 0 R/Info 2 0 R" & entry & ">>\nstartxref\n" in pdf
  doAssert pdf.replace(entry, "") == without, "an identity changed more than its entry"
  doAssert openPdf(pdf).trailer["ID"] == toPdf(@[toPdf(Id.original), toPdf(Id.current)])

  var alone = initPdfWriter()
  alone.finish(alone.add(toPdf(PdfDict())), id = some(Id))
  doAssert "trailer\n<</Size 2/Root 1 0 R" & entry & ">>\n" in alone.take()

block repeatedTrailer:
  var w = initPdfWriter()
  let root = w.add(toPdf(PdfDict()))
  discard w.take()
  var rest = PdfDict()
  rest["Mine"] = toPdf(1)
  w.finish(root, rest = rest)
  doAssert "/Mine 1" in w.take()
  var again = initPdfWriter()
  let other = again.add(toPdf(PdfDict()))
  discard again.take()
  for key in [
    "Size", "Root", "Info", "ID", "Encrypt", "Prev", "XRefStm", "W", "Index", "Filter",
    "DecodeParms", "Length", "Type", "DocChecksum",
  ]:
    var refused = rest
    refused[key] = toPdf(1)
    try:
      again.finish(other, rest = refused)
      doAssert false, key & " was repeated"
    except PdfValueError as error:
      doAssert error.msg.endsWith("/" & key), error.msg
    doAssert again.take() == ""

block emptyIdentity:
  var w = initPdfWriter()
  let root = w.add(toPdf(PdfDict()))
  discard w.take()
  for id in [PdfFileId(current: "b"), PdfFileId(original: "a"), PdfFileId()]:
    doAssertRaises PdfValueError:
      w.finish(root, id = some(id))
    doAssert w.take() == "", "a refused identity left bytes in the writer"
  w.finish(root, id = some(PdfFileId(original: "a", current: "b")))
  doAssert "/ID[<61><62>]" in w.take()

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
  rejectsState("PDF writer already finished"):
    w.put(root, PdfDict(), "data")
  rejectsState("PDF writer already finished"):
    discard w.add(PdfDict(), "data")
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

block borrowedBytes:
  # Each way to write a stream gives the bytes that the owned object gives.
  var wrongLength, filtered: PdfDict
  wrongLength["Before"] = toPdf(1)
  wrongLength["Length"] = toPdf(99)
  wrongLength["After"] = toPdf(2)
  filtered["Filter"] = toPdf(PdfName("FlateDecode"))
  for dict in [PdfDict(), wrongLength, filtered]:
    for data in ["", "x", "a\nendstream\nendobj\n\0\r\xFF"]:
      var owned, borrowed = initPdfWriter()
      let first = owned.reserve()
      doAssert borrowed.reserve() == first
      doAssert owned.add(toPdf(dict, data)) == borrowed.add(dict, data)
      owned.put(first, toPdf(dict, data))
      borrowed.put(first, dict, data)
      owned.finish(first)
      borrowed.finish(first)
      let pdf = borrowed.take()
      doAssert pdf == owned.take(), "borrowed bytes were written differently"
      doAssert pdf.count("/Length " & $data.len) == 2, pdf
      doAssert pdf.count("\nstream\n" & data & "\nendstream\nendobj\n") == 2, pdf

block borrowedPart:
  # A stream of an opened file is a part of that file's bytes.
  const File = "before stream after"
  var w = initPdfWriter()
  discard w.take()
  discard w.add(PdfDict(), File.toOpenArray(7, 12))
  doAssert w.take() == "1 0 obj\n<</Length 6>>\nstream\nstream\nendstream\nendobj\n"

block borrowedRefused:
  var invalid: PdfDict
  invalid["Invalid"] = toPdf(NaN)
  var w = initPdfWriter()
  discard w.add(toPdf(1))
  let stream = w.reserve()
  doAssertRaises PdfValueError:
    w.put(stream, invalid, "should never be written")
  doAssertRaises PdfValueError:
    discard w.add(invalid, "should never be written")
  rejectsState("unreserved PDF object"):
    w.put(PdfRef(num: 3), PdfDict(), "data")
  doAssert w.take() == "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n1 0 obj\n1\nendobj\n",
    "rejected stream left bytes in the writer"
  w.put(stream, PdfDict(), "valid")
  rejectsState("PDF object already written"):
    w.put(stream, PdfDict(), "again")
  doAssert w.add(PdfDict(), "").num == 3, "a refused stream kept its number"
  w.finish(stream)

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

  proc writeBorrowedStream() =
    let
      size = 20 * 1024 * 1024
      data = repeat('x', size)
      baseline = getTotalMem()
    # What earlier checks freed is too small for a copy, so each copy shows as growth.
    doAssert getFreeMem() < size
    var w = initPdfWriter()
    discard w.add(PdfDict(), data)
    let peak = getMaxMem() - baseline
    doAssert peak < size div 4 * 5, "a borrowed stream was held twice: " & $peak
    doAssert w.take().len > data.len

  block streamPeak:
    writeLargeStream()

  block borrowedPeak:
    # Comes last: its high-water mark would count against streamPeak.
    writeBorrowedStream()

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
