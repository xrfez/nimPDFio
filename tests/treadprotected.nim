## Opens files protected by a password, built here around encryption dictionaries that qpdf
## wrote, and reads everything a file can give: strings, streams, what lies in an object
## stream, and what is never encrypted. Before `openPdf` took a password, no block compiled,
## and every file was refused as "encryption".
##
## Each of these was removed alone, and the block named failed:
## objects of /Encrypt and /ID left clear, following each reference in them: `everyPartByReference`;
## /ID of another kind or too short: `withoutId`; cross-reference streams left clear, by /Type
## and by their place: `objectStreamsAndStreamTables`, and nothing but these:
## `tableWithoutItsStream`; reading nothing out of an object stream before the key is known:
## `nothingIsKeptFromBeforeTheKey`; /Contents beside a /ByteRange, only that, and a null
## /ByteRange: `signature`; /Type by reference: `metadata`; /Crypt alone, in an array, by
## reference, its /Name, /DP, and passing it over afterwards: `ownCryptFilter`, `identity`;
## the notes on data, the dictionary and the password: `cutAndDamagedData`,
## `mendedDictionary`, `passwords`; the kinds of /CF and its filters: `unusableCryptFilters`;
## the kind of /Encrypt, opened unprotected, which raised again, and a direct null, which is
## no note: `unusableDictionary`; both limits: `manyCryptFilters`, `manyFiltersOfOneStream`;
## an /Encrypt that only an older trailer has: `newestTrailerDecides`; the note that an update
## added /Encrypt, which was missing: `newestTrailerDecides`; the check that the older table
## stands before the one that names it, so a linearized layout was noted, and that this one
## is the table read last, not the newest (`visited[^1]`): `newestTrailerDecides`; the check
## that the older trailer has no /Encrypt, so both trailers were noted:
## `newestTrailerDecides`; following /Encrypt by `findLock`, not `lookUp`: `unusableDictionary`;
## the scan of a file whose lock is known (`isLockKnown`): `dictionaryNotAtItsPlace`; the scan
## for an /Encrypt that the table calls free or lacks: `shiftedTable`.
##
## A dictionary without its `<<` opened as unprotected, and `lockWithoutItsStart` failed.
## Removed alone: the search in the object, its two signs (a `>>` too many, an entry with a
## value), reading on after what is no token, and the entries that are in the trailer:
## `lockWithoutItsStart`; the depth, the value behind the entry, the end at `endobj` and at
## the next object, passing over a stream, and /Filter and /Length of a table that
## is a stream: `strayValueIsNoLock`. /EncryptMetadata false after an own /Crypt filter
## that is not usable, and before one that is: `clearMetadataAndOwnFilter`.
##
## /Encrypt under another generation was refused, and these blocks failed:
## `dictionaryOfAnotherGeneration`, `chainOfAnotherGeneration`,
## `strayValueOfAnotherGeneration`, `wrongEntryOfAnotherGeneration`, `randomChanges`. Removed
## alone: the note, and each of the two comparisons it stands on:
## `dictionaryOfAnotherGeneration`; the number in the header, the largest generation, the scan
## for a header that is neither what the reference nor what the entry says, and no scan for
## one that is: `wrongEntryOfAnotherGeneration`.
##
## The scan refused every protected file, and all blocks from `lostTable` on failed. Of the
## checks in repair.nim, each removed alone: an object that the scan did not find, a stream,
## a dictionary or a part of one anywhere, and one in a trailer: `lostLock`; another trailer
## that names a lock: `lostLock`, and that it names one, and another: `lostTableAndOddLock`,
## as for too many references; a trailer passed over that has a /Root, or an /Encrypt, that is
## none or another, a dictionary behind the chosen trailer, that is not the chosen one, and
## leaving a table that was read alone: `lostTrailerOfAnUpdate`; that this dictionary stands
## behind: `lostTableAfterUpdates`; that a trailer without either entry is no update:
## `lostTableOfALinearizedFile`; the note on an added lock: `lostTableAfterUpdates`, and that
## the older trailer has a /Root: `lostTableOfALinearizedFile`.

import std/[assertions, importutils, options, random, strutils]
import nimPDFio/[filters, limits, objects, reader, repair, xref]
import nimPDFio/crypto/standard
import nimPDFio/edit/update
import ./cryptsamples

type
  Lock = object ## Encrypts as the file of one of the samples does.
    key: FileKey
    cipher: CryptMethod

  Body = tuple[num: int, text: string] ## An object, from its value to before `endobj`.

const
  Head = "%PDF-1.7\n"
  Iv = default(array[16, byte])
  Names = [
    "rc40", "rc40r3", "rc128", "rc128v4", "rc128empty", "aes128", "aes128empty",
    "aes256r5", "aes256", "aes256empty",
  ]
  Hello = "BT (Hello) Tj ET"
  DictNum = 9 ## The object of the /Encrypt dictionary in the files that have one.

# Making protected files.

proc lockOf(name: string): Lock =
  let d = dict(sample(name).encrypt)
  proc text(key: string): string =
    if key in d:
      result = d[key].strVal

  let params = EncryptParams(
    v: 2,
    r: int(d["R"].intVal),
    keyBits: (if d["V"].intVal == 4: 128 else: int(d["Length"].intVal)),
    p: int32(d["P"].intVal),
    o: text("O"),
    u: text("U"),
    oe: text("OE"),
    ue: text("UE"),
    perms: text("Perms"),
    id0: FileId,
    encryptMetadata: "EncryptMetadata" notin d,
  )
  result = Lock(
    key: params.fileKey(if "empty" in name: "" else: "user").get,
    cipher:
      if name.startsWith("rc"):
        cmRc4
      elif name.startsWith("aes128"):
        cmAesV2
      else:
        cmAesV3,
  )

proc encrypted(l: Lock, num: int, plain: string, gen = 0): string =
  l.key.encrypt(
    l.cipher, int32(num), uint16(gen), plain.toOpenArrayByte(0, plain.high), Iv
  )

proc hexText(bytes: string): string =
  "<" & bytes.toHex & ">"

proc text(l: Lock, num: int, plain: string, gen = 0): string =
  ## A string of object `num`, as it stands in the file.
  l.encrypted(num, plain, gen).hexText

proc stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

proc stream(l: Lock, num: int, plain: string, entries = ""): string =
  stream(l.encrypted(num, plain), entries)

proc encryptOf(name: string, changes: varargs[(string, string)]): string =
  ## The dictionary of a sample, with the text of some values replaced.
  result = sample(name).encrypt
  for (old, new) in changes:
    doAssert old in result, old
    result = result.replace(old, new)

const Id = "/ID[<" & FileId.toHex & "><" & FileId.toHex & ">]"

proc closed(
    bodies: openArray[Body], entries: string, gen = 0, before = Head, prev = -1
): string =
  ## Adds these objects, a classic table and a trailer to `before`.
  result = before
  var table = "xref\n"
  for (num, text) in bodies:
    table.add $num & " 1\n" & align($result.len, 10, '0') & " " & align($gen, 5, '0') &
      " n \n"
    result.add $num & " " & $gen & " obj\n" & text & "\nendobj\n"
  let start = result.len
  result.add table & "trailer\n<<" & entries
  if prev >= 0:
    result.add "/Prev " & $prev
  result.add ">>\nstartxref\n" & $start & "\n%%EOF\n"

proc protected(name: string, bodies: openArray[Body]): string =
  ## These objects, and object 9 for the /Encrypt dictionary.
  closed(@bodies & @[(DictNum, sample(name).encrypt)], "/Encrypt 9 0 R" & Id)

proc titled(l: Lock, num: int, title: string): Body =
  (num, "<</Title" & l.text(num, title) & ">>")

proc inOneSection(pdf: string, count: int, start: string): string =
  ## Lists the objects 1 to `count` of a file by `closed` in one section, which begins with
  ## `start`, as qpdf writes a table.
  result = pdf.replace("xref\n1 1\n", "xref\n" & start)
  for num in 2 .. count:
    result = result.replace("\n" & $num & " 1\n", "\n")

proc withTableBefore(first: string): string =
  ## Appends a table with no /Encrypt, and points the last startxref at the table already in
  ## `first`. That table stands before the one its /Prev leads to, as in a linearized file.
  const Marker = "PREVPLACE"
  doAssert Marker in first
  let newest = first.rfind("xref\n", last = first.rfind("startxref") - 1)
  result = closed(newSeq[Body](), "", before = first)
  let older = result.rfind("xref\n", last = result.rfind("startxref") - 1)
  result = result.replace(Marker, align($older, Marker.len, '0'))
  let mark = result.rfind("startxref\n")
  let numberAt = mark + "startxref\n".len
  let lineEnd = result.find('\n', numberAt)
  result = result[0 ..< numberAt] & $newest & result[lineEnd .. ^1]

proc packedRow(kind, place, detail: int): string =
  char(kind) & char(place shr 8) & char(place and 0xff) & char(detail)

const
  TableNum = 20
  PackNum = 10

proc withStreamTable(
    bodies: openArray[Body],
    packed: openArray[int],
    entries: string,
    kind = "/Type/XRef",
): string =
  ## A file whose table is stream 20. The objects `packed` lie in object stream 10.
  result = Head
  var rows, index = ""
  for (num, text) in bodies:
    rows.add packedRow(1, result.len, 0)
    index.add $num & " 1 "
    result.add $num & " 0 obj\n" & text & "\nendobj\n"
  for i, num in packed:
    rows.add packedRow(2, PackNum, i)
    index.add $num & " 1 "
  let start = result.len
  rows.add packedRow(1, start, 0)
  index.add $TableNum & " 1"
  result.add $TableNum & " 0 obj\n" &
    stream(rows, kind & "/Size 21/W[1 2 1]/Index[" & index & "]" & entries) &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"

proc objectStream(l: Lock, values: openArray[Body]): Body =
  var pairs, all = ""
  for (num, text) in values:
    pairs.add $num & " " & $all.len & " "
    all.add text & "\n"
  let entries = "/Type/ObjStm/N " & $values.len & "/First " & $pairs.len
  result = (PackNum, l.stream(PackNum, pairs & all, entries))

# Reading them.

proc at(num: int, gen = 0): PdfRef =
  PdfRef(num: int32(num), gen: uint16(gen))

proc note(what: PdfNoteKind, num = 0): PdfNote =
  PdfNote(what: what, num: int32(num))

proc bytesOf(r: var PdfReader, num: int): string =
  for b in r.decoded(at(num)):
    result.add char(b)

template refusedAs(expected: string, body: untyped) =
  try:
    discard body
    doAssert false, "not refused"
  except PdfUnsupportedError as error:
    doAssert error.feature == expected, error.feature

template raises(kind: typedesc, message: string, body: untyped) =
  try:
    discard body
    doAssert false, "nothing raised"
  except kind as error:
    doAssert message in error.msg, error.msg

block everythingIsClear:
  # Every method, each password, strings at each depth, and whatever the cache holds.
  for name in Names:
    let l = lockOf(name)
    let pdf = name.protected(
      {
        2:
          "<</Title " & l.text(2, Title) & "/Deep[[" & l.text(2, "one") & "]<</K " &
          l.text(2, "two") & ">>]/Plain 5/Name/A>>",
        3: l.text(3, "alone"),
        5: l.stream(5, Hello, "/Note " & l.text(5, "beside")),
        6: l.stream(6, Hello.toHex & ">", "/Filter/ASCIIHexDecode"),
      }
    )
    let passwords =
      if "empty" in name:
        @["", "owner"]
      elif name == "rc40r3":
        @["user"]
      else:
        @["user", "owner"]
    for password in passwords:
      for cached in [0, 1_000_000]:
        var r = openPdf(pdf, PdfLimits(maxCachedBytes: cached), password)
        for pass in 1 .. 2:
          doAssert r.load(at(2)) ==
            parsed("<</Title(" & Title & ")/Deep[[(one)]<</K(two)>>]/Plain 5/Name/A>>"),
            name
          doAssert r.lookUp(toPdf(at(3))).value == toPdf("alone")
          let page = r.load(at(5))
          doAssert page.streamData == Hello and
            page.streamDict["Note"] == toPdf("beside")
          doAssert r.bytesOf(5) == Hello
          doAssert r.bytesOf(6) == Hello
        doAssert r.notes.len == 0, name & ": " & $r.notes

block numberAndGeneration:
  # The key of RC4 and AES-128 holds both.
  for name in ["rc128", "aes128"]:
    let l = lockOf(name)
    let entries = "/Encrypt" & sample(name).encrypt & Id
    let pdf = closed({3: l.text(3, "seven", gen = 7)}, entries, gen = 7)
    var r = openPdf(pdf, password = "user")
    doAssert r.load(at(3, 7)) == toPdf("seven")
    doAssert r.load(at(3)).kind == pkNull

block passwords:
  let l = lockOf("aes256")
  let pdf = protected("aes256", {2: l.text(2, Title)})
  raises(PdfPasswordError, "the password does not open the PDF file"):
    openPdf(pdf, password = "nobody")
  raises(PdfPasswordError, "the PDF file needs a password"):
    openPdf(pdf)
  # The empty password opens it, whatever was given.
  let open = lockOf("rc128empty")
  var r =
    openPdf(protected("rc128empty", {2: open.text(2, Title)}), password = "nobody")
  doAssert r.load(at(2)) == toPdf(Title)
  doAssert r.notes == @[note(nkPasswordUnneeded)]

block objectStreamsAndStreamTables:
  # What lies in an object stream has no encryption of its own, nor has the table, whatever
  # its /Type says.
  for name in ["rc128", "aes128", "aes256"]:
    let l = lockOf(name)
    let entries = "/Encrypt" & sample(name).encrypt & Id
    for kind in ["/Type/XRef", ""]:
      let pdf = withStreamTable(
        [
          (2, l.text(2, Title)),
          l.objectStream({7: "<</Title(packed)>>", 8: "[(eight)(five5)]"}),
        ],
        [7, 8],
        entries,
        kind,
      )
      var r = openPdf(pdf, password = "user")
      doAssert r.load(at(2)) == toPdf(Title)
      doAssert r.load(at(7)) == parsed("<</Title(packed)>>")
      doAssert r.load(at(8)) == parsed("[(eight)(five5)]")
      let table = r.load(at(TableNum))
      doAssert table.streamDict["ID"].arrayVal[0] == toPdf(FileId), name & kind
      doAssert table.streamDict["Encrypt"] == toPdf(dict(sample(name).encrypt))
      doAssert table.streamData.startsWith(packedRow(1, Head.len, 0)), name & kind
      doAssert r.notes == (
        if kind.len > 0:
          @[]
        else:
          @[note(nkTableType, TableNum)]
      ), $r.notes

block tableWithoutItsStream:
  # /W alone makes no table of a stream.
  let l = lockOf("aes128")
  var r = openPdf(
    protected("aes128", {5: l.stream(5, Hello, "/W " & l.text(5, "wide"))}),
    password = "user",
  )
  let loaded = r.load(at(5))
  doAssert loaded.streamData == Hello and loaded.streamDict["W"] == toPdf("wide")

block metadata:
  # /EncryptMetadata false: that stream is clear, also with its /Type by reference.
  for name in ["aes128clear", "aes256clear"]:
    let l = lockOf(name)
    var r = openPdf(
      name.protected(
        {
          4: stream(Metadata, "/Type/Metadata/Note " & l.text(4, "beside")),
          5: l.stream(5, Hello),
          6: stream(Metadata, "/Type 7 0 R"),
          7: "/Metadata",
        }
      ),
      password = "user",
    )
    doAssert r.load(at(4)).streamData == Metadata
    doAssert r.load(at(4)).streamDict["Note"] == toPdf("beside")
    doAssert r.load(at(5)).streamData == Hello
    doAssert r.load(at(6)).streamData == Metadata
    doAssert r.notes.len == 0, $r.notes

block identity:
  # /Identity for the strings or for the streams leaves these as they stand.
  let l = lockOf("aes256")
  let strings = encryptOf("aes256", ("/StrF /StdCF", "/StrF /Identity"))
  var r = openPdf(
    closed(
      {2: "(plain)", 5: l.stream(5, Hello), DictNum: strings}, "/Encrypt 9 0 R" & Id
    ),
    password = "user",
  )
  doAssert r.load(at(2)) == toPdf("plain")
  doAssert r.load(at(5)).streamData == Hello
  let streams = encryptOf("aes256", ("/StmF /StdCF", "/StmF /Identity"))
  r = openPdf(
    closed(
      {
        2: l.text(2, Title),
        5: stream(Hello),
        6: l.stream(6, Hello, "/Filter/Crypt/DecodeParms<</Name/StdCF>>"),
      },
      "/Encrypt" & streams & Id,
    ),
    password = "user",
  )
  doAssert r.load(at(2)) == toPdf(Title)
  doAssert r.load(at(5)).streamData == Hello
  # The filter that names a method counts before /StmF, and the one who unpacks passes it over.
  doAssert r.load(at(6)).streamData == Hello
  doAssert r.bytesOf(6) == Hello
  doAssert r.notes.len == 0, $r.notes

block ownCryptFilter:
  # A stream's own /Crypt filter that names /Identity, or nothing, leaves its data clear.
  let l = lockOf("aes128")
  let digits = Hello.toHex & ">"
  var r = openPdf(
    protected(
      "aes128",
      {
        2: stream(Hello, "/Filter/Crypt"),
        3: stream(
          digits, "/Filter[/Crypt/ASCIIHexDecode]/DecodeParms[<</Name/Identity>>null]"
        ),
        4: l.stream(
          4, digits, "/Filter[/Crypt/ASCIIHexDecode]/DecodeParms[<</Name/StdCF>>null]"
        ),
        # The same as in 3, each part by reference, with the short key.
        5: stream(digits, "/Filter 11 0 R/DP 13 0 R"),
        11: "[12 0 R/ASCIIHexDecode]",
        12: "/Crypt",
        13: "[14 0 R null]",
        14: "<</Name 15 0 R>>",
        15: "/Identity",
        # One dictionary for the only filter, by reference.
        6: l.stream(6, Hello, "/Filter 12 0 R/DecodeParms 16 0 R"),
        16: "<</Name/StdCF>>",
        7: l.stream(7, Hello, "/Filter/Crypt/DP 16 0 R"),
      },
    ),
    password = "user",
  )
  for num in 2 .. 7:
    doAssert r.bytesOf(num) == Hello, $num
  doAssert r.notes.len == 0, $r.notes
  # Without protection only /Identity is known.
  var plain =
    openPdf(closed({2: stream(Hello, "/Filter/Crypt/DecodeParms<</Name/StdCF>>")}, ""))
  refusedAs("StdCF", plain.decoded(at(2)))

block unknownMethodOfOneStream:
  let l = lockOf("aes128")
  let encrypt = encryptOf("aes128", ("/CF <<", "/CF << /New<</CFM/AESV9>>"))
  let bodies: seq[Body] = @{
    2: l.text(2, Title),
    5: stream(Hello, "/Filter/Crypt/DecodeParms<</Name/New>>"),
    6: stream(Hello, "/Filter/Crypt/DecodeParms<</Name/Gone>>"),
  }
  var r = openPdf(closed(bodies, "/Encrypt" & encrypt & Id), password = "user")
  refusedAs("/CFM /AESV9", r.load(at(5)))
  doAssert r.load(at(2)) == toPdf(Title)
  doAssert r.notes.len == 0
  # A filter that /CF lacks is a wrong entry of the stream, not of the file.
  discard r.load(at(6))
  doAssert note(nkCryptEntry, 6) in r.notes

block attachments:
  # /EFF names the filter of embedded files.
  let encrypt = encryptOf("aes128", ("/StmF /StdCF", "/StmF /StdCF/EFF/Identity"))
  let l = lockOf("aes128")
  var r = openPdf(
    closed(
      {5: l.stream(5, Hello), 6: stream(Hello, "/Type/EmbeddedFile")},
      "/Encrypt" & encrypt & Id,
    ),
    password = "user",
  )
  doAssert r.load(at(5)).streamData == Hello
  doAssert r.load(at(6)).streamData == Hello

block everyPartByReference:
  # /Encrypt, its entries, /CF, its filter and /CFM, /ID and its halves. Loaded by their
  # numbers, none of them is decrypted.
  let l = lockOf("aes128")
  let owner = dict(sample("aes128").encrypt)["O"].strVal
  let encrypt = encryptOf(
    "aes128",
    ("<" & owner.toHex.toLowerAscii & ">", "11 0 R"),
    ("/CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV2 /Length 16 >> >>", "/CF 12 0 R"),
  )
  let pdf = closed(
    {
      2: l.text(2, Title),
      5: l.stream(5, Hello),
      8: "9 0 R",
      DictNum: encrypt,
      11: owner.hexText,
      12: "<</StdCF 13 0 R>>",
      13: "<</CFM 14 0 R/Note(clear)>>",
      14: "/AESV2",
      15: "[16 0 R 17 0 R]",
      16: FileId.hexText,
      17: "(second)",
    },
    "/Encrypt 8 0 R/ID 15 0 R",
  )
  var r = openPdf(pdf, password = "user")
  doAssert r.load(at(2)) == toPdf(Title)
  doAssert r.load(at(5)).streamData == Hello
  doAssert r.load(at(DictNum)).dictVal["U"] == dict(sample("aes128").encrypt)["U"]
  doAssert r.load(at(11)) == toPdf(owner)
  doAssert r.load(at(13)).dictVal["Note"] == toPdf("clear")
  doAssert r.load(at(16)) == toPdf(FileId)
  doAssert r.load(at(17)) == toPdf("second")
  doAssert r.notes.len == 0, $r.notes

block withoutId:
  # Without an /ID the first half is empty, which only AES-256 does not mind.
  let new = lockOf("aes256")
  for id in ["", "/ID 5", "/ID[]", "/ID[1 2]"]:
    let bodies: seq[Body] = @{2: new.text(2, Title), 9: sample("aes256").encrypt}
    var r = openPdf(closed(bodies, "/Encrypt 9 0 R" & id), password = "user")
    doAssert r.load(at(2)) == toPdf(Title)
    doAssertRaises PdfPasswordError:
      discard openPdf(
        closed({9: sample("aes128").encrypt}, "/Encrypt 9 0 R" & id), password = "user"
      )

block nothingIsKeptFromBeforeTheKey:
  # /ID leads into an object stream, which cannot be read before the file is open. It must
  # not stay unreadable.
  let l = lockOf("aes256")
  let pdf = withStreamTable(
    [l.objectStream({7: "[(a)(b)]", 8: "(eight)"})],
    [7, 8],
    "/Encrypt" & sample("aes256").encrypt & "/ID 7 0 R",
  )
  var r = openPdf(pdf, password = "user")
  doAssert r.load(at(8)) == toPdf("eight")
  doAssert r.notes.len == 0, $r.notes

block cutAndDamagedData:
  let l = lockOf("aes128")
  let whole = l.encrypted(5, Hello.repeat(3))
  let cut = whole[0 ..< 50]
  # A last block that ends with no padding: what comes before it is encrypted alone.
  let damaged = l.encrypted(6, 'x'.repeat(32))[0 ..< 48]
  let pdf = protected(
    "aes128",
    {
      2: "<</Empty()/Short(five5)/Whole " & l.text(2, "whole") & ">>",
      3: l.encrypted(3, 'y'.repeat(16))[0 ..< 32].hexText,
      4: "()",
      5: stream(cut),
      6: stream(damaged),
      7: stream(""),
    },
  )
  var r = openPdf(pdf, password = "user")
  doAssert r.load(at(4)) == toPdf("")
  doAssert r.load(at(7)).streamData == ""
  doAssert r.notes.len == 0
  doAssert r.load(at(2)) == parsed("<</Empty()/Short()/Whole(whole)>>")
  doAssert r.notes == @[note(nkCryptCut, 2)]
  doAssert r.load(at(3)) == toPdf('y'.repeat(16))
  doAssert r.notes[1 ..^ 1] == @[note(nkCryptDamaged, 3)]
  doAssert r.load(at(5)).streamData == Hello.repeat(3)[0 ..< 32]
  doAssert r.notes[2 ..^ 1] == @[note(nkCryptCut, 5)]
  doAssert r.load(at(6)).streamData == 'x'.repeat(32)
  doAssert r.notes[3 ..^ 1] == @[note(nkCryptDamaged, 6)]
  # Loading again, and unpacking, say it once.
  discard r.load(at(2))
  discard r.decoded(at(6))
  doAssert r.notes.len == 4

block signature:
  # /Contents beside a /ByteRange is what the signature leaves out: it is not encrypted.
  let l = lockOf("aes256")
  let sig = "/Contents<0123456789>/Reason " & l.text(2, "seen")
  let pdf = protected(
    "aes256",
    {
      2: "<</V<</ByteRange[0 1 2 3]" & sig & ">>/Contents " & l.text(2, "note") & ">>",
      3: "<</ByteRange null/Contents " & l.text(3, "text") & ">>",
    },
  )
  var r = openPdf(pdf, password = "user")
  let field = r.load(at(2)).dictVal
  doAssert field["V"].dictVal["Contents"] == toPdf(hex"0123456789")
  doAssert field["V"].dictVal["Reason"] == toPdf("seen")
  doAssert field["Contents"] == toPdf("note")
  doAssert r.load(at(3)).dictVal["Contents"] == toPdf("text")
  doAssert r.notes.len == 0, $r.notes

block refusedByName:
  for (change, feature) in {
    ("/Standard", "/Adobe.PubSec"): "/Filter /Adobe.PubSec",
    ("/AESV2", "/AESV9"): "/CFM /AESV9",
    ("/V 4", "/V 3"): "/V 3",
  }:
    refusedAs(feature):
      openPdf(
        closed({DictNum: encryptOf("aes128", change)}, "/Encrypt 9 0 R" & Id),
        password = "user",
      )

block unusableDictionary:
  let l = lockOf("aes256")
  proc fileWith(value: string): string =
    withStreamTable(
      [
        (2, "(two)"),
        (4, "null"),
        (9, "9 0 R"),
        l.objectStream({7: sample("aes256").encrypt}),
      ],
      [7],
      "/Encrypt " & value & Id,
    )

  # What the file says is no dictionary: a number, a string, null, none at all.
  for (value, num) in {"5": 0, "2 0 R": 2, "4 0 R": 4, "77 0 R": 77}:
    var r = openPdf(fileWith(value), password = "user")
    doAssert not r.isProtected, value
    doAssert r.load(at(2)) == toPdf("two"), value
    doAssert r.notes == @[note(nkCryptAbsent, num)], value & ": " & $r.notes
  # What cannot be read says nothing: a circle, and a dictionary in an object stream.
  for (value, message) in {
    "9 0 R": "too many references or a circle", "7 0 R": "object stream"
  }:
    raises(PdfSyntaxError, message):
      openPdf(fileWith(value), password = "user")
  # Nor does a chain that is too long, although it ends at the dictionary.
  var chain: seq[Body] = @[(DictNum, sample("aes256").encrypt)]
  for num in DictNum + 1 .. DictNum + PdfLimits().maxReferenceHops:
    chain.add (num, $(num - 1) & " 0 R")
  raises(PdfSyntaxError, "too many references or a circle"):
    openPdf(
      closed(chain, "/Encrypt " & $chain[^1].num & " 0 R" & Id), password = "user"
    )
  var plain = openPdf(closed({2: "(two)"}, "/Encrypt null"))
  doAssert plain.load(at(2)) == toPdf("two")
  doAssert plain.notes.len == 0, $plain.notes
  let broken = encryptOf("aes256", ("/O <", "/O 5 /Ignore <"))
  raises(PdfSyntaxError, "/O is not a string"):
    openPdf(closed({DictNum: broken}, "/Encrypt 9 0 R" & Id), password = "user")

block dictionaryNotAtItsPlace:
  # A wrong entry for the /Encrypt dictionary never makes the file unprotected.
  let l = lockOf("aes128")
  let pdf = protected("aes128", {2: l.text(2, Title)})
  for num in [DictNum, 2]:
    # A classic table is corrected as in any file, and then the password counts.
    let place = pdf.find($num & " 0 obj")
    let entry = align($place, 10, '0') & " 00000 n"
    doAssert pdf.count(entry) == 1
    let moved = pdf.replace(entry, align($(place + 3), 10, '0') & " 00000 n")
    var r = openPdf(moved, password = "user")
    doAssert r.isProtected
    doAssert r.load(at(2)) == toPdf(Title)
    doAssert r.notes == @[note(nkRebuiltMisplaced)], $r.notes
    doAssertRaises PdfPasswordError:
      discard openPdf(moved, password = "wrong")
  # No scan finds a dictionary without its header, and none is made of a table stream.
  let streamed = withStreamTable(
    [(2, l.text(2, Title)), (DictNum, sample("aes128").encrypt)],
    [],
    "/Encrypt 9 0 R" & Id,
  )
  for damaged in [pdf, streamed]:
    raises(PdfSyntaxError, "expected"):
      openPdf(damaged.replace("9 0 obj", "9 0 xbj"), password = "user")

block manyCryptFilters:
  # Each could lead to one large object.
  var listed = ""
  for i in 1 .. 9:
    listed.add "/F" & $i & " 12 0 R"
  let encrypt = encryptOf("aes128", ("/CF <<", "/CF <<" & listed))
  let pdf = closed({12: "<</CFM/AESV2>>"}, "/Encrypt" & encrypt & Id)
  raises(PdfLimitError, "maxFilters"):
    openPdf(pdf, password = "user")
  discard openPdf(pdf, PdfLimits(maxFilters: 10), "user")

block unusableCryptFilters:
  # The usual method stands in, for the whole file and for one stream.
  let l = lockOf("aes128")
  const Filters = "/CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV2 /Length 16 >> >>"
  for value in ["/CF 5", "/CF<</StdCF 5>>", "/CF<</StdCF<</CFM 5>>>>"]:
    let encrypt = encryptOf("aes128", (Filters, value))
    var r = openPdf(
      closed({2: l.text(2, Title)}, "/Encrypt" & encrypt & Id), password = "user"
    )
    doAssert r.load(at(2)) == toPdf(Title)
    doAssert r.notes == @[note(nkCryptEntry)], $r.notes

block manyFiltersOfOneStream:
  # `decoded` refuses the stream. Loading it follows no more references than that.
  let l = lockOf("aes128")
  let filters = "/Filter[" & "/ASCIIHexDecode ".repeat(8) & "7 0 R]"
  var r = openPdf(
    protected("aes128", {5: l.stream(5, Hello, filters), 7: "]"}), password = "user"
  )
  doAssert r.load(at(5)).streamData == Hello
  doAssert r.notes.len == 0, $r.notes

block mendedDictionary:
  # The note has the number of the dictionary, or 0 when it stands in the trailer.
  let l = lockOf("aes128")
  let encrypt = encryptOf("aes128", ("/R 4", ""))
  for (value, num) in {"8 0 R": DictNum, encrypt: 0}:
    var r = openPdf(
      closed(
        {2: l.text(2, Title), 8: "9 0 R", DictNum: encrypt}, "/Encrypt " & value & Id
      ),
      password = "user",
    )
    doAssert r.notes == @[note(nkCryptEntry, num)]
    doAssert r.load(at(2)) == toPdf(Title)

block wrongLength:
  # Mended first, as in any file, and then decrypted.
  let l = lockOf("aes128")
  let data = l.encrypted(5, Hello)
  for length in ["3", "9999", "(x)"]:
    var r = openPdf(
      protected(
        "aes128", {5: "<</Length " & length & ">>\nstream\n" & data & "\nendstream"}
      ),
      password = "user",
    )
    doAssert r.load(at(5)).streamData == Hello
    let what = if length == "(x)": nkLengthMissing else: nkLengthWrong
    doAssert r.notes == @[note(what, 5)], $r.notes

block placesAreEncrypted:
  let l = lockOf("aes128")
  let pdf = protected("aes128", {5: l.stream(5, Hello)})
  var r = openPdf(pdf, password = "user")
  doAssert r.bytes == pdf
  doAssert r.bytes[r.streamPlace(at(5))] == l.encrypted(5, Hello)

block shiftedTable:
  # The table gives each object the number before or behind its own, so that it lacks the
  # /Encrypt dictionary or calls it free.
  let l = lockOf("aes128")
  let lock = sample("aes128").encrypt
  let withoutFreeEntry = closed(
      {1: "(one)", 2: l.text(2, Title), 3: lock}, "/Encrypt 3 0 R" & Id
    )
    .inOneSection(3, "0 3\n")
  let numberedFromOne = closed({1: lock, 2: l.text(2, Title)}, "/Encrypt 1 0 R" & Id)
    .inOneSection(2, "1 3\n0000000000 65535 f \n")
  for shifted in [withoutFreeEntry, numberedFromOne]:
    var r = openPdf(shifted, password = "user")
    doAssert r.isProtected
    doAssert r.load(at(2)) == toPdf(Title)
    doAssert r.notes == @[note(nkRebuiltMisplaced)], $r.notes
    doAssertRaises PdfPasswordError:
      discard openPdf(shifted, password = "wrong")
  # No other entry leads to the dictionary, so the table is believed after the scan too.
  let pdf = protected("aes128", {2: l.text(2, Title)})
  let entry = align($pdf.find("9 0 obj"), 10, '0') & " 00000 n \n"
  let free = pdf.replace(entry, entry.replace('n', 'f'))
  # As a writer frees an object: the generation is that of the next one to take its number.
  let freed = free.replace(" 00000 f", " 00001 f")
  let unlisted = pdf.replace("9 1\n" & entry, "")
  doAssert freed != free
  for absent in [free, freed, unlisted]:
    doAssert absent != pdf
    var r = openPdf(absent, password = "user")
    doAssert not r.isProtected
    doAssert r.load(at(2)) == toPdf(l.encrypted(2, Title))
    doAssert r.notes == @[note(nkCryptAbsent, DictNum)], $r.notes

proc replacedOnce(pdf, old, new: string): string =
  doAssert pdf.count(old) == 1, old
  pdf.replace(old, new)

proc withGenerations(pdf: string, num, header, entry: int): string =
  ## Changes the generation in the header and in the table entry of one object of a file by
  ## `closed`. No position changes.
  let place = pdf.find("\n" & $num & " 0 obj\n") + 1
  result = pdf
    .replacedOnce("\n" & $num & " 0 obj\n", "\n" & $num & " " & $header & " obj\n")
    .replacedOnce(
      align($place, 10, '0') & " 00000 n",
      align($place, 10, '0') & " " & align($entry, 5, '0') & " n",
    )

block dictionaryOfAnotherGeneration:
  # The reference, the entry and the header each say a generation: the number alone counts.
  for name in ["rc128", "aes128", "aes256"]:
    let l = lockOf(name)
    let pdf = protected(name, {2: l.text(2, Title)})
    for (reference, entry, header) in [
      (1, 0, 0), (0, 1, 1), (0, 1, 0), (0, 0, 1), (1, 0, 1), (1, 1, 0), (2, 1, 0)
    ]:
      let changed = pdf.withGenerations(DictNum, header, entry).replacedOnce(
          "/Encrypt 9 0 R", "/Encrypt 9 " & $reference & " R"
        )
      let about = name & $(reference, entry, header)
      var r = openPdf(changed, password = "user")
      doAssert r.isProtected, about
      doAssert r.load(at(2)) == toPdf(Title), about
      doAssert r.notes == @[note(nkCryptEntry, DictNum)], about & ": " & $r.notes
      raises(PdfPasswordError, "needs a password"):
        openPdf(changed)
      raises(PdfPasswordError, "does not open"):
        openPdf(changed, password = "wrong")

block chainOfAnotherGeneration:
  # A reference to a reference: either can name another generation than it leads to.
  let l = lockOf("aes128")
  for (first, second) in [(0, 1), (1, 0), (1, 1)]:
    var r = openPdf(
      closed(
        {
          2: l.text(2, Title),
          8: "9 " & $second & " R",
          DictNum: sample("aes128").encrypt,
        },
        "/Encrypt 8 " & $first & " R" & Id,
      ),
      password = "user",
    )
    doAssert r.load(at(2)) == toPdf(Title)
    doAssert r.notes == @[note(nkCryptEntry, DictNum)], $r.notes

block strayValueOfAnotherGeneration:
  # An unprotected file: the object is no dictionary, so there is no lock.
  for value in ["(stray)", "5", "null", "[1]"]:
    let pdf = closed({2: "(two)", 5: value}, "/Encrypt 5 0 R")
    for changed in [
      pdf.withGenerations(5, 1, 1), pdf.replacedOnce("/Encrypt 5 0 R", "/Encrypt 5 1 R")
    ]:
      var r = openPdf(changed)
      doAssert not r.isProtected, value
      doAssert r.load(at(2)) == toPdf("two"), value
      doAssert r.notes == @[note(nkCryptAbsent, 5)], value & ": " & $r.notes

block wrongEntryOfAnotherGeneration:
  let l = lockOf("aes128")
  let other = protected("aes128", {2: l.text(2, Title)}).replacedOnce(
      "/Encrypt 9 0 R", "/Encrypt 9 1 R"
    )
  # The entry leads elsewhere: the scan mends it as in any file.
  let entry = align($other.find("9 0 obj"), 10, '0') & " 00000 n"
  let moved =
    other.replacedOnce(entry, align($other.find("2 0 obj"), 10, '0') & " 00000 n")
  var r = openPdf(moved, password = "user")
  doAssert r.load(at(2)) == toPdf(Title)
  doAssert r.notes == @[note(nkRebuiltMisplaced), note(nkCryptEntry, DictNum)], $r.notes
  # Not found by the scan either, it says nothing about a lock.
  raises(PdfSyntaxError, "expected PDF object 9 1"):
    openPdf(moved.replacedOnce("\n9 0 obj", "\n9 0 xbj"), password = "user")
  # A generation that no reference can hold is no object either.
  raises(PdfSyntaxError, "expected PDF object 9 1"):
    openPdf(
      # Four spaces less keep what follows at its place.
      other.replacedOnce("\n9 0 obj\n<<\n    ", "\n9 65536 obj\n<<\n"),
      password = "user",
    )
  # The entry leads to a stray object of the number, and the one asked for stands elsewhere.
  let stray = closed({2: l.text(2, Title), DictNum: "(stray)", 8: "null"}, "")
  let twice = stray.replacedOnce("9 0 obj\n(stray)", "9 1 obj\n(stray)").replacedOnce(
      "8 0 obj\nnull", "9 0 obj\n" & sample("aes128").encrypt
    )
  let table = twice.rfind("xref\n", last = twice.rfind("startxref") - 1)
  var both = openPdf(
    twice
      .replacedOnce(
        "\nstartxref\n" & $stray.rfind("xref\n", last = stray.rfind("startxref") - 1),
        "\nstartxref\n" & $table,
      )
      .replacedOnce("trailer\n<<", "trailer\n<</Encrypt 9 0 R" & Id),
    password = "user",
  )
  doAssert both.load(at(2)) == toPdf(Title)
  doAssert both.notes == @[note(nkRebuiltMisplaced)], $both.notes
  # A header that says what the reference or the entry says is no reason to read the whole
  # file: the wrong entry of object 3 is still wrong after opening.
  let three = protected("aes128", {2: l.text(2, Title), 3: l.text(3, "three")})
  let place = three.find("\n3 0 obj") + 1
  let misplaced = three.replacedOnce(
    align($place, 10, '0') & " 00000 n", align($(place + 3), 10, '0') & " 00000 n"
  )
  for changed in [
    misplaced.replacedOnce("/Encrypt 9 0 R", "/Encrypt 9 1 R"),
    misplaced.withGenerations(DictNum, header = 0, entry = 1),
  ]:
    var unread = openPdf(changed, password = "user")
    doAssert unread.notes == @[note(nkCryptEntry, DictNum)], $unread.notes
    doAssert unread.load(at(3)) == toPdf("three")
    doAssert note(nkRebuiltMisplaced) in unread.notes

proc lockWithoutStart(lock: string, upTo = "/"): string =
  ## The dictionary with blanks for everything before the first `upTo`.
  let first = lock.find(upTo)
  doAssert first > 0, upTo
  repeat(' ', first) & lock[first .. ^1]

block lockWithoutItsStart:
  # What the parser finds there is a name, a number or a string. That is no word of the file
  # that it has no lock, and its texts would come out as they are stored.
  const Lost = "the /Encrypt dictionary has lost its start"
  for name in ["rc128", "aes128", "aes256", "aes256empty"]:
    let
      l = lockOf(name)
      lock = sample(name).encrypt
      values =
        lock.replace("/O <", "<").lockWithoutStart("<" & lock[lock.find("/O <") + 4])
    for (rest, about) in {
      lock.lockWithoutStart: "`<<`",
      "%<" & lock[2 .. ^1]: "`<<` in a comment",
      lock.lockWithoutStart("/Standard"): "/Filter",
      lock.lockWithoutStart("/U "): "all before /U",
      values: "the name of the first entry left",
      repeat('0', 20) & " " & lock.lockWithoutStart: "zeros",
      "5 0 R" & lock.lockWithoutStart: "a reference left",
      lock[lock.rfind(' ', last = lock.high - 3) .. ^1]: "all but the last value",
      lock.lockWithoutStart[0 .. ^3]: "both ends",
      "7 \x81) /P -4 " & lock.lockWithoutStart("/U ")[0 .. ^3]: "a string cut",
    }:
      let whole = @[l.titled(2, Title), (DictNum, rest)]
      for pdf in [
        closed(whole, "/Encrypt 9 0 R" & Id),
        closed(@[(DictNum, rest)] & whole[0 .. 0], "/Encrypt 9 0 R" & Id),
        closed(whole & @[(8, "9 0 R"), (7, "8 0 R")], "/Encrypt 7 0 R" & Id),
      ]:
        for password in ["user", "wrong", ""]:
          try:
            discard openPdf(pdf, password = password)
            doAssert false, name & ": opened without " & about
          except PdfSyntaxError as error:
            doAssert Lost in error.msg, about & ": " & error.msg
    # What is left of one in the trailer itself is now a part of the trailer.
    for first in ["/Standard", "-"]:
      raises(PdfSyntaxError, Lost):
        openPdf(
          closed([l.titled(2, Title)], Id & "/Encrypt " & lock.lockWithoutStart(first)),
          password = "user",
        )

block strayValueIsNoLock:
  # An unprotected file. Words of a lock in a string, a comment, an array, a stream or the
  # next object tell of none.
  proc checkUnlocked(pdf: string) =
    var r = openPdf(pdf)
    doAssert not r.isProtected, pdf
    doAssert r.load(at(2)) == toPdf("two"), pdf
    doAssert note(nkCryptAbsent, 5) in r.notes, $r.notes

  const Next = "<</Filter/Standard/V 4/R 4>>"
  for value in [
    "5", "/Name", "/V", "/Standard", "(/Filter /Standard /V 4 >>)", "[ ]", "[/V 4]",
    "[<</V 4>>]", "null", "5 %/V 4 >>",
  ]:
    let pdf = closed({2: "(two)", 5: value, 6: Next}, "/Encrypt 5 0 R")
    pdf.checkUnlocked()
    # Without its `endobj`, and with damage that hides where the next object starts.
    pdf.replacedOnce(value & "\nendobj", value & "\nendxxx").checkUnlocked()
    pdf
      .replacedOnce(value & "\nendobj\n6 0 obj\n<<", value & "\n" & repeat(' ', 17))
      .checkUnlocked()
  # Behind its `endobj`, an object that no table lists.
  closed({2: "(two)", 5: "5\nendobj\n6 0 obj\n" & stream("/V 4 >>")}, "/Encrypt 5 0 R")
    .checkUnlocked()
  closed({2: "(two)", 5: stream("/V 4 >>", "/V 4")}, "/Encrypt 5 0 R").checkUnlocked()
  # The trailer of a table that is a stream has a /Length, and can have a /Filter.
  var streamed = openPdf(withStreamTable([(2, "(two)")], [], "/Filter[]/Encrypt 5"))
  doAssert streamed.load(at(2)) == toPdf("two")

block clearMetadataAndOwnFilter:
  # /EncryptMetadata false: that stream is clear, unless its own filter is one that /CF has.
  # The usual method stands in for a filter that /CF lacks on any other stream, and on
  # metadata in a file that encrypts it.
  const Unknown = "/Filter/Crypt/DecodeParms<</Name/Other>>"
  # The key does not depend on /CFM, so RC4 needs no sample of its own.
  for (name, encrypt, cipher) in [
    ("aes128clear", "aes128clear".encryptOf(("/AESV2", "/V2")), cmRc4),
    ("aes128clear", "aes128clear".encryptOf, cmAesV2),
    ("aes256clear", "aes256clear".encryptOf, cmAesV3),
  ]:
    let usual = lockOf(name)
    let l = Lock(key: usual.key, cipher: cipher)
    var r = openPdf(
      closed(
        {
          4: stream(Metadata, "/Type/Metadata" & Unknown),
          5: usual.stream(5, Hello, Unknown),
          6: l.stream(
            6, Metadata, "/Type/Metadata/Filter/Crypt/DecodeParms<</Name/StdCF>>"
          ),
          7: stream(Metadata, "/Type/Metadata/Filter/Crypt"),
          8: stream(
            Metadata, "/Type/Metadata/Filter/Crypt/DecodeParms<</Name/Identity>>"
          ),
          DictNum: encrypt,
        },
        "/Encrypt 9 0 R" & Id,
      ),
      password = "user",
    )
    for num in [4, 6, 7, 8]:
      doAssert r.bytesOf(num) == Metadata, $num
    doAssert r.notes.len == 0, $r.notes
    doAssert r.load(at(5)).streamData == Hello
    doAssert r.notes == @[note(nkCryptEntry, 5)], $r.notes
  for name in ["aes128", "aes256"]:
    var r = openPdf(
      name.protected({4: lockOf(name).stream(4, Metadata, "/Type/Metadata" & Unknown)}),
      password = "user",
    )
    doAssert r.load(at(4)).streamData == Metadata
    doAssert r.notes == @[note(nkCryptEntry, 4)], $r.notes

proc saysNoLock(pdf: string): bool =
  ## Whether the file itself says that it has no /Encrypt dictionary: its trailer names none
  ## or another object, or its table does not list the object as in use.
  let table = readXref(pdf)
  let encrypt = table.trailer.getOrDefault("Encrypt")
  result =
    encrypt.kind != pkRef or encrypt.refVal.num != DictNum or
    not table.entryOf(DictNum).inUse

block randomChanges:
  # One or two bytes changed in the trailer, the table or the header of the lock. The
  # title comes out clear, or not at all, unless the file says that it has no lock.
  var rng = initRand(20261225)
  var opened, otherGeneration, refused = 0
  for round in 1 .. 2000:
    let name = rng.sample(["rc128", "aes128", "aes256"])
    let l = lockOf(name)
    var pdf = protected(name, {2: l.text(2, Title), 3: "null"})
    let
      header = pdf.find("\n9 0 obj") + 1
      table = pdf.rfind("xref\n", last = pdf.rfind("startxref") - 1)
      trailer = pdf.rfind("trailer")
      last = pdf.rfind("startxref") - 1
    doAssert header > 0 and table in header ..< trailer
    let (first, stop) =
      rng.sample([(header, header + 6), (table, trailer - 1), (trailer, last)])
    for change in 1 .. rng.rand(1 .. 2):
      pdf[rng.rand(first .. stop)] = rng.sample("0123456789 nfR>")
    # Null when it is refused, and when the change took the title out of the table.
    var title = toPdf()
    try:
      var r = openPdf(pdf, password = "user")
      title = r.load(at(2))
      if note(nkCryptEntry, DictNum) in r.notes:
        inc otherGeneration
    except PdfError:
      inc refused
    if title == toPdf(Title):
      inc opened
    elif title.kind != pkNull:
      doAssert title == toPdf(l.encrypted(2, Title)) and pdf.saysNoLock, $round & pdf
  doAssert opened > 300 and otherGeneration > 30 and refused > 1000

block newestTrailerDecides:
  let l = lockOf("aes128")
  let entries = "/Encrypt 9 0 R" & Id
  # Only the older one has /Encrypt: refused, as nothing says what it still covers.
  let old = protected("aes128", {2: l.text(2, Title)})
  let table = old.rfind("xref\n", last = old.rfind("startxref") - 1)
  refusedAs("encryption"):
    openPdf(closed({3: "(new)"}, Id, before = old, prev = table), password = "user")
  # Only the newest has it, and its table stands behind the older one: an update added it.
  let plain = closed({2: l.text(2, Title), DictNum: sample("aes128").encrypt}, "")
  let first = plain.rfind("xref\n", last = plain.rfind("startxref") - 1)
  var r = openPdf(
    closed({3: l.text(3, "new")}, entries, before = plain, prev = first),
    password = "user",
  )
  doAssert r.load(at(2)) == toPdf(Title)
  doAssert r.load(at(3)) == toPdf("new")
  doAssert r.notes == @[note(nkCryptAdded)], $r.notes
  # Both have it: no note that an update added the lock.
  var both = openPdf(
    closed({3: l.text(3, "new")}, entries, before = old, prev = table),
    password = "user",
  )
  doAssert both.load(at(2)) == toPdf(Title)
  doAssert note(nkCryptAdded) notin both.notes, $both.notes
  # The newest table stands before the one /Prev leads to: one writing, as qpdf linearizes.
  const Marker = "PREVPLACE"
  let early = closed(
    {2: l.text(2, Title), DictNum: sample("aes128").encrypt},
    entries & "/Prev " & Marker,
  )
  var linear = openPdf(withTableBefore(early), password = "user")
  doAssert linear.load(at(2)) == toPdf(Title)
  doAssert linear.notes.len == 0, $linear.notes
  # An update of that file names its first table, which had the lock from the start.
  let front = early.rfind("xref\n", last = early.rfind("startxref") - 1)
  var updated = openPdf(
    closed(
      {3: l.text(3, "new")}, entries, before = withTableBefore(early), prev = front
    ),
    password = "user",
  )
  doAssert updated.load(at(2)) == toPdf(Title)
  doAssert updated.load(at(3)) == toPdf("new")
  doAssert updated.notes.len == 0, $updated.notes

# A file whose table is lost, so that only a scan finds the objects and the lock.

const
  Locks = ["rc128", "rc128empty", "aes128", "aes128empty", "aes256", "aes256empty"]
  LostEntries = "/Root 1 0 R/Info 2 0 R"
  Unreadable = note(nkRebuiltUnreadable)

func passwordOf(name: string): string =
  if "empty" in name: "" else: "user"

proc document(l: Lock): seq[Body] =
  ## A catalog, a title, and a text whose length stands behind it in another object.
  let text = l.encrypted(5, Hello)
  @[
    (1, "<</Type/Catalog>>"),
    l.titled(2, Title),
    (5, "<</Length 6 0 R>>\nstream\n" & text & "\nendstream"),
    (6, $text.len),
  ]

proc documentFile(name: string): string =
  closed(
    document(lockOf(name)) & @[(DictNum, sample(name).encrypt)],
    LostEntries & "/Encrypt 9 0 R" & Id,
  )

func startPlace(pdf: string): int =
  ## Where the number behind the last `startxref` stands.
  pdf.rfind("startxref\n") + "startxref\n".len

func pointedAt(pdf: string, place: int): string =
  pdf[0 ..< pdf.startPlace] & $place & "\n%%EOF\n"

func lost(pdf: string): string =
  ## The file with a startxref that leads past its end, or as it is without one.
  if "startxref\n" in pdf:
    pdf.pointedAt(99_999_999)
  else:
    pdf

func lastTable(pdf: string): int =
  pdf.rfind("xref\n", last = pdf.rfind("startxref") - 1)

proc titleOf(r: var PdfReader): PdfObject =
  let info = r.resolve(r.trailer.getOrDefault("Info"))
  if info.kind == pkDict:
    result = r.resolve(info.dictVal.getOrDefault("Title"))
  else:
    result = toPdf()

proc checkOpened(
    pdf, password: string, notes: openArray[PdfNote], title = Title, text = Hello
) =
  var r = openPdf(pdf, password = password)
  doAssert r.isProtected
  doAssert r.notes == @notes, $r.notes
  doAssert r.titleOf == toPdf(title), $r.titleOf
  doAssert r.bytesOf(5) == text
  doAssert r.notes == @notes, $r.notes

proc checkRefused(pdf: string) =
  ## Refused by name, by the scan alone and before a password is asked for.
  refusedAs("encryption"):
    rebuildXref(pdf)
  refusedAs("encryption"):
    openPdf(pdf, password = "wrong")

block lostTable:
  for name in Locks:
    let
      pdf = documentFile(name)
      password = name.passwordOf
      rows = pdf.lastTable + "xref\n1 1\n0000".len
      trailer = pdf.rfind("trailer")
      shifted = pdf.replace(Head, Head & "% a line put in\n")
    pdf.checkOpened(password, [])
    for damaged in [
      pdf[0 ..< pdf.rfind("startxref")] & "%%EOF\n",
      pdf.lost,
      pdf.pointedAt(pdf.find("stream")),
      pdf[0 ..< rows] & "\n" & pdf[trailer .. ^1],
      shifted,
    ]:
      damaged.checkOpened(password, [Unreadable])
      doAssert rebuildXref(damaged).trailer["Encrypt"] == toPdf(at(DictNum))
      if password.len > 0:
        for wrong in ["", "wrong"]:
          doAssertRaises PdfPasswordError:
            discard openPdf(damaged, password = wrong)
      raises(PdfUnsupportedError, "had to be rebuilt"):
        initPdfUpdate(openPdf(damaged, password = password))
    # The table is found again, and each of its entries is wrong.
    var r = openPdf(shifted.pointedAt(shifted.lastTable), password = password)
    doAssert r.titleOf == toPdf(Title)
    doAssert r.bytesOf(5) == Hello
    doAssert r.notes == @[note(nkRebuiltMisplaced)], $r.notes

block lostLock:
  # Something in the file is encrypted, but the trailer that the scan chooses does not say
  # by what.
  for name in Locks:
    let
      pdf = documentFile(name)
      dropped =
        closed({3: "(new)"}, LostEntries & Id, before = pdf, prev = pdf.lastTable)
      direct = closed(
        document(lockOf(name)), LostEntries & "/Encrypt" & sample(name).encrypt & Id
      )
      header = "\n9 0 obj"
    for unknown in [
      dropped, # An update that names no lock.
      # The same behind a file that names its lock in the trailer itself.
      closed({3: "(new)"}, LostEntries & Id, before = direct),
      pdf.replace("/Encrypt 9 0 R", ""),
      # Nothing but the older trailer tells: the dictionary has lost its header.
      dropped.replace(header, "\n9 0 xbj"),
      pdf.replace("/Encrypt 9 0 R", "/Encrypt 5 0 R"), # A stream.
      # The scan did not find the dictionary, which does not say that there is none.
      pdf.replace(header, "\n9 0 xbj"),
      pdf[0 ..< pdf.rfind("trailer") + "trailer\n<</Root".len], # A trailer cut.
      pdf.replace("trailer", ""),
      pdf[0 ..< pdf.lastTable], # Cut behind the last object,
      pdf[0 ..< pdf.rfind(" /U <")], # and in it: the dictionary is not whole.
    ]:
      unknown.lost.checkRefused()

block lostTrailerOfAnUpdate:
  # The trailer of the update leads to no catalog or cannot be read, so the scan chooses
  # the older one. Its lock is not the one that the update used.
  let
    l = lockOf("aes128")
    pdf = documentFile("aes128")
    other = encryptOf("aes128", ("/P -20", "/P  -20"))
  proc updated(entries: string, bodies: varargs[Body]): string =
    closed(@[l.titled(2, "new")] & @bodies, entries, before = pdf).lost

  for passedOver in [
    updated("/Root 8 0 R" & Id), # It drops the lock,
    updated("/Root 8 0 R/Encrypt 7 0 R" & Id, (7, "<</Filter/Other>>")), # has another,
    updated("/Encrypt 7 0 R" & Id, (7, "<</Filter/Other>>")),
    updated("/Root 8 0 R/Encrypt" & other & Id), # or has it in the trailer.
    updated("/Root 1 0 R/Encrypt 7 0 R" & Id & " (", (7, other)), # Cannot be read.
  ]:
    passedOver.checkRefused()
  # The same lock, in the same object or in a later one of its number.
  for same in [
    updated("/Root 8 0 R/Encrypt 9 0 R" & Id),
    updated("/Root 8 0 R/Encrypt 9 0 R" & Id, (DictNum, other)),
    updated("(", (DictNum, other)),
  ]:
    same.checkOpened("user", [Unreadable], title = "new")
  # A table that can be read says which trailer is the newest, so a wrong entry is mended.
  let read = closed(
    [l.titled(2, "new"), (7, other)],
    "/Root 8 0 R/Info 2 0 R/Encrypt 7 0 R" & Id,
    before = pdf,
    prev = pdf.lastTable,
  )
  let place = read.rfind("2 0 obj")
  let wrong = read.replacedOnce(align($place, 10, '0'), align($(place + 3), 10, '0'))
  var r = openPdf(wrong, password = "user")
  doAssert r.titleOf == toPdf("new")
  doAssert r.notes == @[note(nkRebuiltMisplaced)], $r.notes

block lostTableAfterUpdates:
  for name in Locks:
    let
      l = lockOf(name)
      password = name.passwordOf
      pdf = documentFile(name)
      entries = LostEntries & "/Encrypt 9 0 R" & Id
      later = closed([l.titled(2, "new")], entries, before = pdf)
    later.lost.checkOpened(password, [Unreadable], title = "new")
    # The lock itself is defined twice: the last one counts.
    let first = pdf.replace(sample(name).encrypt, "<</Filter/Other>>")
    closed({DictNum: sample(name).encrypt}, entries, before = first).lost.checkOpened(
      password, [Unreadable]
    )
    # An update added the lock.
    let plain = closed(document(l), LostEntries & Id)
    closed({DictNum: sample(name).encrypt}, entries, before = plain).lost.checkOpened(
      password, [note(nkCryptAdded), Unreadable]
    )
    # An older lock is still in the file, and the newest trailer names another object.
    closed({8: sample(name).encrypt}, LostEntries & "/Encrypt 8 0 R" & Id, before = pdf).lost
      .checkOpened(password, [Unreadable])

block lostTableOfALinearizedFile:
  # Its last trailer has neither /Root nor /Encrypt, and the first one counts. That is no
  # update which added or dropped a lock, nor is there one after an ordinary update.
  let
    l = lockOf("aes128")
    entries = LostEntries & "/Encrypt 9 0 R" & Id
    front = closed(@[(1, "<</Type/Catalog>>")], entries)
    rest = document(l)[1 .. ^1] & @[(DictNum, sample("aes128").encrypt)]
    linear = closed(rest, "/Size 10", before = front)
  linear.lost.checkOpened("user", [Unreadable])
  closed([l.titled(2, "new")], entries, before = linear).lost.checkOpened(
    "user", [Unreadable], title = "new"
  )

block lostTableAndClearTwin:
  # The last object of a number counts, although it was never encrypted.
  let l = lockOf("aes128")
  const Twin: Body = (2, "<</Title(a clear title)>>")
  let entries = LostEntries & "/Encrypt 9 0 R" & Id
  let lock: Body = (DictNum, sample("aes128").encrypt)
  closed(@[Twin] & document(l) & @[lock], entries).lost.checkOpened(
    "user", [Unreadable]
  )
  var r = openPdf(closed(document(l) & @[Twin, lock], entries).lost, password = "user")
  doAssert r.titleOf != toPdf("a clear title")
  doAssert r.bytesOf(5) == Hello
  doAssert r.notes == @[Unreadable, note(nkCryptCut, 2)], $r.notes

block lostTableWithoutId:
  # Only the older trailer has /ID. It counts for as little as in the file with its table.
  for name in Locks:
    let
      pdf = documentFile(name)
      sound = closed(
        newSeq[Body](),
        LostEntries & "/Encrypt 9 0 R",
        before = pdf,
        prev = pdf.lastTable,
      )
    if name.startsWith("aes256"):
      sound.checkOpened(name.passwordOf, [])
      sound.lost.checkOpened(name.passwordOf, [Unreadable])
    else:
      for opened in [sound, sound.lost]:
        doAssertRaises PdfPasswordError:
          discard openPdf(opened, password = name.passwordOf)

block lostTableAndOddLock:
  let l = lockOf("aes128")
  proc fileWith(value: string, bodies: varargs[Body]): string =
    closed(document(l) & @bodies, LostEntries & "/Encrypt " & value & Id).lost

  let lock = sample("aes128").encrypt
  for whole in [fileWith(lock), fileWith("8 0 R", (8, "9 0 R"), (DictNum, lock))]:
    whole.checkOpened("user", [Unreadable])
  # Found under another generation, as with a sound table.
  fileWith("9 1 R", (DictNum, lock)).checkOpened(
    "user", [Unreadable, note(nkCryptEntry, DictNum)]
  )
  # Another protection is refused by its name.
  refusedAs("/Filter /Adobe.PubSec"):
    openPdf(fileWith("9 0 R", (DictNum, "<</Filter/Adobe.PubSec/V 1>>")))
  # No dictionary, and nothing in the file tells of one: it says that it has no lock.
  for value in ["null", "5", "(x)"]:
    var r = openPdf(fileWith("9 0 R", (2, "(two)"), (DictNum, value)))
    doAssert not r.isProtected
    doAssert r.load(at(2)) == toPdf("two")
    doAssert r.notes == @[Unreadable, note(nkCryptAbsent, DictNum)], $r.notes
  # Nor does an older trailer without an /Encrypt tell of one.
  let older = closed({1: "<</Type/Catalog>>", DictNum: "null"}, LostEntries)
  let unlocked = closed({2: "(two)"}, LostEntries & "/Encrypt 9 0 R", before = older)
  doAssert not openPdf(unlocked.lost).isProtected
  # Not so with a dictionary elsewhere, a circle, a chain that is too long, or an object
  # that cannot be read.
  var chain: seq[Body] = @[(DictNum, lock)]
  for num in DictNum + 1 .. DictNum + PdfLimits().maxReferenceHops:
    chain.add (num, $(num - 1) & " 0 R")
  fileWith($chain[^1].num & " 0 R", chain).checkRefused()
  for unknown in [
    fileWith("9 0 R", (DictNum, "null"), (8, lock)),
    fileWith("9 0 R", (DictNum, lock), (DictNum, "null")),
    fileWith("9 0 R", (DictNum, "9 0 R")),
  ]:
    unknown.checkRefused()
  raises(PdfSyntaxError, "dictionary"):
    openPdf(fileWith("9 0 R", (DictNum, lock[0 .. ^3])))
  # Without its `<<` it starts with a name, and does not end behind it.
  fileWith("9 0 R", (DictNum, lock[2 .. ^1])).checkRefused()
  # A whole dictionary needs no `endobj`.
  fileWith("9 0 R", (DictNum, lock)).replacedOnce(lock & "\nendobj", lock).checkOpened(
    "user", [Unreadable, note(nkEndobjMissing, DictNum)]
  )

func literal(bytes: string): string =
  ## A string between parentheses, with a backslash only where one is needed.
  "(" & bytes.multiReplace(("\\", "\\\\"), ("(", "\\("), (")", "\\)"), ("\r", "\\r")) &
    ")"

block wordsInEncryptedBytes:
  # What looks like an object, a trailer or an end is what the cipher made of other bytes.
  const Words = "endobj ( ) trailer<</Root 5 0 R>> endstream 1 0 obj (x) endobj"
  for name in Locks:
    let l = lockOf(name)
    var title, text = Hello
    var stored: array[2, string] = ["", ""]
    if name.startsWith("rc"):
      # RC4 undoes itself, so the words are what these bytes become.
      title = l.encrypted(2, Words)
      text = l.encrypted(5, Words)
      stored = [Words, Words]
    else:
      # AES begins with 16 bytes that a writer chooses.
      for i, num in [2, 5]:
        for start in ["endobj ( trailer", "endstream endobj"]:
          var iv = default(array[16, byte])
          for j, c in start:
            iv[j] = byte(c)
          stored[i] = l.key.encrypt(
            l.cipher, int32(num), 0, Hello.toOpenArrayByte(0, Hello.high), iv
          )
    let bodies = {
      1: "<</Type/Catalog>>",
      2: "<</Title" & stored[0].literal & ">>",
      5: "<</Length 6 0 R>>\nstream\n" & stored[1] & "\nendstream",
      6: $stored[1].len,
      DictNum: sample(name).encrypt,
    }
    closed(bodies, LostEntries & "/Encrypt 9 0 R" & Id).lost.checkOpened(
      name.passwordOf, [Unreadable], title, text
    )

block costOfTheLock:
  # The scan of a protected file allocates as often as that of an unprotected one, but for
  # a fixed number, however many objects, trailers and dictionaries there are. Nor does it
  # hold more.
  privateAccess(AllocStats)
  proc fileOf(count: int, isLocked: bool): string =
    let lock =
      if isLocked:
        sample("aes128").encrypt
      else:
        encryptOf("aes128", ("/Standard", "/Nostands"))
    let trailer =
      "trailer\n<</Root 1 0 R" & (if isLocked: "/Encrypt" else: "/Nostands") &
      " 9 0 R>>\n"
    result = Head & "1 0 obj\n<</Type/Catalog>>\nendobj\n"
    for i in 1 .. count:
      result.add "9 0 obj\n" & lock & "\nendobj\n" & trailer

  proc cost(pdf: string): int =
    let before = getAllocStats()
    discard rebuildXref(pdf)
    result = (getAllocStats() - before).allocCount

  var more: seq[int] = @[]
  for count in [100, 1000]:
    more.add fileOf(count, isLocked = true).cost - fileOf(count, isLocked = false).cost
  doAssert more[0] == more[1] and more[0] in 1 .. 60, $more
  let before = getMaxMem()
  let pdf = fileOf(4000, isLocked = true)
  discard rebuildXref(pdf)
  doAssert getMaxMem() - before < 30 * pdf.len

type Reading = enum ## What a changed file gives.
  allRight ## The title and the text.
  partRight ## One of them, or none, and nothing else.
  asksForPassword
  isRefused
  saidUnlocked
    ## Its own table was read and its trailer says that there is no lock (`saysNoLock`).
  lockCutAway ## Neither a trailer nor an encryption dictionary is left in the file.

proc readingOf(pdf: string, l: Lock, password: string): Reading =
  ## Fails for bytes as they are stored in a file that tells of its lock, and for any
  ## others that are not the title and the text.
  var title, text = toPdf()
  try:
    var r = openPdf(pdf, password = password)
    let isRebuilt = Unreadable in r.notes or note(nkRebuiltTooLarge) in r.notes
    # A second file that opens says whether an object that is asked for cannot be read.
    try:
      title = r.titleOf
      text = r.load(at(5))
    except PdfSyntaxError, PdfLimitError:
      discard
    let values =
      [title == toPdf(Title), text.kind == pkStream and text.streamData == Hello]
    if r.isProtected:
      doAssert values[0] or title.kind == pkNull, pdf
      doAssert values[1] or text.kind == pkNull, pdf
      result = if values == [true, true]: allRight else: partRight
    elif isRebuilt:
      doAssert "trailer\n<<" notin pdf and "/Filter /Standard" notin pdf, pdf
      result = lockCutAway
    else:
      doAssert pdf.saysNoLock, pdf
      result = saidUnlocked
  except PdfPasswordError:
    result = asksForPassword
  except PdfError:
    result = isRefused

proc damaged(rng: var Rand, pdf: string): string =
  ## One change to the table, the trailer, the startxref or the places of all objects, or
  ## a cut.
  let
    table = pdf.lastTable
    trailer = pdf.rfind("trailer")
    start = pdf.rfind("startxref")
  result = pdf
  let kind = rng.rand(0 .. 5)
  case kind
  of 0, 1, 2:
    let (first, stop) =
      [(table, trailer - 1), (trailer, start - 1), (start, pdf.high)][kind]
    for change in 1 .. rng.rand(1 .. 3):
      result[rng.rand(first .. stop)] = rng.sample("0123456789 nfR>/(")
  of 3:
    result.setLen(rng.rand(Head.len .. pdf.high))
  of 4:
    let first = rng.rand(table .. start)
    result = pdf[0 ..< first] & pdf[rng.rand(first .. pdf.high) .. ^1]
  else:
    result = Head & '%' & repeat('x', rng.rand(0 .. 40)) & "\n" & pdf[Head.len .. ^1]

block damagedAtRandom:
  var rng = initRand(20261226)
  var counts: array[Reading, int]
  for round in 1 .. 2000:
    let name = rng.sample(Locks)
    let l = lockOf(name)
    var pdf = documentFile(name)
    if rng.rand(1) == 0:
      # The lock stands first, so that a cut leaves it.
      pdf = closed(
        @[(DictNum, sample(name).encrypt)] & document(l),
        LostEntries & "/Encrypt 9 0 R" & Id,
      )
    if rng.rand(2) == 0:
      pdf = closed(
        {3: l.text(3, "new")},
        LostEntries & "/Encrypt 9 0 R" & Id,
        before = pdf,
        prev = pdf.lastTable,
      )
    inc counts[rng.damaged(pdf).readingOf(l, name.passwordOf)]
  doAssert counts[allRight] > 1000 and counts[isRefused] > 300, $counts
  doAssert counts[partRight] < 50 and counts[asksForPassword] < 150, $counts
  doAssert counts[saidUnlocked] < 50 and counts[lockCutAway] < 150, $counts
