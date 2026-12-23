## LZWDecode: round trips at every change of code width and both ways of early change, the
## standard's example, data without a leading clear code, a full table, cut and damaged data,
## the cap, and a large output.
##
## Seen failing before the decoder existed. Then each of these was removed on its own and a
## check here failed: the room check for an entry and for a single byte, the refusal of a
## code above the next free one, the refusal of the next free code with no code before it,
## the byte-by-byte copy of an entry that overlaps itself, the stop at a full table, the stop
## at 12 bits, the wait for a first code before an entry is made, and the check that a whole
## code is left in the input.

import std/[assertions, tables]
import nimPDFio/limits
import nimPDFio/codecs/[decoded, lzw]

const
  Clear = 256
  EndData = 257
  Full = 4096

type Packer = object
  data: string
  held, bits: int

proc put(p: var Packer, code, width: int) =
  p.held = (p.held shl width) or code
  p.bits += width
  while p.bits >= 8:
    p.bits -= 8
    p.data.add char((p.held shr p.bits) and 0xff)
  p.held = p.held and ((1 shl p.bits) - 1)

proc finish(p: var Packer): string =
  if p.bits > 0:
    p.put(0, 8 - p.bits)
  result = p.data

func widthAt(next: int, early: bool): int =
  ## The width of a code read when `next` is the first free entry of the reader's table.
  result = 9
  while result < 12 and next + ord(early) >= 1 shl result:
    inc result

proc packed(codes: openArray[int], width = 9): string =
  var p = Packer()
  for code in codes:
    p.put(code, width)
  result = p.finish

proc encoded(data: string, early: bool, clearAt = Full, lead = true): string =
  ## Plain LZW. A clear code is written when the table reaches `clearAt` entries, never when
  ## that is above `Full`. The reader makes its entry one code after the writer does.
  var p = Packer()
  var words: Table[string, int]
  var next = 258
  var word = ""
  var written = 0 # codes since the last clear
  proc emit(code: int) =
    let readerNext = min(Full, 258 + max(0, written - 1))
    p.put(code, widthAt(readerNext, early))
    inc written

  proc codeOf(text: string): int =
    if text.len == 1:
      ord(text[0])
    else:
      words[text]

  if lead:
    p.put(Clear, 9)
  for c in data:
    let longer = word & c
    if word.len == 0 or longer in words:
      word = longer
    else:
      emit(codeOf(word))
      if next < Full:
        words[longer] = next
        inc next
      word = $c
      if next >= clearAt:
        emit(Clear)
        words.clear()
        next = 258
        written = 0
  if word.len > 0:
    emit(codeOf(word))
  emit(EndData)
  result = p.finish

proc decode(src: string, early = true, maxOut = 1 shl 26): Decoded =
  lzwDecode(src.toOpenArrayByte(0, src.high), early, maxOut)

proc unrepeating(): string =
  ## 65536 bytes in which no pair of neighbours comes twice, so each byte takes one code.
  result = ""
  for a in 0 .. 255:
    result.add char(a)
    for b in a + 1 .. 255:
      result.add char(a)
      result.add char(b)

let plain = unrepeating()

block widthChanges:
  for early in [false, true]:
    for edge in [512, 1024, 2048, 4096]:
      let codes = edge - 258
      for length in codes - 4 .. codes + 5:
        let data = plain[0 ..< length]
        doAssert decode(encoded(data, early), early) == Decoded(data: data),
          "round trip of " & $length & " bytes, early " & $early

block repeats:
  # Runs make the encoder use a code in the step that defines it.
  for early in [false, true]:
    for data in ["a", "aaaaaaa", "abababababab", "-----A---B"]:
      doAssert decode(encoded(data, early), early) == Decoded(data: data), data
    var runs = ""
    for i in 0 ..< 3000:
      for _ in 0 ..< 1 + i mod 90:
        runs.add char(i mod 7)
    doAssert decode(encoded(runs, early), early) == Decoded(data: runs), "runs"

block fullTable:
  let data = plain & plain
  for early in [false, true]:
    for clearAt in [Full - 2, Full, Full + 1]:
      doAssert decode(encoded(data, early, clearAt), early) == Decoded(data: data),
        "clear at " & $clearAt & ", early " & $early

block standardExample:
  const example = "\x80\x0b\x60\x50\x22\x0c\x0c\x85\x01"
  doAssert decode(example) == Decoded(data: "-----A---B"), "the standard's example"
  doAssert encoded("-----A---B", true) == example

block noLeadingClear:
  for early in [false, true]:
    let data = plain[0 ..< 600]
    doAssert decode(encoded(data, early, lead = false), early) == Decoded(data: data),
      "no leading clear"

block afterTheEnd:
  doAssert decode(packed([ord('a'), EndData]) & "junk") == Decoded(data: "a"),
    "bytes after the end code"

block cut:
  doAssert decode("") == Decoded(status: dsCut), "empty"
  for early in [false, true]:
    let data = plain[0 ..< 300] & "aaaaaaaaaaaa"
    let whole = encoded(data, early)
    for length in 0 ..< whole.len:
      let got = decode(whole[0 ..< length], early)
      doAssert got.status == dsCut and got.offset == length, "cut at " & $length
      doAssert got.data == data[0 ..< got.data.len], "cut data at " & $length
  # Whole codes and no end code.
  doAssert decode(packed([Clear, ord('a'), ord('b')])) ==
    Decoded(data: "ab", status: dsCut, offset: 4), "missing end code"

block damaged:
  for early in [false, true]:
    # Codes of 9 bits: the fourth starts in bit 27, byte 3.
    doAssert decode(packed([Clear, ord('a'), ord('b'), 260, EndData]), early) ==
      Decoded(data: "ab", status: dsDamaged, offset: 3), "code above the next free one"
    doAssert decode(packed([Clear, 258, EndData]), early) ==
      Decoded(status: dsDamaged, offset: 1), "a new code first after a clear"
    doAssert decode(packed([258, EndData]), early) == Decoded(status: dsDamaged),
      "a new code first in the data"
    doAssert decode(packed([ord('a'), Clear, 258]), early) ==
      Decoded(data: "a", status: dsDamaged, offset: 2), "a clear forgets the last code"

block capped:
  for early in [false, true]:
    let data = plain[0 ..< 100] & "zzzzzzzzzzzzzzzz"
    let src = encoded(data, early)
    doAssert decode(src, early, maxOut = data.len).data == data, "exact room"
    for room in [0, 50, data.len - 1]:
      doAssertRaises PdfLimitError:
        discard decode(src, early, maxOut = room)
    # An entry, not a single byte, is what passes the room here.
    doAssertRaises PdfLimitError:
      discard decode(packed([ord('a'), 258, EndData]), early, maxOut = 2)

block largeOutput:
  # Each code is one byte longer than the one before until the table is full; the last
  # entry is then repeated. About 100 KB of input gives 256 MB.
  const size = 256 * 1024 * 1024
  var p = Packer()
  p.put(Clear, 9)
  p.put(0, 9)
  var total = 1
  for next in 258 ..< Full:
    p.put(next, widthAt(next, true))
    total += next - 256
  let longest = Full - 1 - 256
  while total + longest <= size:
    p.put(Full - 1, 12)
    total += longest
  p.put(EndData, 12)
  let got = decode(p.finish, maxOut = size)
  doAssert got.status == dsWhole and got.data.len == total, "large output"
  doAssert got.data[^1] == '\0', "large output content"

echo "tcodeclzw ok"
