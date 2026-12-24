## Before `unpredict` existed, importing it failed. Removing the check of the colors, bits,
## columns or their product, of a PNG row's filter, or of either cap breaks these cases.
## An unknown filter and an impossible layout used to raise, a cut row went unsaid and predictor
## 0 was refused: the `damaged`, `cut` and predictor 0 cases fail without those rules.
## With 7 taken as a PNG predictor: "expected predictor 7 to be refused".

import std/[assertions, random, strutils]
import nimPDFio/limits
import nimPDFio/codecs/[decoded, predictor]
import ./fuzz/fcodec

const Room = 1 shl 20

proc decoded(data: string, p: Predictor): Decoded =
  unpredict(data.bytes, p, Room)

proc undone(data: string, p: Predictor): string =
  ## The output of data that is whole.
  let output = decoded(data, p)
  doAssert output.status == dsWhole and output.offset == 0, $output
  result = output.data

proc cut(data: string, offset: int): Decoded =
  Decoded(data: data, status: dsCut, offset: offset)

proc damaged(data: string, offset: int): Decoded =
  Decoded(data: data, status: dsDamaged, offset: offset)

template limitAt(data: string, p: Predictor, room: int) =
  block:
    try:
      discard unpredict(data.bytes, p, room)
      doAssert false, "expected a limit error for " & $p
    except PdfLimitError as error:
      doAssert error.limit == "maxDecodedStreamBytes", error.msg

proc randomBytes(rng: var Rand, size: int): string =
  result = newString(size)
  for c in result.mitems:
    c = rng.rand(char)

block noPrediction:
  doAssert undone("", Predictor()) == ""
  doAssert undone("abc", Predictor(predictor: 1, columns: -4)) == "abc"
  doAssert undone("abc", Predictor(predictor: 0, columns: 0)) == "abc"
  limitAt("abc", Predictor(), 2)
  limitAt("abc", Predictor(predictor: 0), 2)

block pngByHand:
  # One byte a pixel, three a row; the predictor's number names another filter than the rows.
  let p = Predictor(predictor: 10, columns: 3)
  doAssert undone("", p) == ""
  doAssert undone("\0\1\2\3", p) == "\1\2\3"
  doAssert undone("\1\1\2\3\1\xff\2\0", p) == "\1\3\6\xff\1\1"
  doAssert undone("\2\1\2\3\2\1\1\xfe", p) == "\1\2\3\2\3\1"
  # Average: 10, 0+5, 0+2; then 1+5, 2+(6+5) div 2, 3+(7+2) div 2.
  doAssert undone("\3\x0a\0\0\3\1\2\3", p) == "\x0a\5\2\6\7\7"
  # Paeth: the row above is 1 5 9. 1+1=2; left 2, above 5, corner 1 guess 6: above, 5+1=6;
  # left 6, above 9, corner 5 guess 10: above, 9+1=10.
  doAssert undone("\0\1\5\x09\4\1\1\1", p) == "\1\5\x09\2\6\x0a"
  # Ties with the corner 5: 6 on the left and 3 above guess above; 3 and 6 guess left.
  doAssert undone("\0\5\3\0\4\1\0\0", p) == "\5\3\0\6\3\0"
  doAssert undone("\0\5\6\0\4\xfe\0\0", p) == "\5\6\0\3\3\0"
  # On the first row nothing lies above.
  doAssert undone("\4\1\2\3", p) == "\1\3\6"

block pngWidePixels:
  let rgb = Predictor(predictor: 15, colors: 3, columns: 2)
  doAssert undone("\1\1\2\3\1\1\1", rgb) == "\1\2\3\2\3\4"
  let deep = Predictor(predictor: 15, bitsPerComponent: 16, columns: 2)
  doAssert undone("\1\1\2\3\4", deep) == "\1\2\4\6"
  # A pixel of 12 bits takes two bytes, one of 1 bit takes one.
  let odd = Predictor(predictor: 15, colors: 3, bitsPerComponent: 4, columns: 2)
  doAssert undone("\1\1\2\3", odd) == "\1\2\4"
  let bilevel = Predictor(predictor: 15, bitsPerComponent: 1, columns: 9)
  doAssert undone("\1\1\2", bilevel) == "\1\3"

block pngCut:
  let p = Predictor(predictor: 12, columns: 3)
  doAssert decoded("\2\1\2\3\2\1", p) == cut("\1\2\3\2", 6), "a cut row is kept"
  doAssert decoded("\2\1\2\3\2", p) == cut("\1\2\3", 5)
  doAssert decoded("\2", p) == cut("", 1)
  let wide = Predictor(predictor: 15, columns: high(int) div 16)
  doAssert decoded("\4\1", wide) == cut("\1", 2)
  limitAt("\2\1\2\3\2\1\1\1", p, 5)
  limitAt("\2\1\2\3\2\1", p, 3)
  doAssert unpredict("\2\1\2\3\2\1\1\1".bytes, p, 6).data == "\1\2\3\2\3\4"

block pngDamaged:
  let p = Predictor(predictor: 12, columns: 3)
  const Good = "\2\1\2\3\2\1\1\1"
  doAssert decoded(Good & "\n", p) == damaged("\1\2\3\2\3\4", 8)
  doAssert decoded(Good & "\r\n", p) == damaged("\1\2\3\2\3\4", 8)
  doAssert decoded(Good & "\5\1\2\3" & Good, p) == damaged("\1\2\3\2\3\4", 8)
  doAssert decoded("\xff\1\2\3", p) == damaged("", 0)
  # Only the rows before the fault need room.
  doAssert unpredict("\2\1\2\3\5\1\2\3".bytes, p, 3) == damaged("\1\2\3", 4)
  limitAt("\2\1\2\3\5\1\2\3", p, 2)

block tiffByHand:
  proc tiff(bits, colors, columns: int): Predictor =
    Predictor(predictor: 2, colors: colors, bitsPerComponent: bits, columns: columns)

  doAssert undone("", tiff(8, 1, 3)) == ""
  doAssert undone("\1\2\xff\1\1\1", tiff(8, 1, 3)) == "\1\3\2\1\2\3"
  doAssert undone("\1\2\3\1\1\1", tiff(8, 3, 2)) == "\1\2\3\2\3\4"
  doAssert undone("\0\xff\0\1\xff\xff", tiff(16, 1, 3)) == "\0\xff\1\0\0\xff"
  # 1 bit: 1011 0110 1 sums to 1101 1011 0; the seven bits of padding stay.
  doAssert undone("\xb6\xff", tiff(1, 1, 9)) == "\xdb\x7f"
  # 2 bits, two colors: 01 10 | 11 01 | 01 00 sums to 01 10 | 00 11 | 01 11.
  doAssert undone("\x6d\x40", tiff(2, 2, 3)) == "\x63\x70"
  # 4 bits: 9 8 3 sums to 9 1 4.
  doAssert undone("\x98\x30", tiff(4, 1, 3)) == "\x91\x40"
  doAssert decoded("\1\2\3\1\1", tiff(8, 1, 3)) == cut("\1\3\6\1\2", 5),
    "a cut row is kept"
  doAssert decoded("\1\2\3", tiff(16, 1, 2)) == cut("\1\2\4", 3), "a cut sample is kept"
  limitAt("\1\2\3", tiff(8, 1, 3), 2)

block impossibleLayouts:
  for number in [2, 10, 15]:
    proc layout(colors, bits, columns: int): Predictor =
      Predictor(
        predictor: number, colors: colors, bitsPerComponent: bits, columns: columns
      )

    proc refused(p: Predictor): bool =
      decoded("", p) == damaged("", 0) and decoded("\0\1\2", p) == damaged("", 0)

    for bad in [0, -1, low(int)]:
      doAssert refused(layout(bad, 8, 1)) and refused(layout(1, bad, 1)) and
        refused(layout(1, 8, bad)), $bad
    for bad in [3, 12, 32, high(int)]:
      doAssert refused(layout(1, bad, 1)), $bad
    for huge in [
      layout(1, 1, high(int)),
      layout(high(int), 16, 1),
      layout(high(int), 16, high(int)),
      layout(high(int) div 4, 8, high(int) div 4),
    ]:
      doAssert refused(huge), $huge
    # The largest layout that fits, on data that holds a small part of one row.
    let small = decoded("\0\1", layout(1, 1, high(int) - 8))
    doAssert small == cut(small.data, 2) and small.data.len in 1 .. 2

block unknownPredictors:
  for number in [low(int), -1, 3, 9, 16, high(int)]:
    try:
      discard undone("\0a", Predictor(predictor: number))
      doAssert false, "expected predictor " & $number & " to be refused"
    except PdfUnsupportedError as error:
      doAssert error.feature == "predictor " & $number
  try:
    discard undone("\0a", Predictor(predictor: 7))
    doAssert false, "expected predictor 7 to be refused"
  except PdfUnsupportedError as error:
    doAssert error.feature == "predictor 7"

block randomRoundTrips:
  var rng = initRand(20261223)
  for bits in [1, 2, 4, 8, 16]:
    for colors in 1 .. 5:
      for columns in [1, 2, 3, 7, 16, 33]:
        let p = Predictor(colors: colors, bitsPerComponent: bits, columns: columns)
        let raw = rng.randomBytes(p.rowBytes * 7)
        var png = p
        png.predictor = 10 + rng.rand(5)
        var filters = [0'u8, 1, 2, 3, 4, 4, 4]
        rng.shuffle(filters)
        doAssert undone(pngPredicted(raw, png, filters), png) == raw, $png
        var tiff = p
        tiff.predictor = 2
        doAssert undone(tiffPredicted(raw, tiff), tiff) == raw, $tiff

block everyCut:
  var rng = initRand(15)
  for bits in [1, 4, 8, 16]:
    let png = Predictor(predictor: 15, colors: 3, bitsPerComponent: bits, columns: 5)
    let raw = rng.randomBytes(png.rowBytes * 6)
    let data = pngPredicted(raw, png, [4'u8, 3, 2, 1, 0, 4])
    for stop in 0 .. data.len:
      let output = unpredict(data.toOpenArrayByte(0, stop - 1), png, Room)
      let rows = (stop + png.rowBytes) div (png.rowBytes + 1)
      doAssert output.data.len == stop - rows and raw.startsWith(output.data), $png
      doAssert (output.status == dsWhole) == (stop mod (png.rowBytes + 1) == 0), $png
      output.checkFault(stop)
    var tiff = png
    tiff.predictor = 2
    let whole = undone(raw, tiff)
    for stop in 0 .. raw.len:
      let output = unpredict(raw.toOpenArrayByte(0, stop - 1), tiff, Room)
      let sure =
        if bits == 16:
          stop - stop mod 2
        else:
          stop
      doAssert output.data.len == stop and whole.startsWith(output.data[0 ..< sure]),
        $tiff
      doAssert (output.status == dsWhole) == (stop mod tiff.rowBytes == 0), $tiff
      output.checkFault(stop)

block fuzzTwin:
  var rng = initRand(4)
  for seed in codecSeeds():
    for stop in 0 .. seed.len:
      checkCodec(seed.toOpenArrayByte(0, stop - 1))
    for _ in 1 .. 2000:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] = rng.rand(char)
      checkCodec(damaged.bytes)
