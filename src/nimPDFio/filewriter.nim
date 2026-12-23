## Builds a PDF in chunks with a classic cross-reference table.

from std/strutils import align
import ./[objects, serialize]

const
  Reserved = -1'i64
  MaxOffset = 9_999_999_999'i64

type PdfWriter* = object
  ## Owns the pending bytes and one absolute offset per indirect object.
  ## Construct with `initPdfWriter` and append each chunk in order.
  pending: string
  taken: int64
  offsets: seq[int64]
  finished: bool

func initPdfWriter*(version = "1.7"): PdfWriter =
  ## Starts a file with the supplied PDF version and a binary marker.
  PdfWriter(pending: "%PDF-" & version & "\n%\xE2\xE3\xCF\xD3\n")

proc requireOpen*(w: PdfWriter) =
  ## Checks the file writer state before validating a page or writing an object.
  doAssert not w.finished, "PDF writer already finished"

func allocated(w: PdfWriter, r: PdfRef): bool {.inline.} =
  r.gen == 0 and r.num in 1 .. w.offsets.len

proc reserve*(w: var PdfWriter): PdfRef =
  ## Allocates a generation-zero reference to write later with `put`.
  ## Reserving after `finish` is a programming error.
  w.requireOpen()
  w.offsets.add Reserved
  result = PdfRef(num: int32(w.offsets.len))

proc put*(w: var PdfWriter, at: PdfRef, o: PdfObject) =
  ## Writes a reserved object. An invalid or reused reservation or writing
  ## after `finish` is a programming error. A `PdfValueError` from serialization
  ## leaves the reservation open.
  w.requireOpen()
  doAssert w.allocated(at), "unreserved PDF object"
  let index = at.num - 1
  doAssert w.offsets[index] == Reserved, "PDF object already written"
  var body = $at.num & " 0 obj\n"
  body.addPdf(o)
  w.offsets[index] = w.taken + w.pending.len
  w.pending.add body
  w.pending.add "\nendobj\n"

proc add*(w: var PdfWriter, o: PdfObject): PdfRef =
  ## Reserves and writes an object. On `PdfValueError` the number remains
  ## available. Writing after `finish` is a programming error.
  result = w.reserve()
  try:
    w.put(result, o)
  except PdfValueError:
    w.offsets.setLen(w.offsets.len - 1)
    raise

proc take*(w: var PdfWriter): string =
  ## Transfers all bytes since the previous call, including the header on
  ## the first call. Take once more after `finish` to collect the trailer.
  w.taken += w.pending.len
  result = move(w.pending)

proc finish*(w: var PdfWriter, root: PdfRef, info = PdfRef()) =
  ## Appends the cross-reference table and trailer. Supply the catalog as
  ## `root` and optionally the information dictionary as `info`.
  ## Raises `PdfValueError` for unwritten objects, unknown trailer references
  ## or object offsets exceeding ten digits. Only `take` may follow success.
  w.requireOpen()
  for i, offset in w.offsets:
    if offset == Reserved:
      raise newException(PdfValueError, "unwritten PDF object " & $(i + 1))
    if offset > MaxOffset:
      raise
        newException(PdfValueError, "PDF object offset exceeds ten digits: " & $offset)
  if not w.allocated(root) or (info.num != 0 and not w.allocated(info)):
    raise newException(PdfValueError, "unknown PDF trailer reference")

  let size = w.offsets.len + 1
  var trailer: PdfDict
  trailer["Size"] = toPdf(size)
  trailer["Root"] = toPdf(root)
  if info.num != 0:
    trailer["Info"] = toPdf(info)

  let start = w.taken + w.pending.len
  w.pending.add "xref\n0 " & $size & "\n0000000000 65535 f \n"
  for offset in w.offsets:
    w.pending.add align($offset, 10, '0')
    w.pending.add " 00000 n \n"
  w.pending.add "trailer\n"
  w.pending.addPdf(toPdf(trailer))
  w.pending.add "\nstartxref\n" & $start & "\n%%EOF\n"
  w.finished = true
