## Decodes run-length encoded stream data: RunLengthDecode.

from std/strbasics import add
import ../limits

const EndMark = 128

proc checkRoom(output: string, count, maxOut: int) =
  if count > maxOut - output.len:
    raise limitError("maxDecodedStreamBytes")

proc runLengthDecode*(src: openArray[byte], maxOut: Natural): string =
  ## Decodes runs up to the end mark, a length byte of 128, and ignores what follows it. A
  ## length byte below 128 is followed by that many bytes plus one to copy, one above 128 by a
  ## single byte to repeat 257 minus that many times. The end mark may be missing between runs.
  ##
  ## Raises `PdfSyntaxError` when the input ends inside a run, and `PdfLimitError` when the
  ## output would pass `maxOut` bytes.
  result = ""
  var pos = 0
  while pos < src.len and src[pos] != EndMark:
    let length = int(src[pos])
    let used =
      if length < EndMark:
        length + 1
      else:
        1
    if used >= src.len - pos:
      raise syntaxError(pos, "run-length data ends inside a run")
    if length < EndMark:
      result.checkRoom(used, maxOut)
      result.add src.toOpenArrayChar(pos + 1, pos + used)
    else:
      let start = result.len
      let count = 257 - length
      result.checkRoom(count, maxOut)
      result.setLen(start + count)
      for i in start ..< result.len:
        result[i] = char(src[pos + 1])
    pos += used + 1
