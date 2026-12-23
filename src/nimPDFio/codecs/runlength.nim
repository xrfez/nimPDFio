## Decodes run-length encoded stream data: RunLengthDecode.

from std/strbasics import add
import ../limits
import ./decoded

const EndMark = 128

proc checkRoom(output: string, count, maxOut: int) =
  if count > maxOut - output.len:
    raise limitError("maxDecodedStreamBytes")

proc runLengthDecode*(src: openArray[byte], maxOut: Natural): Decoded =
  ## Decodes runs up to the end mark, a length byte of 128, and ignores what follows it. A
  ## length byte below 128 is followed by that many bytes plus one to copy, one above 128 by a
  ## single byte to repeat 257 minus that many times. Data without its end mark is cut. A run
  ## the input cuts short is kept as far as it goes, and a length byte with nothing after it
  ## adds nothing. No input is damaged, as every byte has a meaning.
  ##
  ## Raises `PdfLimitError` when the output would pass `maxOut` bytes.
  result = Decoded(status: dsCut, offset: src.len) # until the end mark is met
  var pos = 0
  while pos < src.len and src[pos] != EndMark:
    let length = int(src[pos])
    let used =
      if length < EndMark:
        length + 1
      else:
        1
    let have = min(used, src.len - pos - 1)
    if length < EndMark and have > 0:
      result.data.checkRoom(have, maxOut)
      result.data.add src.toOpenArrayChar(pos + 1, pos + have)
    elif length > EndMark and have > 0:
      let start = result.data.len
      let count = 257 - length
      result.data.checkRoom(count, maxOut)
      result.data.setLen(start + count)
      for i in start ..< result.data.len:
        result.data[i] = char(src[pos + 1])
    pos += have + 1
  if pos < src.len:
    result.status = dsWhole
    result.offset = 0
