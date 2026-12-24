## Checks that any bytes, read as DER values, give a `PdfError` or ranges that lie inside their
## parents, and that a value called strict DER, written again from what was read, gives the same
## bytes.
##
## Build and run it with `nim fuzz fsignder`.

import std/[assertions, options, strutils, times, unicode]
import nimPDFio/crypto/der
import nimPDFio/objects

type Level = object ## The values inside one value, while `checkDer` walks over them.
  rest: DerCursor
  content: Slice[int]
  at: int ## Where the next value must begin.
  known: bool ## Whether these were already written again as part of a strict value.

func hex*(s: string): string =
  parseHexStr(s.replace(" ", ""))

func tlv*(lead: int, content: varargs[string]): string =
  ## A value of less than 64 KB with a tag of one byte and the shortest length.
  let inside = content.join()
  result = $char(lead)
  if inside.len >= 0x100:
    result.add "\x82" & char(inside.len shr 8)
  elif inside.len >= 0x80:
    result.add '\x81'
  result.add char(inside.len and 0xff) & inside

func endless*(lead: int, content: varargs[string]): string =
  ## A value of unknown length.
  char(lead) & "\x80" & content.join() & "\0\0"

func derSeeds*(): seq[string] =
  ## Values of every kind that is read, in DER and in BER.
  @[
    "",
    # Names, times and an algorithm, as in a certificate.
    tlv(
      0x30,
      tlv(0x31, tlv(0x30, hex"06 03 55 04 06", tlv(0x13, "DE"))),
      tlv(0x31, tlv(0x30, hex"06 03 55 04 03", tlv(0x0c, "Zürich"))),
      tlv(0x17, "261224101112Z"),
      tlv(0x18, "20501224101112Z"),
      tlv(0x30, hex"06 09 2a 86 48 86 f7 0d 01 01 0b", hex"05 00"),
    ),
    # Truth, numbers, bits and the other kinds of text.
    tlv(
      0x30,
      hex"01 01 ff",
      hex"02 01 00",
      hex"02 02 00 ff",
      hex"02 01 80",
      hex"03 02 05 a0",
      hex"04 01 41",
      tlv(0x16, "a@b.c"),
      tlv(0x14, "\xe4\xf6"),
      hex"1e 04 00 e4 26 03",
    ),
    # Signed attributes: a SET that its own tag hides.
    tlv(
      0xa0,
      tlv(0x30, hex"06 03 2a 03 04", hex"31 02 05 00"),
      tlv(0x30, hex"06 03 2a 03 05", hex"31 03 04 01 01"),
    ),
    # Unknown lengths in one another, with a string in parts.
    endless(
      0x30, endless(0xa0, endless(0x24, hex"04 01 02", endless(0x24, hex"04 00")))
    ),
    # Lengths and tags in more bytes than needed, and tags of several bytes.
    tlv(0x30, hex"04 81 01 00", hex"04 82 00 01 00", hex"1f 05 00", hex"9f 8f 7f 01 02"),
    # Strict times with fractions, and strings in parts of their own tag.
    tlv(0x30, tlv(0x18, "20261224101112.5Z"), tlv(0x18, "20261224101112.000000000125Z")),
    tlv(
      0x30,
      tlv(0x2c, hex"0c 01 41", hex"04 01 42"),
      tlv(0x37, tlv(0x17, "261224101112Z")),
    ),
    # Times that are read and not strict.
    tlv(
      0x30,
      tlv(0x17, "261224101112+0100"),
      tlv(0x17, "2612241011Z"),
      tlv(0x18, "20261224101112.125Z"),
      tlv(0x18, "2026122410-01"),
    ),
  ]

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

func header(value: DerValue, size: int): string =
  ## The shortest tag and length.
  let lead = char(ord(value.tag.class) shl 6 or (if value.constructed: 0x20 else: 0))
  let number = int(value.tag.number)
  if number < 31:
    result = $char(ord(lead) or number)
  else:
    result = $char(ord(lead) or 31)
    for shift in [28, 21, 14, 7]:
      if number shr shift > 0:
        result.add char(0x80 or (number shr shift and 0x7f))
    result.add char(number and 0x7f)
  if size < 0x80:
    result.add char(size)
  else:
    var length = ""
    var left = size
    while left > 0:
      length = char(left and 0xff) & length
      left = left shr 8
    result.add char(0x80 or length.len)
    result.add length

func arcs(oid: string): string =
  ## The content of an OID written as text.
  result = ""
  var numbers: seq[uint64] = @[]
  for number in oid.split('.'):
    numbers.add parseBiggestUInt(number)
  numbers[1] += numbers[0] * 40
  for number in numbers[1 ..^ 1]:
    for shift in countdown(63, 7, 7):
      if number shr shift > 0:
        result.add char(0x80 or (number shr shift and 0x7f))
    result.add char(number and 0x7f)

proc written(time: Time, yearDigits: int): string =
  let t = time.utc
  result = align($t.year, 4, '0').substr(4 - yearDigits)
  for part in [ord(t.month), t.monthday, t.hour, t.minute, t.second]:
    result.add align($part, 2, '0')
  result.add 'Z'

proc rewritten(value: DerValue, data: string): string =
  ## The content of a strict value that holds no others, from what it was read as. The stored
  ## content for kinds that no call reads.
  let input = data.substr(value.content.a, value.content.b)
  result = input
  if value.tag == DerBoolean:
    result = if value.readBool(data.bytes): "\xff" else: "\0"
  elif value.tag == DerNull:
    value.checkNull()
    result = ""
  elif value.tag == DerInteger:
    if ord(input[0]) < 0x80:
      result = value.readUnsigned(data.bytes)
      if ord(result[0]) >= 0x80:
        result = "\0" & result
    if input.len <= sizeof(int):
      var number = value.readInt(data.bytes)
      for i in countdown(input.high, 0):
        doAssert ord(input[i]) == (number and 0xff)
        number = ashr(number, 8)
      doAssert number == (if ord(input[0]) >= 0x80: -1 else: 0)
  elif value.tag == DerBitString:
    let bits = value.readBits(data.bytes)
    result = char(bits.unused) & bits.bytes
  elif value.tag == DerOctetString:
    result = value.readBytes(data.bytes)
  elif value.tag == DerOid:
    try:
      result = arcs(value.readOid(data.bytes))
    except PdfError:
      # A number of more than 64 bits is sound.
      doAssert input.len > 9
  elif value.tag in [DerUtf8String, DerPrintableString, DerIa5String]:
    result = value.readText(data.bytes)
  elif value.tag == DerTeletexString:
    result = ""
    for r in value.readText(data.bytes).runes:
      result.add char(int(r))
  elif value.tag == DerBmpString:
    result = ""
    for r in value.readText(data.bytes).runes:
      result.add char(int(r) shr 8)
      result.add char(int(r) and 0xff)
  elif value.tag == DerUtcTime:
    result = written(value.readTime(data.bytes), 2)
  elif value.tag == DerGeneralizedTime:
    let time = value.readTime(data.bytes)
    result = written(time, 4)
    result.setLen result.len - 1 # The Z comes after the fraction.
    var fraction = align($time.nanosecond, 9, '0')
    if input.len > result.len + 11:
      # Digits past the nanoseconds are not read.
      fraction.add input[result.len + 10 ..< ^1]
    else:
      fraction = fraction.strip(leading = false, chars = {'0'})
    if fraction.len > 0:
      result.add '.' & fraction
    result.add 'Z'

proc rewrite*(value: DerValue, data: string): string =
  ## Writes a strict value again, header and all.
  var content = ""
  if value.constructed:
    var inner = value.enter
    while inner.hasMore:
      content.add inner.next(data.bytes).rewrite(data)
  else:
    content = value.rewritten(data)
  result = value.header(content.len) & content

template refusable(body: untyped) =
  ## Damage may be refused, but in no other way.
  try:
    body
  except PdfError:
    discard

proc checkReads(value: DerValue, data: string) =
  ## Every call gives a sound value or refuses.
  let size = value.content.len
  refusable:
    value.checkNull()
  refusable:
    discard value.readBool(data.bytes)
  refusable:
    discard value.readInt(data.bytes)
  refusable:
    doAssert value.readUnsigned(data.bytes).len in 1 .. size
  refusable:
    doAssert value.readOid(data.bytes).count('.') in 1 .. size
  refusable:
    doAssert value.readBytes(data.bytes).len <= size
  refusable:
    let bits = value.readBits(data.bytes)
    doAssert bits.unused in 0 .. 7 and bits.bytes.len <= size
  refusable:
    doAssert value.readBitBytes(data.bytes).len <= size
  for kind in [
    DerUtf8String, DerPrintableString, DerTeletexString, DerIa5String, DerBmpString
  ]:
    refusable:
      doAssert validateUtf8(value.readText(data.bytes, kind)) == -1
  for kind in [DerUtcTime, DerGeneralizedTime]:
    refusable:
      let year = value.readTime(data.bytes, kind).utc.year
      doAssert year in -1 .. 10_000
  refusable:
    discard value.isStrictDer(data.bytes, DerSet)

proc checkValue(level: var Level, data: string): DerValue =
  ## Takes the next value, and checks where it stands.
  let before = level.rest
  result = level.rest.next(data.bytes)
  doAssert result.whole.a == level.at, "a gap between values"
  doAssert result.whole.b <= level.content.b, "a value longer than its parent"
  doAssert result.content.a >= result.whole.a + 2 and result.content.b <= result.whole.b
  doAssert result.whole.b - result.content.b in [0, 2]
  level.at = result.whole.b + 1
  var again = before
  doAssert again.optional(data.bytes, contextTag(0)).isSome ==
    (result.tag == contextTag(0))
  again = before
  doAssert again.expect(data.bytes, result.tag) == result and again == level.rest

proc checkDer*(data: string) {.raises: [].} =
  ## Walks over all values in `data` as far as they can be read.
  let all = 0 .. data.high
  var open = @[Level(rest: initDerCursor(data.bytes), content: all)]
  try:
    while open.len > 0:
      if open[^1].rest.hasMore:
        let value = open[^1].checkValue(data)
        value.checkReads(data)
        var known = open[^1].known
        if not known and value.isStrictDer(data.bytes):
          known = true
          doAssert value.rewrite(data) == data.substr(value.whole.a, value.whole.b),
            "a strict value has another spelling"
        if value.constructed:
          open.add Level(
            rest: value.enter, content: value.content, at: value.content.a, known: known
          )
      else:
        open[^1].rest.expectEnd()
        discard open.pop()
  except PdfError:
    discard
  except ValueError:
    doAssert false, "an OID is not numbers and dots"

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in derSeeds():
      writeFile(corpus / ("der-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      var input = newString(int(len))
      if len > 0:
        copyMem(addr input[0], data, len)
      checkDer(input)
      result = 0
