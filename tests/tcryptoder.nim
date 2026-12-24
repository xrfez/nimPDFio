## Checks the reader of tagged values row by row against odd input, and against what
## `openssl asn1parse` shows of a certificate and of signatures that openssl makes. Without
## openssl that part is skipped, except on Linux with CI set, where it fails.
##
## Each of these was removed alone, and the block named failed:
## the end of the range in `next`, `optional` and `expectEnd`, the tag in `expect` and `optional`,
## entering a plain value: `walking`; the tag to enter, and that a wrapper holds one value:
## `wrappers`; an INTEGER without content: `partOfTheData`; the end, the
## size, padding and needless length of a tag in several bytes: `tagNumbers`; the same of a
## length, nine bytes, a value longer than its parent: `lengths`; a missing, a halved and a stray
## end mark, an unknown length on a plain value: `unknownLengths`; both checks of the depth:
## `nesting`; a universal tag of another kind, a constructed value where none may be:
## `booleans`; numbers that are too big, negative or padded: `integers`; the count of unused bits,
## bits after them, clearing them, whole bytes: `bitStrings`; the tag of a part: `bitStrings`;
## content in a NULL: `nulls`; padded, cut, empty and large numbers: `objectIdentifiers`; each
## check of UTF-8, of ASCII and of two-byte characters: `texts`; each range, digit, bound and zone
## of a time: `instants`; the point of a strict fraction and its last digit: `instants`; the
## OCTET STRING and the own tag as the tag of a part of a text or a time: `texts`, `instants`; both
## orders of a SET, that they hold from its first value on, that values with different tags go by
## tag and those that share one by their bytes, and the check when a SET ends: `strictSets`; each kind's strict form: the block of that kind; going into values, and damage
## inside: `nesting`, `strictAllThrough`.

import std/[assertions, options, os, osproc, random, strutils, tempfiles, times]
import nimPDFio/[limits, objects]
import nimPDFio/crypto/der
import ./fuzz/fsignder

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc only(data: string): DerValue =
  ## The one value that `data` consists of.
  var c = initDerCursor(data.bytes)
  result = c.next(data.bytes)
  c.expectEnd()

proc strict(data: string): bool =
  data.only.isStrictDer(data.bytes)

template refused(at: int, words: string, body: untyped) =
  ## The body raises an error with this place and these words.
  var said = ""
  try:
    discard body
  except PdfSyntaxError as e:
    said = e.msg
    doAssert e.offset == at, "wrong place: " & e.msg
  doAssert words in said, "expected '" & words & "', got '" & said & "'"

template tooDeep(body: untyped) =
  var limit = ""
  try:
    discard body
  except PdfLimitError as e:
    limit = e.limit
  doAssert limit == "maxDepth", "nesting past the limit was accepted"

proc ended(c: DerCursor): bool =
  c.expectEnd()
  result = true

proc nullChecked(data: string): bool =
  data.only.checkNull()
  result = true

block walking:
  let data = tlv(0x30, hex"02 01 05", tlv(0xa1, hex"04 02 41 42"), hex"05 00") & "rest"
  var outer = initDerCursor(data.bytes)
  let whole = outer.expect(data.bytes, DerSequence)
  doAssert whole.constructed and whole.whole == 0 .. 12 and whole.content == 2 .. 12
  doAssert outer.hasMore, "bytes after a value are the caller's to notice"
  refused(13, "unexpected bytes", outer.ended)

  var inner = whole.enter
  doAssert inner.optional(data.bytes, contextTag(1)).isNone
  doAssert inner.expect(data.bytes, DerInteger).readInt(data.bytes) == 5
  let before = inner
  refused(5, "expected universal tag 16, found context tag 1"):
    inner.expect(data.bytes, DerSequence)
  doAssert inner == before, "the cursor moved although the call raised"
  let explicit = inner.optional(data.bytes, contextTag(1)).get
  doAssert explicit.whole == 5 .. 10 and explicit.content == 7 .. 10
  var wrapped = explicit.enter
  doAssert wrapped.next(data.bytes).readBytes(data.bytes) == "AB"
  doAssert wrapped.ended
  inner.expect(data.bytes, DerNull).checkNull()
  doAssert not inner.hasMore and inner.ended
  doAssert inner.optional(data.bytes, DerNull).isNone
  refused(13, "a value is missing", inner.next(data.bytes))
  refused(0, "holds no values", hex"04 00".only.enter)

block wrappers:
  let wrapped = tlv(0xa0, hex"02 01 05")
  doAssert wrapped.only.unwrapped(wrapped.bytes).readInt(wrapped.bytes) == 5
  refused(2, "a value is missing", tlv(0xa0).only.unwrapped(tlv(0xa0).bytes))
  let two = tlv(0xa0, hex"05 00", hex"05 00")
  refused(4, "unexpected bytes", two.only.unwrapped(two.bytes))
  doAssert wrapped.only.enter(contextTag(0)).hasMore
  refused(0, "expected universal tag 16, found context tag 0"):
    wrapped.only.enter(DerSequence)

block partOfTheData:
  # The place of an error counts from the start of the data, not of the range.
  let data = "ab" & tlv(0x04, hex"02 01 07" & hex"02 00") & "cd"
  var c = initDerCursor(data.bytes, 2 .. 8)
  let wrapper = c.expect(data.bytes, DerOctetString)
  doAssert c.ended
  c = initDerCursor(data.bytes, wrapper.content)
  doAssert c.next(data.bytes).readInt(data.bytes) == 7
  let empty = c.next(data.bytes)
  refused(7, "without content", empty.readInt(data.bytes))
  c = initDerCursor(data.bytes, empty.content)
  doAssert not c.hasMore

block tagNumbers:
  let tags = [
    (hex"5f 1f 00", DerTag(class: dcApplication, number: 31), true),
    (hex"df 87 ff ff ff 7f 00", DerTag(class: dcPrivate, number: int32.high), true),
    (hex"1f 1f 00", DerTag(number: 31), true),
    (hex"9f 80 1f 00", contextTag(31), false), # Padded.
    (hex"9f 80 80 80 80 80 80 80 80 80 80 1f 00", contextTag(31), false),
    (hex"1f 05 00", DerNull, false), # Fits the first byte.
  ]
  for (data, tag, isStrict) in tags:
    doAssert data.only.tag == tag, $data.only.tag
    doAssert data.strict == isStrict, $tag
  refused(1, "too large", hex"1f 88 80 80 80 00 00".only)
  refused(1, "too large", hex"1f ff ff ff ff ff ff ff ff ff ff 7f 00".only)
  refused(1, "a tag is cut off", hex"1f 81".only)
  refused(1, "a tag is cut off", hex"1f".only)

block lengths:
  for data in [
    hex"04 81 01 41", hex"04 82 00 01 41", hex"04 88 00 00 00 00 00 00 00 01 41"
  ]:
    doAssert data.only.readBytes(data.bytes) == "A"
    doAssert not data.strict, "a length in more bytes than needed is strict"
  let long = tlv(0x04, 'x'.repeat(127))
  doAssert long.strict and long.only.content == 2 .. 128
  for size in [128, 255, 256, 5000]:
    let data = tlv(0x04, 'x'.repeat(size))
    doAssert data.strict and data.only.content.len == size
  let padded = hex"04 82 00 80" & 'x'.repeat(128)
  doAssert padded.only.content.len == 128 and not padded.strict

  refused(1, "longer than", hex"04 02 41".only)
  refused(1, "longer than", hex"04 88 ff ff ff ff ff ff ff ff 41".only)
  refused(1, "longer than", hex"04 88 7f ff ff ff ff ff ff ff 41".only)
  refused(1, "a length of 9 bytes", hex"04 89 00 00 00 00 00 00 00 00 01 41".only)
  refused(1, "a length of 127 bytes", ("\x04\xff" & 'x'.repeat(200)).only)
  refused(1, "a length is cut off", hex"04 82 01".only)
  refused(1, "a length is missing", hex"04".only)

block childLongerThanParent:
  # The input goes on, so only the parent's end is in the way.
  let data = tlv(0x30, hex"04 03 41") & "BC"
  var outer = initDerCursor(data.bytes)
  var inner = outer.next(data.bytes).enter
  refused(3, "longer than what it stands in", inner.next(data.bytes))
  doAssert not outer.next(hex"30 03 04 03 41 04 00".bytes).constructed

block unknownLengths:
  let data = endless(0x30, endless(0xa0, hex"04 01 41"), hex"05 00") & "rest"
  var c = initDerCursor(data.bytes)
  let outer = c.next(data.bytes)
  doAssert outer.content == 2 .. 10, "content: " & $outer.content
  doAssert outer.whole == 0 .. 12, "whole: " & $outer.whole
  doAssert not outer.isStrictDer(data.bytes)
  var inner = outer.enter
  let nested = inner.next(data.bytes)
  doAssert nested.content == 4 .. 6 and nested.whole == 2 .. 8
  doAssert inner.next(data.bytes).tag == DerNull
  doAssert inner.ended
  refused(14, "longer than", c.next(data.bytes))

  doAssert endless(0x30).only.content.len == 0
  # Zeros inside a value with a length are no end mark.
  doAssert endless(0x30, hex"04 02 00 00", hex"04 00").only.content.len == 6

  refused(0, "without an end mark", hex"30 80 05 00".only)
  refused(0, "without an end mark", hex"30 80 30 80 05 00".only)
  refused(4, "an end mark that ends nothing", hex"30 80 05 00 00".only)
  refused(0, "holds no others", hex"04 80 41 00 00".only)
  refused(2, "holds no others", hex"30 80 04 80 00 00 00 00".only)
  refused(2, "an end mark that ends nothing", hex"30 80 00".only) # Half a mark.
  # Its parent ends before the end mark.
  let cut = hex"30 04 30 80 05 00 00 00"
  c = initDerCursor(cut.bytes)
  inner = c.next(cut.bytes).enter
  refused(2, "without an end mark", inner.next(cut.bytes))
  refused(0, "an end mark that ends nothing", hex"00 00".only)

block nesting:
  proc depthOf(data: string, limits = PdfLimits()): int =
    ## Steps into one value after the other.
    result = 0
    var c = initDerCursor(data.bytes, limits)
    while c.hasMore:
      c = c.next(data.bytes).enter
      inc result

  var known, unknown = ""
  for _ in 1 .. 64:
    known = tlv(0x30, known)
    unknown = endless(0x30, unknown)
  doAssert known.depthOf == 64 and unknown.depthOf == 64
  doAssert known.strict and not unknown.strict
  let (deepKnown, deepUnknown) = (tlv(0x30, known), endless(0x30, unknown))
  tooDeep deepKnown.depthOf
  tooDeep deepUnknown.only
  tooDeep deepKnown.strict
  doAssert deepKnown.depthOf(PdfLimits(maxDepth: 65)) == 65
  tooDeep hex"30 02 05 00".depthOf(PdfLimits(maxDepth: 1))
  tooDeep hex"05 00".depthOf(PdfLimits(maxDepth: 0))
  # Many levels take no stack.
  tooDeep "\x30\x80".repeat(1_000_000).only
  # Parts of a string count as levels too.
  var parts = hex"04 01 41"
  for _ in 1 .. 64:
    parts = tlv(0x24, parts)
  tooDeep parts.only.readBytes(parts.bytes)

block booleans:
  proc read(data: string): bool =
    data.only.readBool(data.bytes)

  doAssert hex"01 01 ff".read and hex"01 01 ff".strict
  doAssert not hex"01 01 00".read and hex"01 01 00".strict
  doAssert hex"01 01 01".read and not hex"01 01 01".strict
  for data in [hex"01 00", hex"01 02 ff ff"]:
    refused(0, "a BOOLEAN of", data.read)
    doAssert not data.strict
  refused(0, "expected universal tag 1, found universal tag 2", hex"02 01 01".read)
  refused(0, "holds values where it must not", hex"a1 03 01 01 ff".read)
  doAssert not hex"21 03 01 01 ff".strict
  doAssert hex"81 01 ff".read, "a tag of the caller's own is read as the caller says"

block integers:
  proc read(data: string): int =
    data.only.readInt(data.bytes)

  proc big(data: string): string =
    data.only.readUnsigned(data.bytes)

  for (data, value) in {
    hex"02 01 00": 0,
    hex"02 01 7f": 127,
    hex"02 02 00 80": 128,
    hex"02 01 80": -128,
    hex"02 01 ff": -1,
    hex"02 02 ff 7f": -129,
    hex"02 04 7f ff ff ff": int(int32.high),
  }:
    doAssert data.read == value and data.strict, $value
  for (data, value) in {
    hex"02 02 00 05": 5,
    hex"02 02 ff 80": -128,
    hex"02 03 00 00 00": 0,
    hex"02 0b 00 00 00 00 00 00 00 00 00 01 00": 256,
  }:
    doAssert data.read == value and not data.strict, $value
  when sizeof(int) == 8:
    doAssert hex"02 08 7f ff ff ff ff ff ff ff".read == int.high
    doAssert hex"02 08 80 00 00 00 00 00 00 00".read == int.low
  refused(0, "an INTEGER of 9 bytes", hex"02 09 00 80 00 00 00 00 00 00 00".read)
  refused(0, "an INTEGER of 9 bytes", hex"02 09 ff 7f 00 00 00 00 00 00 00".read)

  doAssert hex"02 09 00 80 00 00 00 00 00 00 01".big == hex"80 00 00 00 00 00 00 01"
  doAssert hex"02 03 00 00 05".big == "\5"
  doAssert hex"02 01 00".big == "\0"
  doAssert hex"82 01 07".big == "\7"
  refused(0, "a negative INTEGER", hex"02 01 80".big)
  refused(0, "a negative INTEGER", hex"02 02 ff ff".big)
  refused(0, "without content", hex"02 00".read)
  refused(0, "without content", hex"02 00".big)
  refused(0, "found universal tag 4", hex"04 01 05".big)
  refused(0, "holds values where it must not", hex"a2 03 02 01 05".read)
  doAssert not hex"02 00".strict and not hex"0a 02 00 05".strict and hex"0a 01 05".strict

block bitStrings:
  proc read(data: string): DerBits =
    data.only.readBits(data.bytes)

  proc whole(data: string): string =
    data.only.readBitBytes(data.bytes)

  doAssert hex"03 03 00 41 42".whole == "AB" and hex"03 03 00 41 42".strict
  doAssert hex"03 02 05 a0".read == DerBits(bytes: "\xa0", unused: 5)
  doAssert hex"03 02 05 a0".strict
  doAssert hex"03 01 00".read == DerBits() and hex"03 01 00".strict
  doAssert hex"03 02 05 bf".read == DerBits(bytes: "\xa0", unused: 5),
    "bits were left on"
  doAssert not hex"03 02 05 bf".strict, "unused bits that are set are strict"
  refused(0, "not whole bytes", hex"03 02 05 a0".whole)
  refused(2, "9 unused bits", hex"03 02 09 00".read)
  refused(2, "8 unused bits", hex"03 02 08 00".read)
  refused(2, "1 unused bits", hex"03 01 01".read)
  refused(0, "without content", hex"03 00".read)
  refused(0, "found universal tag 4", hex"04 02 00 41".read)
  for data in [hex"03 02 08 00", hex"03 01 01", hex"03 00"]:
    doAssert not data.strict

  let parts = tlv(0x23, hex"03 02 00 41", hex"03 02 04 f0")
  doAssert parts.read == DerBits(bytes: "A\xf0", unused: 4) and not parts.strict
  let early = tlv(0x23, hex"03 02 04 f0", hex"03 02 00 41")
  refused(8, "goes on after unused bits", early.read)
  let other = tlv(0x23, hex"04 02 00 41")
  refused(2, "expected universal tag 3", other.read)

block octetStrings:
  proc read(data: string): string =
    data.only.readBytes(data.bytes)

  doAssert hex"04 00".read == "" and hex"04 00".strict
  let parts = [
    tlv(0x24, hex"04 02 41 42", hex"04 00", hex"04 01 43"),
    endless(0x24, hex"04 02 41 42", hex"04 01 43"),
    endless(0x24, endless(0x24, hex"04 01 41", hex"04 01 42"), tlv(0x24, hex"04 01 43")),
    endless(0xa0, hex"04 02 41 42", hex"04 01 43"),
  ]
  for data in parts:
    doAssert data.read == "ABC", data.toHex
    doAssert not data.strict, data.toHex
  doAssert hex"24 00".read == ""
  refused(
    2, "expected universal tag 4, found universal tag 2", hex"24 03 02 01 41".read
  )
  refused(0, "expected universal tag 4, found universal tag 12", hex"0c 01 41".read)
  refused(
    2, "expected universal tag 4, found universal tag 12", hex"24 03 0c 01 41".read
  )

block nulls:
  doAssert hex"05 00".nullChecked and hex"05 00".strict
  refused(0, "a NULL with content", hex"05 01 00".nullChecked)
  doAssert not hex"05 01 00".strict
  refused(0, "found universal tag 4", hex"04 00".nullChecked)

block objectIdentifiers:
  proc read(data: string): string =
    data.only.readOid(data.bytes)

  for (data, text) in {
    hex"06 09 2a 86 48 86 f7 0d 01 07 02": "1.2.840.113549.1.7.2",
    hex"06 01 00": "0.0",
    hex"06 01 27": "0.39",
    hex"06 01 28": "1.0",
    hex"06 01 4f": "1.39",
    hex"06 01 50": "2.0",
    hex"06 02 88 37": "2.999",
    hex"06 0b 2a 81 ff ff ff ff ff ff ff ff 7f": "1.2.18446744073709551615",
  }:
    doAssert data.read == text, data.read
    doAssert data.strict, text
  for data in [hex"06 00", hex"06 03 2a 80 01", hex"06 02 80 2a", hex"06 02 2a 86"]:
    refused(0, "a damaged OBJECT IDENTIFIER", data.read)
    doAssert not data.strict, data.toHex
  # 2 to the power of 64 is DER, but more than a call can tell.
  let large = hex"06 0b 2a 82 80 80 80 80 80 80 80 80 00"
  refused(12, "more than 64 bits", large.read)
  doAssert large.strict
  refused(0, "found universal tag 13", hex"0d 01 01".read)
  doAssert hex"0d 01 01".strict and not hex"0d 02 80 01".strict

block texts:
  proc read(data: string): string =
    data.only.readText(data.bytes)

  for (data, text) in {
    tlv(0x0c, "Zürich 東京 𝄞"): "Zürich 東京 𝄞",
    tlv(0x13, "Example Co. (1)"): "Example Co. (1)",
    tlv(0x16, "a@b.c\0"): "a@b.c\0",
    tlv(0x14, "Z\xfcrich"): "Zürich",
    hex"1e 06 00 41 67 71 26 03": "A東☃".replace("☃", "\u2603"),
    hex"1e 00": "",
  }:
    doAssert data.read == text, data.toHex
    doAssert data.strict, data.toHex
  let sign = tlv(0x13, "a@b*")
  doAssert sign.read == "a@b*" and not sign.strict
  let parts = tlv(0x2c, hex"04 01 c3", hex"04 01 a4")
  doAssert parts.read == "ä" and not parts.strict
  # Parts tagged as the string itself, at any depth, and among OCTET STRINGs.
  for data in [
    tlv(0x2c, hex"0c 02 41 42", hex"0c 00"),
    endless(0x2c, hex"04 01 41", endless(0x2c, hex"0c 01 42")),
  ]:
    doAssert data.read == "AB" and not data.strict, data.toHex
  refused(
    2,
    "expected universal tag 12, found universal tag 19",
    tlv(0x2c, hex"13 01 41").read,
  )
  let hiddenParts = tlv(0xa2, hex"16 01 61", hex"04 01 62")
  doAssert hiddenParts.only.readText(hiddenParts.bytes, DerIa5String) == "ab"

  for data in [
    hex"0c 01 ff", # No UTF-8 at all.
    hex"0c 01 c3",
    hex"0c 03 e0 9f bf", # Longer than needed.
    hex"0c 04 f0 8f bf bf",
    hex"0c 03 ed a0 80", # Half a surrogate pair.
    hex"0c 04 f4 90 80 80", # Past the last character.
    hex"0c 04 f5 80 80 80",
    hex"13 01 e4",
    hex"16 01 80",
    hex"1e 03 00 41 00",
    hex"1e 04 d8 34 dd 1e",
  ]:
    refused(0, "damaged text", data.read)
    doAssert not data.strict, data.toHex
  for data in [
    hex"0c 03 e0 a0 80",
    hex"0c 03 ed 9f bf",
    hex"0c 04 f0 90 80 80",
    hex"0c 04 f4 8f bf bf",
  ]:
    doAssert data.read == data.substr(2) and data.strict, data.toHex
  refused(0, "expected text, found universal tag 4", hex"04 01 41".read)
  refused(0, "expected text, found context tag 2", hex"82 01 41".read)
  # A name in a certificate's list of names: [2] stands for an IA5String.
  let host = tlv(0x82, "example.org")
  doAssert host.only.readText(host.bytes, DerIa5String) == "example.org"
  let wrong = hex"04 01 41"
  refused(0, "expected universal tag 22"):
    wrong.only.readText(wrong.bytes, DerIa5String)

block instants:
  proc read(data: string): string =
    data.only.readTime(data.bytes).utc.format("yyyy-MM-dd'T'HH:mm:ss'.'fffffffff")

  proc check(lead: int, written, expected: string, isStrict: bool) =
    let data = tlv(lead, written)
    let got = data.read
    let whole =
      if '.' in expected:
        expected
      else:
        expected & ".000000000"
    doAssert got == whole, written & " read as " & got
    doAssert data.strict == isStrict, written

  check(0x17, "261224101112Z", "2026-12-24T10:11:12", true)
  check(0x17, "500101000000Z", "1950-01-01T00:00:00", true)
  check(0x17, "491231235959Z", "2049-12-31T23:59:59", true)
  check(0x17, "2612241011Z", "2026-12-24T10:11:00", false)
  check(0x17, "261224001112+0100", "2026-12-23T23:11:12", false)
  check(0x17, "261224101112-0130", "2026-12-24T11:41:12", false)
  check(0x17, "2612241011+0000", "2026-12-24T10:11:00", false)
  check(0x17, "240229000000Z", "2024-02-29T00:00:00", true)
  check(0x18, "20500101000000Z", "2050-01-01T00:00:00", true)
  check(0x18, "20261224101112.5Z", "2026-12-24T10:11:12.500000000", true)
  check(0x18, "20261224101112.05Z", "2026-12-24T10:11:12.050000000", true)
  check(0x18, "20261224101112.0000000001Z", "2026-12-24T10:11:12", true)
  check(0x18, "20261224101112.50Z", "2026-12-24T10:11:12.500000000", false)
  check(0x18, "20261224101112.0Z", "2026-12-24T10:11:12", false)
  check(0x18, "20261224101112,5Z", "2026-12-24T10:11:12.500000000", false)
  check(0x18, "20261224101112.5+0000", "2026-12-24T10:11:12.500000000", false)
  check(0x18, "20261224101112,1234567899Z", "2026-12-24T10:11:12.123456789", false)
  check(0x18, "2026122410Z", "2026-12-24T10:00:00", false)
  check(0x18, "202612241011+01", "2026-12-24T09:11:00", false)

  for (lead, written) in {
    0x17: "260231000000Z", # 31 February.
    0x17: "230229000000Z",
    0x17: "261324000000Z",
    0x17: "260024000000Z",
    0x17: "261200000000Z",
    0x17: "261224240000Z",
    0x17: "261224106000Z",
    0x17: "261224101160Z",
    0x17: "261224101112", # Of which place?
    0x17: "261224101112z",
    0x17: "261224101112Z ",
    0x17: "261224101112+01",
    0x17: "261224101112+2400",
    0x17: "261224101112+0160",
    0x17: "261224101112.5Z",
    0x17: "2612241011 2Z",
    0x17: "2612241Z",
    0x17: "26122410Z",
    0x17: "",
    0x17: "2x1224101112Z",
    0x17: "261224101112+",
    0x18: "20260231000000Z",
    0x18: "20261224101112",
    0x18: "20261224101112.Z",
    0x18: "202612241011.5Z",
    0x18: "2x261224101112Z",
  }:
    let data = tlv(lead, written)
    refused(0, "a damaged time", data.read)
    doAssert not data.strict, written
  refused(0, "expected a time, found universal tag 19", hex"13 01 41".read)
  for (lead, written) in {0x17: "261224101112Z", 0x18: "20261224101112Z"}:
    let (start, rest) = (written[0 .. 5], written[6 .. ^1])
    for partLead in [lead, 0x04]:
      let data = tlv(lead or 0x20, tlv(partLead, start), tlv(partLead, rest))
      doAssert data.read.startsWith("2026-12-24T10:11:12"), data.toHex
      doAssert not data.strict, data.toHex
  let hidden = tlv(0x80, "20261224101112Z")
  doAssert hidden.only.readTime(hidden.bytes, DerGeneralizedTime).toUnix == 1_798_107_072

block strictSets:
  let (one, two) = (hex"02 01 01", hex"02 01 02")
  doAssert tlv(0x31, one, two).strict and tlv(0x31, one, one).strict
  doAssert not tlv(0x31, two, one).strict, "a SET out of order is strict"
  doAssert tlv(0x30, two, one).strict
  doAssert not tlv(0x30, tlv(0x31, two, one)).strict
  # The shorter one first, since its length sorts first.
  doAssert tlv(0x31, hex"04 01 ff", hex"04 02 00 00").strict
  # By tag the constructed [0] comes first, by bytes the plain [1]. Different tags go by tag.
  doAssert tlv(0x31, hex"a0 00", hex"81 00").strict
  doAssert not tlv(0x31, hex"81 00", hex"a0 00").strict
  doAssert not tlv(0x31, hex"14 01 41", hex"30 00", hex"02 01 01").strict
  doAssert not tlv(0x30, tlv(0x31, hex"81 00", hex"a0 00"), one).strict
  # A tag that comes twice makes it a SET OF, which goes by bytes.
  doAssert tlv(0x31, hex"81 00", hex"a0 00", hex"a0 00").strict
  doAssert not tlv(0x31, hex"a0 00", hex"a0 00", hex"81 00").strict
  doAssert not tlv(0x31, hex"a0 00", hex"81 00", hex"81 00").strict
  doAssert not tlv(0x31, hex"81 00", hex"a0 00", hex"82 00").strict

  # Read all the same.
  let mixed = tlv(0x31, two, one)
  var c = mixed.only.enter
  doAssert c.next(mixed.bytes).readInt(mixed.bytes) == 2

  # Signed attributes do not show that they are a SET.
  let (sorted, unsorted) = (tlv(0xa0, one, two), tlv(0xa0, two, one))
  doAssert sorted.only.isStrictDer(sorted.bytes, DerSet)
  doAssert unsorted.strict
  doAssert not unsorted.only.isStrictDer(unsorted.bytes, DerSet)
  let plain = hex"80 01 41"
  doAssert not plain.only.isStrictDer(plain.bytes, DerSet)

block strictAllThrough:
  for odd in [
    hex"01 01 01",
    hex"04 81 01 41",
    endless(0x30),
    hex"04 05 41", # Longer than its parent.
    hex"10 00", # A SEQUENCE that holds no values.
    hex"24 00",
  ]:
    doAssert not tlv(0x30, hex"05 00", tlv(0xa0, odd), hex"05 00").strict, odd.toHex
  doAssert tlv(0x30, hex"05 00", tlv(0xa0, hex"01 01 ff"), hex"05 00").strict

block fuzzTwin:
  # The checks of the fuzz target: whole seeds, cut ones and ones with changed bytes.
  var rng = initRand(23)
  for seed in derSeeds():
    checkDer(seed)
    if seed.len > 0:
      discard seed.only
      for size in 0 ..< seed.len:
        checkDer(seed.substr(0, size - 1))
      for _ in 1 .. 2000:
        var changed = seed
        for _ in 0 .. rng.rand(2):
          changed[rng.rand(changed.high)] = rng.rand(char)
        checkDer(changed)

# What openssl shows

const TagNames = {
  0: "EOC",
  1: "BOOLEAN",
  2: "INTEGER",
  3: "BIT STRING",
  4: "OCTET STRING",
  5: "NULL",
  6: "OBJECT",
  12: "UTF8STRING",
  16: "SEQUENCE",
  17: "SET",
  19: "PRINTABLESTRING",
  20: "T61STRING",
  22: "IA5STRING",
  23: "UTCTIME",
  24: "GENERALIZEDTIME",
  30: "BMPSTRING",
}

type Shown = object ## One line of `openssl asn1parse`.
  offset, depth, header: int
  length: string
  form: string ## "cons" or "prim".
  tag: string

proc addShown(lines: var seq[Shown], value: DerValue, data: string, depth: int) =
  ## A value and all that it holds, as openssl shows them.
  var name = "cont [ " & $value.tag.number & " ]"
  if value.tag.class == dcUniversal:
    for (number, known) in TagNames:
      if number == value.tag.number:
        name = known
  let unknown = value.whole.b > value.content.b
  lines.add Shown(
    offset: value.whole.a,
    depth: depth,
    header: value.content.a - value.whole.a,
    length:
      if unknown:
        "inf"
      else:
        $value.content.len,
    form: if value.constructed: "cons" else: "prim",
    tag: name,
  )
  if value.constructed:
    var inner = value.enter
    while inner.hasMore:
      lines.addShown(inner.next(data.bytes), data, depth + 1)
  if unknown:
    lines.add Shown(
      offset: value.content.b + 1,
      depth: depth + 1,
      header: 2,
      length: "0",
      form: "prim",
      tag: "EOC",
    )

proc run(tool: string, args: openArray[string]): string =
  let (output, code) = execCmdEx(quoteShellCommand(@[tool] & @args))
  doAssert code == 0, args[0] & " failed:\n" & output
  result = output

proc shownBy(tool, path: string): seq[Shown] =
  ## Takes lines like "    4:d=1  hl=4 l= 485 cons: SEQUENCE          " apart.
  result = @[]
  for line in tool.run(["asn1parse", "-inform", "DER", "-in", path]).splitLines:
    if line.len > 0:
      let fields = line.split({':', '='}, maxsplit = 5)
      let (length, form) = (fields[4][0 ..^ 5].strip, fields[4][^4 ..^ 1])
      var tag = fields[5]
      if tag.startsWith("cont"):
        tag = tag.substr(0, tag.find(']'))
      else:
        # The name fills 18 places. A value can follow it.
        tag = tag.split(':')[0].split("  ")[0]
      result.add Shown(
        offset: parseInt(fields[0].strip),
        depth: parseInt(fields[2].splitWhitespace[0]),
        header: parseInt(fields[3].splitWhitespace[0]),
        length: length,
        form: form,
        tag: tag.strip,
      )

proc compare(tool, path: string, isStrict: bool) =
  let data = readFile(path)
  let value = data.only
  var ours: seq[Shown] = @[]
  ours.addShown(value, data, 0)
  let theirs = tool.shownBy(path)
  doAssert ours.len > 20, path & " holds too little to compare"
  for i in 0 ..< min(ours.len, theirs.len):
    doAssert ours[i] == theirs[i], "ours: " & $ours[i] & "\nopenssl: " & $theirs[i]
  doAssert ours.len == theirs.len, path
  doAssert value.isStrictDer(data.bytes) == isStrict, path
  checkDer(data)

proc compareAll(tool: string) =
  let dir = createTempDir("nimPDFio", "der")
  defer:
    removeDir(dir)
  let (key, pem, cert) = (dir / "key.pem", dir / "cert.pem", dir / "cert.der")
  let (config, message) = (dir / "openssl.cnf", dir / "message.txt")
  # openssl would show plain text as it is, line ends included.
  writeFile(message, "signed bytes\n\0".repeat(1000))
  # Its own settings, since a machine can lack the usual file. The name stands here, as a
  # Windows command line does not carry it in UTF-8.
  writeFile(
    config,
    "[req]\nprompt=no\nutf8=yes\ndistinguished_name=dn\nx509_extensions=ext\n" &
      "[dn]\nC=CH\nO=Example\nCN=Zürich\n[ext]\n" &
      "keyUsage=critical,digitalSignature\nsubjectAltName=DNS:example.org\n" &
      "basicConstraints=critical,CA:TRUE\n",
  )
  discard tool.run [
    "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-utf8", "-config",
    config, "-keyout", key, "-out", pem,
  ]
  discard tool.run ["x509", "-in", pem, "-outform", "DER", "-out", cert]
  tool.compare(cert, isStrict = true)
  let sign = @[
    "cms", "-sign", "-binary", "-nodetach", "-in", message, "-signer", pem, "-inkey",
    key, "-outform", "DER", "-out",
  ]
  discard tool.run(sign & (dir / "plain.der"))
  tool.compare(dir / "plain.der", isStrict = true)
  discard tool.run(sign & @[dir / "indef.der", "-stream", "-indef"])
  tool.compare(dir / "indef.der", isStrict = false)

block besideOpenssl:
  let tool = findExe("openssl")
  if tool.len == 0:
    when defined(linux):
      doAssert not existsEnv("CI"), "openssl missing on Linux CI"
    echo "Skipping openssl (not installed)"
  else:
    compareAll(tool)
