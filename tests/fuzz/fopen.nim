## Opens a file and loads every object its tables list.
##
## Build and run it with `nim fuzz fopen`.
## Fuzz settings: max_len=16384, timeout=5

import std/[assertions, importutils, options, strutils]
import nimPDFio/[document, filewriter, limits, objects, reader, xref]
import ../cryptsamples

privateAccess(PdfReader)
privateAccess(XrefTable)
privateAccess(XrefEntry)

proc objectsSeed(): string =
  ## A file with every kind of object and streams with direct and indirect lengths.
  var w = initPdfWriter()
  let root = w.reserve()
  var dict: PdfDict
  dict["Name"] = toPdf(PdfName("A B"))
  dict["Values"] = toPdf(@[toPdf(), toPdf(true), toPdf(-7), toPdf(0.5), toPdf("(\\")])
  dict["Self"] = toPdf(root)
  w.put(root, toPdf(dict))
  let text = w.add(toPdf(PdfDict(), "BT ET"))
  discard w.add(toPdf(text))
  w.finish(root, text)
  result = w.take()

proc updatedSeed(): string =
  ## A file with an update that replaces one object and frees another.
  result = objectsSeed()
  let prev = result.rfind("\nxref\n") + 1
  let first = result.len
  result.add "1 0 obj\n<</Length 3 0 R>>\nstream\r\nabc\r\nendstream\nendobj\n"
  let table = result.len
  result.add "xref\n1 2\n" & align($first, 10, '0') & " 00000 n \n0000000000 00001 f \n"
  result.add "trailer\n<</Size 4/Root 1 0 R/Prev " & $prev & ">>\n"
  result.add "startxref\n" & $table & "\n%%EOF\n"

func streamTable(body, rows, dict: string): string =
  ## Adds a table that is a stream of plain rows, with three fields of 1, 2 and 1 bytes.
  body & "9 0 obj\n<</Type/XRef/Size 10/W[1 2 1]/Length " & $rows.len & dict &
    ">>\nstream\n" & rows & "\nendstream\nendobj\nstartxref\n" & $body.len & "\n%%EOF\n"

func row(kind, place, detail: int): string =
  char(kind) & char(place shr 8) & char(place and 0xFF) & char(detail)

proc streamTableSeed(): string =
  ## An update whose table is a stream, with entries of every kind, over a classic file.
  let old = objectsSeed()
  let prev = old.rfind("\nxref\n") + 1
  let body = old & "2 0 obj\n(new)\nendobj\n"
  let rows = row(1, old.len, 0) & row(2, 7, 0) & row(3, 1, 0)
  result = streamTable(body, rows, "/Index[2 1 5 2]/Root 1 0 R/Prev " & $prev)

proc hybridSeed(): string =
  ## A classic table that calls object 2 free, and the stream that says where it is.
  let body = "%PDF-1.5\n1 0 obj\n<</A 2 0 R>>\nendobj\n"
  let two = body & "2 0 obj\n(two)\nendobj\n"
  let stream = streamTable(two, row(1, body.len, 0), "/Index[2 1]")
  result = stream & "xref\n0 3\n0000000000 65535 f \n0000000009 00000 n \n"
  result.add "0000000000 00000 f \ntrailer\n<</Size 10/Root 1 0 R/XRefStm " & $two.len
  result.add ">>\nstartxref\n" & $stream.len & "\n%%EOF\n"

proc objectStreamSeed(): string =
  ## An object stream with a value of each kind, and streams that need what lies in it. It
  ## names one of its own objects as its length.
  let values = ["<</A 4 0 R/B[1 2.5 null]>>", "(two)", "3", "1 0 R"]
  var pairs, text = ""
  for i, value in values:
    pairs.add $(i + 4) & " " & $text.len & " "
    text.add value & "\n"
  let holder =
    "<</Type/ObjStm/N 4/First " & $pairs.len & "/Length 6 0 R>>\nstream\n" & pairs & text
  let first = "%PDF-1.5\n"
  let second = first & "1 0 obj\n<</Length 6 0 R>>\nstream\nabc\nendstream\nendobj\n"
  let body = second & "2 0 obj\n" & holder & "endstream\nendobj\n"
  var rows = row(1, first.len, 0) & row(1, second.len, 0)
  for i in 0 .. values.high:
    rows.add row(2, 2, i)
  result = streamTable(body, rows, "/Index[1 2 4 4]/Root 4 0 R")

func brokenTableSeed(): string =
  ## A table that breaks off inside a string, where a row or the trailer has to stand.
  let body = "%PDF-1.4\n1 0 obj\n(one)\nendobj\n"
  body & "xref\n0 1\n0000000000 65535 f \n(a string that never ends\nstartxref\n" &
    $body.len & "\n%%EOF\n"

proc protectedSeed(): string =
  ## A file that opens with the empty password, with a string and a stream that qpdf encrypted.
  let known = sample("rc128empty")
  result = "%PDF-1.5\n"
  var rows = row(1, result.len, 0)
  result.add "2 0 obj\n<</Title<" & known.title.toHex & ">>>\nendobj\n"
  rows.add row(1, result.len, 0)
  result.add "6 0 obj\n<</Length " & $known.page.len & "/Filter/Crypt/DP<</Name/X>>>>"
  result.add "\nstream\n" & known.page & "\nendstream\nendobj\n"
  let id = "/ID[<" & FileId.toHex & ">]"
  result =
    streamTable(result, rows, "/Index[2 1 6 1]" & id & "/Encrypt" & known.encrypt)

proc lostTableSeed(): string =
  ## A file that opens with the empty password and has an update, both with a classic
  ## trailer. The last startxref leads past its end, so only a scan finds the lock.
  let known = sample("rc128empty")
  let trailer = "trailer\n<</Root 1 0 R/Encrypt 9 0 R/ID[<" & FileId.toHex & ">]>>\n"
  result = "%PDF-1.5\n1 0 obj\n<</Type/Catalog>>\nendobj\n9 0 obj\n"
  result.add known.encrypt & "\nendobj\n" & trailer
  result.add "2 0 obj\n<</Title<" & known.title.toHex & ">>>\nendobj\n"
  result.add "xref\n0 0\n" & trailer & "startxref\n99999\n%%EOF\n"

proc searchedTableSeed(): string =
  ## The update of `streamTableSeed` behind a startxref that leads past the end, so that the
  ## scan has to choose between its table and the older one.
  let known = streamTableSeed()
  result = known[0 ..< known.rfind("startxref\n")] & "startxref\n99999\n%%EOF\n"

proc pageSeed(): string =
  var d = initPdfDocument("Title")
  d.addPage(PageSize(width: 10, height: 20), "0 0 m")
  d.finish()
  result = d.take()

proc openSeeds*(): seq[string] =
  ## Small files made by the writer, three with tables that are streams, one of them not
  ## where the file says, one with an object stream, one with a damaged table, and two that
  ## are protected, one with a lost table.
  @[
    objectsSeed(),
    updatedSeed(),
    pageSeed(),
    streamTableSeed(),
    hybridSeed(),
    objectStreamSeed(),
    brokenTableSeed(),
    protectedSeed(),
    lostTableSeed(),
    searchedTableSeed(),
  ]

proc tryOpen(data: string, options: PdfLimits): Option[PdfReader] {.raises: [].} =
  try:
    result = some(openPdf(data, options))
  except PdfError:
    result = none(PdfReader)

proc tryLoad(
    r: var PdfReader, at: PdfRef, follow: bool
): Option[PdfObject] {.raises: [].} =
  try:
    result = some(
      if follow:
        r.resolve(toPdf(at))
      else:
        r.load(at)
    )
  except PdfError:
    result = none(PdfObject)

func same(a, b: Option[PdfObject]): bool {.raises: [].} =
  # Object equality has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    result = a.isSome == b.isSome and (a.isNone or a.get == b.get)

proc checkExtraEntry(data: string, sound: var PdfReader) {.raises: [].} =
  ## Adds an entry in use that leads to some byte of the file. No other object changes.
  var crowded = tryOpen(data, PdfLimits())
  doAssert crowded.isSome
  let known = sound.table.entries
  let num =
    if known.len > 0:
      known[^1].num
    else:
      0
  if num < high(int32):
    # Bytes and length together choose the place, so that changed files try others.
    var place = data.len
    for c in data:
      place = (place * 31 + ord(c)) mod (data.len + 1)
    let extra = XrefEntry(
      num: num + 1, inUse: true, offset: int64(max(0, place - sound.table.base))
    )
    crowded.get.table.entries.add extra
    for entry in known:
      let at = PdfRef(num: entry.num, gen: uint16(entry.gen and 0xFFFF))
      doAssert same(sound.tryLoad(at, false), crowded.get.tryLoad(at, false)),
        "the entry of another object changed an object"
    doAssert crowded.get.notes.len == 0, "the entry of another object added a note"

proc checkOpen*(data: string) {.raises: [].} =
  ## Only a PDF error may stop opening or loading, what a reader keeps must not change
  ## what it returns, and one more entry must not change a sound file.
  var opened = tryOpen(data, PdfLimits())
  var forgetful = tryOpen(data, PdfLimits(maxCachedBytes: 0))
  doAssert opened.isSome == forgetful.isSome
  if opened.isSome:
    var notesOnce = 0
    # The first pass can meet an entry that has the table corrected. Then all is settled.
    var settled: seq[Option[PdfObject]] = @[]
    for pass in 1 .. 3:
      var i = 0
      # A copy, as loading can correct the table.
      let entries = opened.get.table.entries
      for entry in entries:
        for follow in [false, true]:
          let at = PdfRef(num: entry.num, gen: uint16(entry.gen and 0xFFFF))
          let value = opened.get.tryLoad(at, follow)
          doAssert same(value, forgetful.get.tryLoad(at, follow)),
            "cache changed a value"
          if pass == 2:
            settled.add value
          elif pass == 3:
            doAssert same(value, settled[i]), "loading again changed a value"
          inc i
      if pass == 2:
        notesOnce = opened.get.notes.len
    doAssert opened.get.notes.len == notesOnce, "loading again added a note"
    doAssert opened.get.notes == forgetful.get.notes
    # With an entry that leads nowhere, one more can change what the scan makes of it.
    if notesOnce == 0 and not opened.get.scanned:
      checkExtraEntry(data, opened.get)

func pointedAtLastTable*(data: string): string =
  ## Adds a `startxref` that is right, so that a changed length does not hide the rest.
  # The seeds have their stream tables as object 9.
  let table = max(data.rfind("\nxref"), data.rfind("\n9 0 obj")) + 1
  let start = table - max(data.find("%PDF-"), 0)
  data & "\nstartxref\n" & $start & "\n%%EOF\n"

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in openSeeds():
      writeFile(corpus / ("open-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      var file = newString(size)
      if size > 0:
        copyMem(addr file[0], data, size)
      checkOpen(file)
      checkOpen(pointedAtLastTable(file))
      result = 0
