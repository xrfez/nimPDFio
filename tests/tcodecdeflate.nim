## First failed with the encoder module missing. Removing the Huffman depth
## limit or the single-code case breaks the skewed block. Dropping match bounds breaks
## decoding or reads beyond the input in the boundary cases. Disabling
## lazy matching or always waiting loses the longer match. Ignoring the level or block costs
## breaks the stored, fixed and dynamic size or type checks.

import std/assertions
import nimPDFio/codecs/deflate
import nimPDFio/inflate

proc noise(n: int): seq[byte] =
  var state = 12345'u32
  result = newSeq[byte](n)
  for b in result.mitems:
    state = state * 1664525'u32 + 1013904223'u32
    b = byte(state shr 24)

proc pages(n: int): seq[byte] =
  result = newSeqOfCap[byte](n)
  var row = 0
  while result.len < n:
    let line =
      "BT /F1 10 Tf 36 " & $(750 - row mod 60 * 12) & " Td (Row " & $row & "  " &
      $(row * 37) & ".00) Tj ET\n"
    for c in line:
      result.add c.byte
    inc row
  result.setLen(n)

proc skewed(): seq[byte] =
  # Every triple is unique, including those straddling a pair of separators.
  # The 18 Fibonacci counts plus the separators and end code give depth 17.
  result = @[]
  var a = 1
  var b = 2
  var i = 0
  for symbol in 0 ..< 18:
    for j in 0 ..< a:
      result.add byte(symbol)
      result.add byte(18 + i div 105)
      result.add byte(18 + i mod 105)
      inc i
    (a, b) = (b, a + b)

proc check(data: seq[byte], level: int): string =
  result = deflate(data, level)
  let decoded = inflate(result.toOpenArrayByte(0, result.high), data.len)
  doAssert decoded.status == isOk, $decoded.status & " at size " & $data.len
  doAssert decoded.used == result.len and decoded.data == data
  doAssert deflate(data, level) == result, "encoding changed on second run"
  let stored = data.len + 6 + 5 * max(1, (data.len + 65534) div 65535)
  doAssert result.len <= stored, "exceeded stored size"
  if level == 0:
    doAssert result.len == stored and (result[2].ord and 6) == 0,
      "level zero must store"

proc main*() =
  block lengthLimit:
    let data = skewed()
    let z = check(data, 6)
    doAssert (z[2].ord and 6) == 4, "expected dynamic codes"
    doAssert deflate(data) == z

  block lazy:
    # The last "abc" can match three bytes immediately, or wait one byte
    # and match all of "bcdefghijklmnop".
    var data: seq[byte] = @[]
    for c in "abc!bcdefghijklmnop?abcdefghijklmnop":
      data.add c.byte
    doAssert check(data, 6).len < check(data, 1).len, "missed lazy match"

  block boundaries:
    for n in [
      0, 1, 2, 3, 4, 7, 16, 127, 256, 257, 258, 259, 260, 261, 32767, 32768, 32769,
      65533, 65534, 65535, 65536, 65537, 131071,
    ]:
      let random = noise(n)
      let text = pages(n)
      let run = newSeq[byte](n)
      for level in 0 .. 9:
        let raw = check(random, level)
        let page = check(text, level)
        let zeros = check(run, level)
        if level > 0:
          if n <= 1:
            doAssert (raw[2].ord and 6) == 2, "expected fixed codes"
          if n >= 32767:
            doAssert (raw[2].ord and 6) == 0, "expected stored noise"
            doAssert page.len < n div 4, "page did not compress"
            doAssert zeros.len < n div 100, "run did not compress"

  block history:
    let prefix = noise(65535)
    let suffix = prefix[^32768 .. ^1]
    let repeated = prefix & suffix
    doAssert check(repeated, 6).len < 67000, "lost full-window match"
    let expired = prefix & @[0'u8] & suffix
    discard check(expired, 6)
    discard check(pages(65535) & noise(65535) & pages(4096), 6)

when isMainModule:
  main()
