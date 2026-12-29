## The parts of a PDF file that a new file and an update are both made of: objects with
## their number around them, and the lines of a classic cross-reference table.

from std/strutils import align
import ../[objects, serialize]

const
  Reserved* = -1'i64
    ## The offset of an object whose number is taken, but not yet written.
  MaxOffset = 9_999_999_999'i64
  StreamMargin = 1024 # For a stream's dictionary and the small objects after it.

proc makeRoom(dst: var string, extra: int) =
  # Moves the bytes in `dst` at most once for `extra` more. A string that is too
  # short grows by half at least, as `add` does, so that many large streams kept
  # in one string do not each move all that came before.
  let needed = dst.len + extra
  if needed > dst.capacity:
    var roomy = newStringOfCap(max(needed, dst.len + dst.len div 2))
    roomy.add dst
    dst = move(roomy)

template framed(dst: var string, at: PdfRef, room: int, body: untyped) =
  # Wraps what `body` appends to `dst` as the object `at`. When `body` raises
  # PdfValueError, `dst` is as before.
  let start = dst.len
  dst.makeRoom(room)
  dst.add $at.num & " " & $at.gen & " obj\n"
  try:
    body
  except PdfValueError:
    dst.setLen(start)
    raise
  dst.add "\nendobj\n"

proc addIndirect*(dst: var string, at: PdfRef, dict: PdfDict, data: openArray[char]) =
  ## Appends the stream `at` from encoded bytes that stay with the caller. On
  ## `PdfValueError`, `dst` retains its original bytes. Room for the data and 1,024
  ## bytes is set aside first, by half of `dst` at least.
  dst.framed(at, data.len + StreamMargin):
    # addPdf validates a stream's header before appending its data.
    dst.addPdf(dict, data)

proc addIndirect*(dst: var string, at: PdfRef, o: PdfObject) =
  ## Appends the object `at`. On `PdfValueError`, `dst` retains its original bytes. A
  ## stream is written as by the `addIndirect` that borrows its data.
  if o.kind == pkStream:
    dst.addIndirect(at, o.streamDict, o.streamData)
  else:
    dst.framed(at, 0):
      dst.addPdf(o)

proc requireRow*(num: int, offset: int64) =
  ## Raises `PdfValueError` when the table can have no line for the object `num`: it is
  ## still `Reserved`, or its offset has more than ten digits.
  if offset == Reserved:
    raise newException(PdfValueError, "unwritten PDF object " & $num)
  if offset > MaxOffset:
    raise
      newException(PdfValueError, "PDF object offset exceeds ten digits: " & $offset)

proc addTableStart*(dst: var string) =
  ## Appends the line that opens a cross-reference table.
  dst.add "xref\n"

proc addSubsection*(dst: var string, first, count: int) =
  ## Appends the line above the rows of `count` objects, numbered from `first` on.
  dst.add $first & " " & $count & "\n"

proc addRow*(dst: var string, offset: int64, gen = 0'u16, state = 'n') =
  ## Appends the row of one object: in use (`n`) or free (`f`). `offset` of a free one is
  ## the number of the next free object, or 0 for the last.
  dst.add align($offset, 10, '0')
  dst.add ' '
  dst.add align($gen, 5, '0')
  dst.add ' '
  dst.add state
  dst.add " \n"

proc addTableEnd*(dst: var string, trailer: string, table: int64) =
  ## Appends the trailer, given as file bytes, and the end of the file, which leads to
  ## the offset `table` of the line that opened the table.
  dst.add "trailer\n" & trailer & "\nstartxref\n" & $table & "\n%%EOF\n"
