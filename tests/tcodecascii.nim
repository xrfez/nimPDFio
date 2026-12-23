## Before the decoders existed, importing them failed. Removing the check of a hex digit, an
## ASCII85 digit, group value, `z` or end mark, or of any cap breaks these cases. A cut run used
## to raise and keep nothing: dropping the copy of the bytes still there fails the cut-run cases.
## A leading `<~` used to be read as digits: not skipping it fails the start-mark case. A vertical
## tab used to be white space: putting it back into `White` fails the vertical-tab cases.
## A fault used to raise and lose what came before it, and cut data looked like whole data: the
## `damaged` and `cut` cases fail without the status. A group cut short was padded as if it had
## been closed: keeping all its bytes fails the cases of broken-off groups.

import std/[assertions, random, strutils]
import nimPDFio/limits
import nimPDFio/codecs/[ascii, decoded, runlength]
import ./fuzz/fcodec

const Room = 1 shl 20

proc whole(data: string): Decoded =
  Decoded(data: data)

proc cut(data: string, offset: int): Decoded =
  Decoded(data: data, status: dsCut, offset: offset)

proc damaged(data: string, offset: int): Decoded =
  Decoded(data: data, status: dsDamaged, offset: offset)

template limitAt(decode: Decoder, s: string, room: int) =
  block:
    let input = s
    try:
      discard decode(input.bytes, room)
      doAssert false, "expected a limit error for " & input.escape
    except PdfLimitError as error:
      doAssert error.limit == "maxDecodedStreamBytes", error.msg

proc randomData(rng: var Rand, size: int): string =
  ## Bytes with the repeats and zeros that run lengths and `z` need.
  result = newString(size)
  for i in 0 ..< size:
    result[i] =
      case rng.rand(3)
      of 0:
        '\0'
      of 1:
        (if i > 0: result[i - 1] else: '\xff')
      else:
        rng.rand(char)

block asciiHex:
  proc hex(s: string): Decoded =
    asciiHexDecode(s.bytes, Room)

  doAssert hex(">") == whole("")
  doAssert hex("") == cut("", 0) and hex(" \0\t\n\f\r") == cut("", 6)
  doAssert hex("48656C6c6F>") == whole("Hello")
  doAssert hex("4 8\r\n65 6C6c 6F>") == whole("Hello")
  doAssert hex("48656C6c6F") == cut("Hello", 10)
  doAssert hex("487>") == whole("Hp")
  doAssert hex("487") == cut("H", 3), "the other half of the last byte is not known"
  doAssert hex("48>zz") == whole("H"), "data after the end mark is not read"
  doAssert hex("\v") == damaged("", 0) and hex("48\v65>") == damaged("H", 2)
  doAssert hex("48g0>") == damaged("H", 2) and hex("487g>") == damaged("H", 3)
  doAssert hex("4~>") == damaged("", 1)
  limitAt(asciiHexDecode, "4865", 1)
  limitAt(asciiHexDecode, "487>", 1)
  limitAt(asciiHexDecode, "4>", 0)
  limitAt(asciiHexDecode, "4865g", 1)

block ascii85:
  proc a85(s: string): Decoded =
    ascii85Decode(s.bytes, Room)

  doAssert a85("~>") == whole("") and a85("<~~>") == whole("")
  doAssert a85("") == cut("", 0) and a85(" \0\t\n\f\r") == cut("", 6)
  doAssert a85("<~") == cut("", 2) and a85("<~>") == cut("", 3)
  doAssert a85("<~87cURDZ~>") == whole("Hello")
  doAssert a85(" \t\n<~87cURDZ~>") == whole("Hello")
  doAssert a85("9jqo^~>") == whole("Man ") and a85("9 jq\r\no^ ~\n>") == whole("Man ")
  doAssert a85("87cURD]i,\"Ebo80~>") == whole("Hello World!")
  doAssert a85("9jqo^~>{{") == whole("Man "), "data after the end mark is not read"
  doAssert a85("9jqo^") == cut("Man ", 5) and a85("9jqo^~") == cut("Man ", 6)
  doAssert a85("9jqo^~ ") == cut("Man ", 7)
  # Digits 24, 73, 80, 78, 61 stand for "Man "; the first two, three and four for its start.
  doAssert a85("9`~>") == whole("M") and a85("9jn~>") == whole("Ma")
  doAssert a85("9jqo~>") == whole("Man")
  doAssert a85("z!!!!!z~>") == whole("\0".repeat(12))
  doAssert a85("s8W-!~>") == whole("\xff\xff\xff\xff")

block ascii85BrokenGroups:
  proc a85(s: string): Decoded =
    ascii85Decode(s.bytes, Room)

  # "9jq" starts "Man " and also "Mal" and "Mam", so only its first two bytes are sure.
  doAssert a85("9jq") == cut("Ma", 3) and a85("9j") == cut("M", 2)
  doAssert a85("9jqo^9") == cut("Man ", 6), "one digit holds no whole byte"
  doAssert a85("9jqo^87") == cut("Man H", 7)
  doAssert a85("m+Y8") == cut("\xec\xdb", 4), "the third byte was M or N"
  # Digits of the highest value after "s8" would pass 32 bits.
  doAssert a85("s8") == cut("\xff", 2) and a85("s8W") == cut("\xff\xff", 3)
  doAssert a85("s8W-") == cut("\xff\xff\xff", 4)
  # The `~` shows that the encoder closed the group.
  doAssert a85("87cURDZ~") == cut("Hello", 8)
  doAssert a85("87cURDZ~endstream") == damaged("Hello", 7)
  doAssert a85("87cURDZ{") == damaged("Hell", 7), "no digit was left out on purpose"

block ascii85Damaged:
  proc a85(s: string): Decoded =
    ascii85Decode(s.bytes, Room)

  const Hello = "87cURD]i,\"Ebo80"
  doAssert a85(Hello & "!~>") == damaged("Hello World!", 16)
  doAssert a85(Hello & "~endstream") == damaged("Hello World!", 15)
  doAssert a85("\v") == damaged("", 0) and a85("9jqo^\v") == damaged("Man ", 5)
  doAssert a85("9jqo^\x80") == damaged("Man ", 5)
  doAssert a85("9jqo^~\v>") == damaged("Man ", 5)
  doAssert a85("9jqo^~ x>") == damaged("Man ", 5)
  doAssert a85("9jqo^9~>") == damaged("Man ", 6)
  doAssert a85("9jz") == damaged("M", 2) and a85("9jv") == damaged("M", 2)
  # Groups of more than 32 bits.
  doAssert a85("9jqo^s8W-\"~>") == damaged("Man ", 9) and a85("uuuuu") == damaged("", 4)
  doAssert a85("uu~>") == damaged("", 2) and a85("uu") == damaged("", 2)
  limitAt(ascii85Decode, "9jqo^", 3)
  limitAt(ascii85Decode, "9jqo^z", 7)
  limitAt(ascii85Decode, "9jqo^9jn~>", 5)
  limitAt(ascii85Decode, "9jqo^9jq", 5)
  limitAt(ascii85Decode, "9jqo^{", 3)

block runLength:
  proc runs(s: string): Decoded =
    runLengthDecode(s.bytes, Room)

  doAssert runs("\x80") == whole("") and runs("") == cut("", 0)
  doAssert runs("\x02abc\xfed\x80") == whole("abcddd")
  doAssert runs("\x00a\x80\x05") == whole("a"), "data after the end mark is not read"
  doAssert runs("\x81x\x80") == whole("x".repeat(128))
  doAssert runs("\x7f" & "y".repeat(128) & "\x80") == whole("y".repeat(128))
  doAssert runs("\x00a\xffb") == cut("abb", 4), "the end mark is missing"
  doAssert runs("\x05ab") == cut("ab", 3),
    "a run cut short keeps the bytes that are there"
  doAssert runs("\x00a\x02bc") == cut("abc", 5)
  doAssert runs("\xffb\x02ab") == cut("bbab", 5)
  doAssert runs("\x00") == cut("", 1) and runs("\xfe") == cut("", 1)
  doAssert runs("\x00a\xfe") == cut("a", 3)
  limitAt(runLengthDecode, "\x02abc", 2)
  limitAt(runLengthDecode, "\x05ab", 1)
  limitAt(runLengthDecode, "\x00a\xfed", 3)

block randomRoundTrips:
  var rng = initRand(20261223)
  for size in 0 .. 300:
    let data = rng.randomData(size)
    for codec in Codecs:
      codec.checkRoundTrip(data)

block everyCut:
  # A cut input gives the start of the data, less than a group short of all that was there, and
  # never a byte that the data does not have.
  var rng = initRand(85)
  let data = rng.randomData(200)
  for codec in Codecs:
    let encoded = codec.encode(data)
    var last = 0
    for stop in 0 ..< encoded.len:
      let output = codec.decode(encoded.toOpenArrayByte(0, stop - 1), Room)
      doAssert output == cut(output.data, stop), codec.name
      doAssert output.data.len >= last and data.startsWith(output.data), codec.name
      last = output.data.len
    doAssert last == data.len, codec.name

block fuzzTwin:
  var rng = initRand(3)
  for seed in codecSeeds():
    for stop in 0 .. seed.len:
      checkCodec(seed.toOpenArrayByte(0, stop - 1))
    for _ in 1 .. 3000:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] = rng.rand(char)
      checkCodec(damaged.bytes)
