## Before the decoders existed, importing them failed. Removing the check of a hex digit, an
## ASCII85 digit, group value, `z` or end mark, or of any cap breaks these cases. A cut run used
## to raise and keep nothing: dropping the copy of the bytes still there fails the cut-run cases.
## A leading `<~` used to be read as digits: not skipping it fails the start-mark case. A vertical
## tab used to be white space: putting it back into `White` fails the vertical-tab cases.

import std/[assertions, random, strutils]
import nimPDFio/limits
import nimPDFio/codecs/[ascii, runlength]
import ./fuzz/fcodec

const Room = 1 shl 20

template syntaxAt(decode: Decoder, s: string, expected: int) =
  block:
    let input = s
    try:
      discard decode(input.bytes, Room)
      doAssert false, "expected a syntax error for " & input.escape
    except PdfSyntaxError as error:
      doAssert error.offset == expected, error.msg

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
  proc hex(s: string): string =
    asciiHexDecode(s.bytes, Room)

  doAssert hex("") == "" and hex(">") == "" and hex(" \0\t\n\f\r") == ""
  syntaxAt(asciiHexDecode, "\v", 0)
  syntaxAt(asciiHexDecode, "48\v65>", 2)
  doAssert hex("48656C6c6F>") == "Hello"
  doAssert hex("4 8\r\n65 6C6c 6F") == "Hello"
  doAssert hex("487>") == "Hp" and hex("487") == "Hp"
  doAssert hex("48>zz") == "H", "data after the end mark is not read"
  syntaxAt(asciiHexDecode, "48g0>", 2)
  syntaxAt(asciiHexDecode, "4~>", 1)
  limitAt(asciiHexDecode, "487", 1)
  limitAt(asciiHexDecode, "4", 0)

block ascii85:
  proc a85(s: string): string =
    ascii85Decode(s.bytes, Room)

  doAssert a85("") == "" and a85("~>") == "" and a85(" \0\t\n\f\r") == ""
  doAssert a85("<~87cURDZ~>") == "Hello"
  doAssert a85(" \t\n<~87cURDZ~>") == "Hello" and a85("<~") == "" and a85("<~>") == ""
  syntaxAt(ascii85Decode, "\v", 0)
  syntaxAt(ascii85Decode, "9jqo^\v", 5)
  syntaxAt(ascii85Decode, "9jqo^~\v>", 5)
  doAssert a85("9jqo^~>") == "Man "
  doAssert a85("87cURD]i,\"Ebo80~>") == "Hello World!"
  doAssert a85("9 jq\r\no^ ~\n>") == "Man " and a85("9jqo^") == "Man "
  doAssert a85("9jqo^~") == "Man " and a85("9jqo^~ ") == "Man "
  doAssert a85("9jqo^~>{{") == "Man ", "data after the end mark is not read"
  # Digits 24, 73, 80, 78, 61 stand for "Man "; the first two, three and four for its start.
  doAssert a85("9`~>") == "M" and a85("9jn~>") == "Ma" and a85("9jqo~>") == "Man"
  doAssert a85("z!!!!!z~>") == "\0".repeat(12)
  doAssert a85("s8W-!~>") == "\xff\xff\xff\xff"
  # Cut inside the group above: "s8" and digits of the highest value would pass 32 bits.
  doAssert a85("s8") == "\xff" and a85("s8W") == "\xff\xff" and
    a85("s8W-") == "\xff\xff\xff"
  doAssert a85("9jqo^9") == "Man " and a85("u") == "", "one digit holds no whole byte"
  syntaxAt(ascii85Decode, "9jqo^9~>", 6)
  syntaxAt(ascii85Decode, "s8W-\"~>", 4)
  syntaxAt(ascii85Decode, "uuuuu", 4)
  syntaxAt(ascii85Decode, "uu~>", 2)
  syntaxAt(ascii85Decode, "9jz", 2)
  syntaxAt(ascii85Decode, "9jv", 2)
  syntaxAt(ascii85Decode, "9jqo^\x80", 5)
  syntaxAt(ascii85Decode, "9jqo^~ x>", 5)
  limitAt(ascii85Decode, "9jqo^", 3)
  limitAt(ascii85Decode, "9jqo^z", 7)
  limitAt(ascii85Decode, "9jqo^9jn", 5)

block runLength:
  proc runs(s: string): string =
    runLengthDecode(s.bytes, Room)

  doAssert runs("") == "" and runs("\x80") == ""
  doAssert runs("\x02abc\xfed\x80") == "abcddd"
  doAssert runs("\x00a\xffb") == "abb", "the end mark is missing"
  doAssert runs("\x00a\x80\x05") == "a", "data after the end mark is not read"
  doAssert runs("\x81x") == "x".repeat(128)
  doAssert runs("\x7f" & "y".repeat(128)) == "y".repeat(128)
  doAssert runs("\x05ab") == "ab", "a run cut short keeps the bytes that are there"
  doAssert runs("\x00a\x02bc") == "abc"
  doAssert runs("\xffb") == "bb", "the input ends after the repeat byte"
  doAssert runs("\xffb\x02ab") == "bbab"
  doAssert runs("\x00") == "" and runs("\xfe") == "" and runs("\x00a\xfe") == "a"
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
  # A cut input gives the start of the data. Only the last byte can differ, when it comes from
  # half a hex pair or part of an ASCII85 group.
  var rng = initRand(85)
  let data = rng.randomData(200)
  for codec in Codecs:
    let encoded = codec.encode(data)
    var last = 0
    for stop in 0 .. encoded.len:
      try:
        let output = codec.decode(encoded.toOpenArrayByte(0, stop - 1), Room)
        let sure = max(0, output.len - 1)
        doAssert output.len >= last and data.startsWith(output[0 ..< sure]), codec.name
        last = output.len
      except PdfSyntaxError:
        doAssert false, codec.name & ": " & getCurrentExceptionMsg()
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
