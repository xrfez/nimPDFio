## Before `readString`, `readArray` and `nextMember` existed, this file did not compile. Each
## guard was then removed alone, and the block named here failed:
##
## stringOperands: the kinds that `readString` and `readNumber` ask for, the emptied buffer
## wrongDigit: a wrong digit told, in an operand and in an array, and read as 0, white
## space passed over, the end of a string asked for
## arrayMembers: the kinds that `readArray` asks for, a damaged array among them, the end at
## `]`, a `>` passed alone, an unsound number told as something else
## arrayWithoutEnd: the place where the walk stops
## joinedStreams: strings that end with their stream
## imageAtTheEnd: the last stream taken for a position behind it
## limits: `maxStringBytes` for an operand and for a member, for a whole pair of digits
## and for a single one, `maxNumberBytes`
## dictEntries: keys at their places alone, their escapes, null, the last of two, what stands
## behind a key without a value, `maxStringBytes`
## noAllocation: a new buffer for each string
## stopInALongArray: the question in skipOperand left off for an array
## stopInALongString: the question in scanLongString, and in readHexString
## stopAmongManyOperands: askForOperands left out
## longStrings: the rest of a long string not scanned

import std/[assertions, random, strutils]
import nimPDFio/[limits, objects, parser]
import nimPDFio/draw/scan

func scanner(streams: varargs[string]): ContentScanner =
  result = ContentScanner()
  for stream in streams:
    result.addStream(cast[seq[byte]](@stream))

func toText(bytes: openArray[byte]): string =
  result = newStringOfCap(bytes.len)
  for b in bytes:
    result.add char(b)

func members(s: ContentScanner, limits = PdfLimits()): string =
  ## The last operand as an array: `(bytes)`, numbers, and `?` for something else.
  var walk = ArrayWalk()
  if s.readArray(1, walk):
    var
      parts: seq[string] = @[]
      bytes: seq[byte] = @[]
      kind = s.nextMember(walk, bytes, limits)
    while kind != mkEnd:
      parts.add:
        case kind
        of mkString:
          "(" & bytes.toText & ")"
        of mkNumber:
          $walk.number
        else:
          "?"
      doAssert parts.len <= s.len, "the walk does not end"
      kind = s.nextMember(walk, bytes, limits)
    doAssert s.nextMember(walk, bytes, limits) == mkEnd, "the end was passed"
    result = parts.join(" ")
  else:
    result = "no array"

proc check(content, expected: string, damaged = false) =
  ## Compares the members of the array before `TJ`.
  var s = scanner(content & " TJ")
  doAssert s.nextOperator == op"TJ", content
  doAssert s.members == expected, content & " gave " & s.members
  doAssert s.damaged == damaged, content

proc parsed(data: string): string =
  ## The bytes of a string as the object parser gives them.
  var pos = 0
  parseObject(data.toOpenArrayByte(0, data.high), pos).strVal

block stringOperands:
  const Strings = [
    "(A)", "<41>", "<4>", "()", "<>", "(a\\(b\\)c)", "(a(b)c)", "(\\101\\n)", "(a\nb)",
    "(a\rb)", "(a\r\nb)", "(a\\\r\nb)", "(\\0536\\53\\5x\\q)", "< 4 1\n4 >", "(%)",
    "(\0\xFF)",
  ]
  var bytes: seq[byte] = @[]
  for data in Strings:
    let expected = parsed(data)
    # After each operator that shows one string.
    for (before, name, code) in [
      ("", "Tj", op"Tj"), ("", "'", op"'"), ("1 -.5 ", "\"", op("\""))
    ]:
      var s = scanner(before & data & name)
      doAssert s.nextOperator == code, data
      doAssert s.readString(1, bytes) and bytes.toText == expected, data
      doAssert not s.damaged, data
      if before.len > 0:
        var number = 0.0
        doAssert s.readNumber(3, number) and number == 1
        doAssert s.readNumber(2, number) and number == -0.5
        doAssert not s.readNumber(1, number) and number == -0.5
    # As a member of an array.
    check("[" & data & "7" & data & "]", "(" & expected & ") 7.0 (" & expected & ")")
  doAssert parsed("<4>") == "@" and parsed("(\\101\\n)") == "A\n"

  for other in ["1", "/A", "[(A)]", "<</K(A)>>", "true", "null", "(A", "<41", ""]:
    var s = scanner(other & (if other == "(A" or other == "<41": "" else: " Tj"))
    discard s.nextOperator
    bytes = @[1'u8]
    doAssert not s.readString(1, bytes) and bytes.len == 0, other
  bytes = @[1'u8]
  doAssert not ContentScanner().readString(1, bytes) and bytes.len == 0

block wrongDigit:
  # The lexer refuses such a string. Here a wrong digit counts as 0.
  for (data, expected) in [
    ("<4142G43>", "AB\x04\x30"),
    ("<G>", "\0"),
    ("<4\n1 (42>", "A\x04\x20"),
    ("<4%1>", "@\x10"),
  ]:
    var s = scanner(data & " Tj <41> Tj [(A) " & data & " (B)] TJ")
    var bytes = @[1'u8]
    doAssert s.nextOperator == op"Tj" and s.damaged, data
    doAssert s.readString(1, bytes) and bytes.toText == expected, data & bytes.toText
    doAssert s.nextOperator == op"Tj" and not s.damaged
    doAssert s.nextOperator == op"TJ" and s.damaged, data
    doAssert s.members == "(A) (" & expected & ") (B)", data
  # Without its end it is no string.
  for data in ["<41G", "[(A) <41G", "<", "[<"]:
    var s = scanner(data, " Tj")
    var bytes = @[1'u8]
    doAssert s.nextOperator == op"Tj" and s.damaged, data
    doAssert not s.readString(1, bytes) and bytes.len == 0, data
    if data[0] == '[':
      doAssert not s.members.endsWith(")") or s.members == "(A)", s.members

block arrayMembers:
  check("[(A) 100 <42>]", "(A) 100.0 (B)")
  check("[(A) 100 (B)]", "(A) 100.0 (B)")
  check("[(A)-.5(B)]", "(A) -0.5 (B)")
  check("[(A) /N (B)]", "(A) ? (B)")
  check("[(A) null (B)]", "(A) ? (B)")
  check("[(A) [1 (C)] (B)]", "(A) ? (B)")
  check("[(A) [1 [(C)] <</K[2]>>] (B)]", "(A) ? (B)")
  check("[(A) <</K(C)>> (B)]", "(A) ? (B)")
  check("[(A)%]\n(B)% ]\n]", "(A) (B)")
  check("[]", "")
  check("[ ]", "")
  check("[1 2 3]", "1.0 2.0 3.0")
  check("(A)", "no array")
  check("<</K[1]>>", "no array")
  check("", "no array")
  # What cannot be read is skipped alone, and `damaged` tells of it.
  check("[(A) 1.2.3 (B)]", "(A) ? (B)", damaged = true)
  check("[(A) ) (B)]", "(A) ? (B)", damaged = true)
  check("[(A) > (B)]", "(A) ? (B)", damaged = true)
  check("[(A) } (B)]", "(A) ? (B)", damaged = true)
  # A dictionary's end closes the array for `nextOperator`.
  check("[(A)>>", "(A) ? ?")

func entry(dict: string, limits = PdfLimits()): string =
  ## What stands beside /K in a dictionary before an operator: `(bytes)`, `?` or nothing.
  var
    s = scanner(dict & " BDC (behind) Tj")
    bytes: seq[byte] = @[]
  doAssert s.nextOperator() == op"BDC"
  case s.readEntry(1, "K", bytes, limits)
  of mkString:
    "(" & bytes.toText & ")"
  of mkEnd:
    ""
  else:
    "?"

block dictEntries:
  for (dict, expected) in {
    "<</K(a)>>": "(a)",
    "<< /K (a) >>": "(a)",
    "<</A 1/B[/K(no)]/C<</K(no)>>/K<6162>/D(no)>>": "(ab)",
    "<</#4B(a)>>": "(a)",
    "<</Ka(no)/k(no)>>": "",
    "<</A/K/K(a)>>": "(a)", # The first /K is the value of /A.
    "<<1/K(a)>>": "(a)", # No key: passed over alone.
    "<</K(a)/K(b)>>": "(b)",
    "<</K 5>>": "?",
    "<</K(a)/K/b>>": "?",
    "<</K<<>>>>": "?",
    "<</K null>>": "",
    "<</K>>": "",
    "<<>>": "",
    "[/K(no)]": "",
    "(K)": "",
    "/K": "",
  }:
    doAssert entry(dict) == expected, entry(dict) & " from " & dict
  doAssertRaises PdfLimitError:
    discard entry("<</K(abc)>>", PdfLimits(maxStringBytes: 2))

block stopInALongArray:
  # Removed, nextOperator returns: an array, and a dictionary inside one, is
  # passed over with stop already true.
  let stopped: PdfStop = proc(): bool {.gcsafe, raises: [].} =
    true
  for content in [
    "[" & "1 ".repeat(1_000_000) & "] q", "[<<" & "/A 1 ".repeat(1_000_000) & ">>] q"
  ]:
    var s = scanner(content)
    s.stop = stopped
    doAssertRaises PdfStoppedError:
      discard s.nextOperator()

block stopInALongDictionary:
  # Removed alone, each fails this block: the question in `skipOperand` (the dictionary is
  # read to its end) and the one in `readEntry`.
  let
    stopped: PdfStop = proc(): bool {.gcsafe, raises: [].} =
      true
    long = "<<" & "/A 1 ".repeat(300) & ">> BDC"
  var s = scanner(long)
  s.stop = stopped
  doAssertRaises PdfStoppedError:
    discard s.nextOperator()
  var
    later = scanner(long)
    bytes: seq[byte] = @[]
  doAssert later.nextOperator() == op"BDC"
  later.stop = stopped
  doAssertRaises PdfStoppedError:
    discard later.readEntry(1, "K", bytes)

block stopInALongString:
  # Removed alone, each fails this block: the question while a literal string is passed
  # over, and the one while a hex string is read.
  let stopped: PdfStop = proc(): bool {.gcsafe, raises: [].} =
    true
  var s = scanner("(" & "a".repeat(70_000) & ") q")
  s.stop = stopped
  doAssertRaises PdfStoppedError:
    discard s.nextOperator()
  var
    hex = scanner("<" & "61".repeat(70_000) & "> Tj")
    bytes: seq[byte] = @[]
  doAssert hex.nextOperator() == op"Tj"
  hex.stop = stopped
  doAssertRaises PdfStoppedError:
    discard hex.readString(1, bytes)

block stopAmongManyOperands:
  var calls = 0
  let counted: PdfStop = proc(): bool {.gcsafe, raises: [].} =
    inc calls
    false
  var s = scanner("1 ".repeat(255) & "q " & "/a ".repeat(2000) & "q")
  s.stop = counted
  doAssert s.nextOperator() == op"q" and calls == 0, $calls
  # The count goes on over an operator: 2255 operands are eight times 256.
  doAssert s.nextOperator() == op"q" and calls == 8, $calls

block longStrings:
  # A batch ends inside an escape, at a parenthesis that opens and at one that closes.
  for tail in ["\\)b", "(b)", "b"]:
    for before in 65_533 .. 65_537:
      let
        inside = "a".repeat(before) & tail
        hex = "61".repeat(before)
      var
        s = scanner("(" & inside & ") <" & hex & "> q")
        bytes: seq[byte] = @[]
      doAssert s.nextOperator() == op"q" and s.count == 2 and not s.damaged
      doAssert s.readString(2, bytes) and bytes.len >= before + 1, $before
      doAssert s.readString(1, bytes) and bytes.len == before, $before

block farNumbers:
  check("[(A) 9999999999 (B)]", "(A) 9999999999.0 (B)")
  check("[(A) 1" & '0'.repeat(44) & " (B)]", "(A) 1e+44 (B)")
  check("[(A) " & '9'.repeat(320) & " (B)]", "(A) ? (B)", damaged = true)

block arrayWithoutEnd:
  check("[(A)", "(A)", damaged = true)
  check("[(A) [1 (C)", "(A) ?", damaged = true)
  check("[", "", damaged = true)
  var s = scanner("[(A) 5 Td (B) Tj")
  doAssert s.nextOperator == op"Td"
  doAssert s.members == "(A) 5.0"
  # An array that is damaged is still no array of numbers.
  s = scanner("[1 2 TJ")
  doAssert s.nextOperator == op"TJ"
  var numbers: seq[float32] = @[]
  doAssert s.members == "1.0 2.0" and not s.readNumbers(1, numbers)

block joinedStreams:
  # The array goes on in the next stream, a string does not.
  var s = scanner("[(A)", "2(B", "(C) <43", "<44>] TJ", "(E) Tj")
  doAssert s.nextOperator == op"TJ"
  doAssert s.damaged
  doAssert s.members == "(A) 2.0 ? (C) ? (D)"
  var bytes: seq[byte] = @[]
  doAssert s.nextOperator == op"Tj"
  doAssert s.readString(1, bytes) and bytes.toText == "E"
  # The array is damaged when only a hex string in it has no end.
  var cut = scanner("[<43", "<44>] TJ")
  doAssert cut.nextOperator == op"TJ" and cut.damaged and cut.members == "? (D)"
  s.rewind()
  doAssert s.nextOperator == op"TJ"
  doAssert s.members == "(A) 2.0 ? (C) ? (D)"

block imageAtTheEnd:
  # The position after `ID` lies behind the last stream.
  var s = scanner("BI ID")
  doAssert s.nextOperator == op"BI" and s.nextOperator == op"ID"
  doAssert not s.skipImageData
  doAssert s.nextOperator == NoOperator

block limits:
  let few = PdfLimits(maxStringBytes: 3, maxNumberBytes: 4)
  var bytes: seq[byte] = @[]
  template refused(body: untyped) =
    try:
      body
      doAssert false, "no limit held"
    except PdfLimitError as error:
      doAssert error.limit == "maxStringBytes"

  for data in ["(abcd)", "<61626364>", "<6162637>", "<616263G>"]:
    var s = scanner(data & " Tj [" & data & "] TJ")
    doAssert s.nextOperator == op"Tj"
    refused:
      discard s.readString(1, bytes, few)
    doAssert s.nextOperator == op"TJ"
    refused:
      discard s.members(few)
  var s = scanner("[(abc) 1234 12345 -1.5 -1.50] TJ")
  doAssert s.nextOperator == op"TJ"
  doAssert s.members(few) == "(abc) 1234.0 ? -1.5 ?"

block randomArrays:
  # Whatever stands in the brackets, the walk ends, and tells as much as was put in.
  const
    Sound =
      ["(A)", "<42>", "()", " 1", " -.5", "/N", " null ", "[1(C)]", "<</K<43>>>", "[]"]
    Shown = ["(A)", "(B)", "()", "1.0", "-0.5", "?", "?", "?", "?", "?"]
    Broken = ["(", "<", ">", ")", "[", "]", "<<", ">>", "{", " 1.2.3", "%", "\n", "\\"]
  var rng = initRand(5)
  for round in 1 .. 3000:
    var
      content = "["
      expected: seq[string] = @[]
    for i in 1 .. rng.rand(8):
      let pick = rng.rand(Sound.high)
      content.add Sound[pick]
      expected.add Shown[pick]
    check(content & "]", expected.join(" "))
    for i in 1 .. rng.rand(1 .. 3):
      content.insert(rng.sample(Broken), rng.rand(content.len))
    var s = scanner(content, "(D)] TJ")
    while s.nextOperator != NoOperator:
      discard s.members

block noAllocation:
  var s = scanner("[(Some) -20 (letters) <4142>] TJ (more) Tj\n".repeat(1000))
  var
    bytes = newSeqOfCap[byte](16)
    walk = ArrayWalk()
    shown = 0
  let start = getAllocStats()
  while (let code = s.nextOperator; code != NoOperator):
    if code == op"Tj":
      doAssert s.readString(1, bytes)
      shown += bytes.len
    elif s.readArray(1, walk):
      while s.nextMember(walk, bytes) != mkEnd:
        discard
      shown += bytes.len
  let read = getAllocStats()
  doAssert shown == 6000
  doAssert read == start, "a string allocated memory"
  # The counter runs only with the define in this file's .nims.
  discard newSeq[int](shown)
  doAssert getAllocStats() != read, "allocations are not counted"
