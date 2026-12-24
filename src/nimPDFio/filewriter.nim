## Builds a PDF in chunks with a classic cross-reference table.

import std/options
from std/strutils import align, toHex
import ./[objects, serialize]

const
  Reserved = -1'i64
  MaxOffset = 9_999_999_999'i64
  StreamMargin = 1024 # For a stream's dictionary and the small objects after it.

type
  NewFileVersion* = enum
    ## The versions of the format that a new file can state, as its header spells them.
    pdf14 = "1.4"
    pdf15 = "1.5"
    pdf16 = "1.6"
    pdf17 = "1.7"
    pdf20 = "2.0"

  PdfFileId* = object
    ## Two byte strings that tell a file from others, for `/ID` in its trailer.
    original*: string ## Stays the same in every later version of the file.
    current*: string ## Differs in each version. In a new file it equals `original`.

  PdfWriter* = object
    ## Owns the pending bytes and one absolute offset per indirect object.
    ## Construct with `initPdfWriter` and append each chunk in order.
    ## An operation on a writer that has not been initialized raises `AssertionDefect`.
    pending: string
    taken: int64
    offsets: seq[int64]
    finished: bool

func initPdfWriter*(version = pdf17): PdfWriter =
  ## Starts a file with a header that states `version`, and a binary marker. Whether
  ## the objects written later keep to that version is not checked.
  PdfWriter(pending: "%PDF-" & $version & "\n%\xE2\xE3\xCF\xD3\n")

proc requireInitialized(w: PdfWriter) {.inline.} =
  doAssert w.taken != 0 or w.pending.len != 0, "PDF writer not initialized"

proc requireOpen*(w: PdfWriter) {.inline.} =
  ## Checks the file writer state before validating a page or writing an object.
  w.requireInitialized()
  doAssert not w.finished, "PDF writer already finished"

func allocated(w: PdfWriter, r: PdfRef): bool {.inline.} =
  r.gen == 0 and r.num in 1 .. w.offsets.len

proc reserve*(w: var PdfWriter): PdfRef =
  ## Allocates a generation-zero reference to write later with `put`.
  ## Reserving after `finish` is a programming error.
  w.requireOpen()
  w.offsets.add Reserved
  result = PdfRef(num: int32(w.offsets.len))

proc makeRoom(dst: var string, extra: int) =
  # Moves the bytes in `dst` at most once for `extra` more. A string that is too
  # short grows by half at least, as `add` does, so that many large streams kept
  # in one string do not each move all that came before.
  let needed = dst.len + extra
  if needed > dst.capacity:
    var roomy = newStringOfCap(max(needed, dst.len + dst.len div 2))
    roomy.add dst
    dst = move(roomy)

template writeAt(w: var PdfWriter, at: PdfRef, room: int, body: untyped) =
  # Wraps what `body` appends to the pending bytes as the object reserved as `at`. When
  # `body` raises PdfValueError, those bytes are as before and the reservation stays open.
  # Keep the writer-state diagnostics even if the reservation is invalid.
  w.requireOpen()
  doAssert w.allocated(at), "unreserved PDF object"
  let index = at.num - 1
  doAssert w.offsets[index] == Reserved, "PDF object already written"
  let start = w.pending.len
  w.pending.makeRoom(room)
  w.pending.add $at.num & " 0 obj\n"
  try:
    body
  except PdfValueError:
    w.pending.setLen(start)
    raise
  w.pending.add "\nendobj\n"
  w.offsets[index] = w.taken + start

template addReserved(w: var PdfWriter, r: PdfRef, body: untyped) =
  # Sets `r` to a new reservation for `body` to write, and takes it back when that
  # raises PdfValueError.
  r = w.reserve()
  try:
    body
  except PdfValueError:
    w.offsets.setLen(w.offsets.len - 1)
    raise

proc put*(w: var PdfWriter, at: PdfRef, dict: PdfDict, data: openArray[char]) =
  ## Writes a reserved stream from encoded bytes that stay with the caller: the same
  ## bytes as for the object `toPdf(dict, data)`. The data is copied once, into the
  ## pending bytes. `/Length` is written from `data`, whatever `dict` says.
  ## An invalid or reused reservation or writing after `finish` is a programming error.
  ## A `PdfValueError` from serialization leaves the reservation open.
  ## Room for the data and 1,024 bytes is set aside first, so writing needs memory for
  ## one copy of the data while all the other bytes of the object fit in that margin.
  ## Pending bytes grow by half.
  w.writeAt(at, data.len + StreamMargin):
    # addPdf validates a stream's header before appending its data to pending.
    w.pending.addPdf(dict, data)

proc put*(w: var PdfWriter, at: PdfRef, o: PdfObject) =
  ## Writes a reserved object. An invalid or reused reservation or writing
  ## after `finish` is a programming error. A `PdfValueError` from serialization
  ## leaves the reservation open. A stream is written as by the `put` that
  ## borrows its data.
  if o.kind == pkStream:
    w.put(at, o.streamDict, o.streamData)
  else:
    w.writeAt(at, 0):
      w.pending.addPdf(o)

proc add*(w: var PdfWriter, o: PdfObject): PdfRef =
  ## Reserves and writes an object. On `PdfValueError` the number remains
  ## available. Writing after `finish` is a programming error.
  w.addReserved(result):
    w.put(result, o)

proc add*(w: var PdfWriter, dict: PdfDict, data: openArray[char]): PdfRef =
  ## Reserves and writes a stream from encoded bytes that stay with the caller, as
  ## `put` does. On `PdfValueError` the number remains available. Writing after
  ## `finish` is a programming error.
  w.addReserved(result):
    w.put(result, dict, data)

proc take*(w: var PdfWriter): string =
  ## Transfers all bytes since the previous call, including the header on
  ## the first call. Take once more after `finish` to collect the trailer.
  w.requireInitialized()
  w.taken += w.pending.len
  result = move(w.pending)

func trailerDict(size: int, root, info: PdfRef, id: Option[PdfFileId]): string =
  # Written here, not by addPdf, as that has no hexadecimal strings.
  result = "<</Size " & $size & "/Root " & $root.num & " 0 R"
  if info.num != 0:
    result.add "/Info " & $info.num & " 0 R"
  if id.isSome:
    let parts = id.get
    result.add "/ID[<" & parts.original.toHex & "><" & parts.current.toHex & ">]"
  result.add ">>"

proc finish*(w: var PdfWriter, root: PdfRef, info = PdfRef(), id = none(PdfFileId)) =
  ## Appends the cross-reference table and trailer. Supply the catalog as
  ## `root` and optionally the information dictionary as `info`. `id` is written
  ## as `/ID`, in hexadecimal. Without it the file has none: none is made up.
  ## Raises `PdfValueError`, with nothing written, for unwritten objects, unknown
  ## trailer references, object offsets exceeding ten digits or an `id` with an
  ## empty half. Only `take` may follow success.
  w.requireOpen()
  for i, offset in w.offsets:
    if offset == Reserved:
      raise newException(PdfValueError, "unwritten PDF object " & $(i + 1))
    if offset > MaxOffset:
      raise
        newException(PdfValueError, "PDF object offset exceeds ten digits: " & $offset)
  if not w.allocated(root) or (info.num != 0 and not w.allocated(info)):
    raise newException(PdfValueError, "unknown PDF trailer reference")
  if id.isSome:
    let parts = id.get
    if parts.original.len == 0 or parts.current.len == 0:
      raise newException(PdfValueError, "empty half of a PDF file identity")

  let
    size = w.offsets.len + 1
    start = w.taken + w.pending.len
  w.pending.add "xref\n0 " & $size & "\n0000000000 65535 f \n"
  for offset in w.offsets:
    w.pending.add align($offset, 10, '0')
    w.pending.add " 00000 n \n"
  w.pending.add "trailer\n" & trailerDict(size, root, info, id)
  w.pending.add "\nstartxref\n" & $start & "\n%%EOF\n"
  w.finished = true
