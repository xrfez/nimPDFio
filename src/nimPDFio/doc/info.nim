## Reads what a file says about itself: its title and author, when and with what it was
## made, its language, its version and the standards that it claims to follow.

import std/[options, strutils]
import ../[filters, limits, objects, reader, textstring]
from ../xref import headerVersion
import ./[catalog, infojoin, xmp]

type
  PdfVersion* = object
    ## A version of the PDF format, such as 1.7. 0.0 when a file states none.
    major*, minor*: int

  DocumentDate* = object ## A date as a file states it.
    date*: Option[PdfDate]
      ## None when the text is empty or is no date. Import `nimPDFio/textstring` to name
      ## its type.
    text*: string ## The text as written, in valid UTF-8. Empty when absent.

  InfoField* = enum
    ## A field that a file can give in `/Info`, in its XMP packet or in both.
    ifTitle = "title"
    ifAuthor = "author"
    ifSubject = "subject"
    ifKeywords = "keywords"
    ifCreator = "creator"
    ifProducer = "producer"
    ifCreated = "created"
    ifModified = "modified"

  DocumentInfo* = object
    ## What a file says about itself. Every text is valid UTF-8, and empty when the file
    ## gives none.
    title*: string
    author*: string
      ## Several authors of the XMP packet stand with semicolons between them.
    subject*, keywords*: string
    creator*: string ## The program that made the document the PDF was made from.
    producer*: string ## The program that made the PDF.
    created*, modified*: DocumentDate
    language*: string ## The catalog's `/Lang`, such as `en-US`. It is not checked.
    version*: PdfVersion ## The higher of the header's and the catalog's.
    origins*: array[InfoField, InfoPlace] ## Which place each field was taken from.
    claims*: seq[StandardClaim]
      ## The standards that the file claims to follow, those of the packet first. Nothing
      ## has checked whether it does.

  Entry = object ## The value of a dictionary's entry.
    value: PdfObject
    num: int32 ## The object a note about it names: the one the value stands in.
    isWritten: bool ## The entry is there and is not simply null.

  Packet = object ## The XMP packet of a file.
    data: string ## Its bytes, without the filters of the stream. Empty for none.
    num: int32 ## The object a note about it names.

  Join = object ## The two places as they are joined.
    info: PdfDict
    num: int32 ## The object that `info` stands in.
    origins: array[InfoField, InfoPlace]

const Differs: array[InfoField, PdfNoteKind] = [
  ifTitle: nkTitleDiffers,
  ifAuthor: nkAuthorDiffers,
  ifSubject: nkSubjectDiffers,
  ifKeywords: nkKeywordsDiffers,
  ifCreator: nkCreatorDiffers,
  ifProducer: nkProducerDiffers,
  ifCreated: nkCreatedDiffers,
  ifModified: nkModifiedDiffers,
]

func `$`*(version: PdfVersion): string =
  ## Writes the version as a file does, such as `1.7`.
  $version.major & "." & $version.minor

func `<`*(a, b: PdfVersion): bool =
  ## True when `a` is an older version than `b`.
  (a.major, a.minor) < (b.major, b.minor)

func `<=`*(a, b: PdfVersion): bool =
  ## True when `a` is `b` or an older version.
  (a.major, a.minor) <= (b.major, b.minor)

proc entry(r: var PdfReader, dict: PdfDict, key: string, holder: int32): Entry =
  ## Looks up an entry of a dictionary that stands in object `holder`. The rest can do
  ## without it, so an object beyond a limit is noted and counts as null.
  let written = dict.getOrDefault(key)
  result = Entry(num: holder, isWritten: written.kind != pkNull)
  try:
    var found = r.lookUp(written)
    if found.id.num != 0:
      result.num = found.id.num
    result.value = move(found.value)
  except PdfLimitError:
    # Only a reference can lead to an object that is too large.
    result.num = written.refVal.num
    r.addNote(nkObjectUnreadable, result.num)

proc textOf(r: var PdfReader, entry: Entry, fault: PdfNoteKind): string =
  ## Returns the text of an entry. `fault` notes one that is no string, and unreadable
  ## bytes.
  result = ""
  if entry.value.kind == pkString:
    var decoded = decodeTextString(entry.value.strVal)
    if decoded.repaired:
      r.addNote(fault, entry.num)
    result = move(decoded.text)
  elif entry.isWritten:
    r.addNote(fault, entry.num)

func toDocumentDate*(text: sink string): DocumentDate =
  ## The date that `text` states, with its parts where `parsePdfDate` can read it.
  result = DocumentDate(text: text)
  if result.text.len > 0:
    try:
      result.date = some(parsePdfDate(result.text))
    except PdfSyntaxError:
      discard # The format allows any text.

proc dateOf(r: var PdfReader, entry: Entry): DocumentDate =
  result = r.textOf(entry, nkInfoText).toDocumentDate
  if result.text.len > 0 and result.date.isNone:
    r.addNote(nkInfoDate, entry.num)

func parseVersion(text: string): Option[PdfVersion] =
  ## Every version so far is a digit, a point and a digit.
  result = none(PdfVersion)
  if text.len == 3 and text[0] in Digits and text[1] == '.' and text[2] in Digits:
    result =
      some(PdfVersion(major: ord(text[0]) - ord('0'), minor: ord(text[2]) - ord('0')))

proc readVersion(r: var PdfReader, catalog: PdfCatalog): PdfVersion =
  ## An update cannot change the header, so it states a newer version in the catalog.
  let header = parseVersion(headerVersion(r.bytes))
  if header.isNone:
    r.addNote(nkVersionWrong)
  let entry = r.entry(catalog.dict, "Version", catalog.id.num)
  var stated = none(PdfVersion)
  if entry.value.kind == pkName:
    stated = parseVersion(string(entry.value.nameVal))
  if entry.isWritten and stated.isNone:
    r.addNote(nkVersionWrong, entry.num)
  result = max(header.get(PdfVersion()), stated.get(PdfVersion()))

proc findCatalog(r: var PdfReader): PdfCatalog =
  ## Returns an empty catalog, with a note, for a file without a usable one. One that
  ## `/Root` names and that is beyond a limit is noted under that object's number.
  let root = r.trailer.getOrDefault("Root")
  try:
    result = r.catalog
  except PdfSyntaxError:
    r.addNote(nkCatalogMissing)
    result = PdfCatalog()
  except PdfLimitError:
    # Only a reference can lead to an object that is too large.
    r.addNote(nkCatalogMissing, root.refVal.num)
    result = PdfCatalog()

proc readPacket(r: var PdfReader, catalog: PdfCatalog): Packet =
  ## Returns the packet that the catalog's `/Metadata` leads to. The rest can do without
  ## it, so one that cannot be read is noted, whatever the reason.
  let written = catalog.dict.getOrDefault("Metadata")
  result = Packet(num: catalog.id.num)
  if written.kind == pkRef:
    result.num = written.refVal.num
  if written.kind != pkNull:
    try:
      let found = r.peek(written)
      if found.id.num != 0:
        result.num = found.id.num
      # Refuses what is no stream, too.
      let data = r.decoded(found.id)
      result.data = newString(data.len)
      if data.len > 0:
        copyMem(addr result.data[0], addr data[0], data.len)
    except PdfError:
      r.addNote(nkPacketUnread, result.num)

proc readFields(r: var PdfReader, packet: Packet): XmpFields =
  try:
    result = parseXmp(packet.data, r.limits)
    if result.faults != {}:
      r.addNote(nkPacketFault, packet.num)
  except PdfLimitError:
    r.addNote(nkPacketUnread, packet.num)
    result = XmpFields()

proc initJoin(r: var PdfReader): Join =
  ## Starts with the `/Info` of the newest trailer.
  var info = r.entry(r.trailer, "Info", 0)
  result = Join(num: info.num)
  if info.value.kind == pkDict:
    result.info = move(info.value.dictVal)
  elif info.isWritten:
    r.addNote(nkInfoWrong, info.num)

proc settle(
    join: var Join,
    r: var PdfReader,
    field: InfoField,
    num: int32,
    ofInfo, ofPacket: string,
    isSame: bool,
) =
  ## Says which place a field is taken from, and notes under `num` when the two differ.
  ## A text of blanks alone says nothing. Neither does an entry of `/Info` that is no
  ## text, which has a note of its own.
  let infoSays = not ofInfo.isBlank
  let packetSays = not ofPacket.isBlank
  if infoSays and packetSays and not isSame:
    r.addNote(Differs[field], num)
  if packetSays and not infoSays:
    join.origins[field] = ipPacket
  elif ofInfo.len > 0:
    join.origins[field] = ipInfo

proc text(
    join: var Join, r: var PdfReader, field: InfoField, key, ofPacket: string
): string =
  ## Returns the text of a field: that of `/Info`, or the packet's where `/Info` says
  ## nothing.
  let entry = r.entry(join.info, key, join.num)
  result = r.textOf(entry, nkInfoText)
  join.settle(r, field, entry.num, result, ofPacket, sameText(result, ofPacket))
  if join.origins[field] == ipPacket:
    result = ofPacket

proc author(join: var Join, r: var PdfReader, authors: seq[string]): string =
  ## Returns the authors. The packet lists them one by one and `/Info` has one text, so
  ## the two are compared name by name. Where `/Info` says nothing, those of the packet
  ## stand with semicolons between them.
  let entry = r.entry(join.info, "Author", join.num)
  result = r.textOf(entry, nkInfoText)
  let ofPacket = authors.listed("; ")
  let isSame = sameAuthors(result, authors)
  join.settle(r, ifAuthor, entry.num, result, ofPacket, isSame)
  if join.origins[ifAuthor] == ipPacket:
    result = ofPacket

proc date(
    join: var Join, r: var PdfReader, field: InfoField, key: string, ofPacket: XmpDate
): DocumentDate =
  let entry = r.entry(join.info, key, join.num)
  result = r.dateOf(entry)
  var isSame = sameText(result.text, ofPacket.text)
  if result.date.isSome and ofPacket.date.isSome:
    isSame = sameMoment(result.date.get, ofPacket.date.get)
  join.settle(r, field, entry.num, result.text, ofPacket.text, isSame)
  if join.origins[field] == ipPacket:
    result = DocumentDate(date: ofPacket.date, text: ofPacket.text)

proc claims(join: Join, r: var PdfReader, packet: XmpFields): seq[StandardClaim] =
  ## Older files make their claims in `/Info`.
  result = packetClaims(packet)
  for (key, standard) in {"GTS_PDFA1Version": stPdfA, "GTS_PDFXVersion": stPdfX}:
    let entry = r.entry(join.info, key, join.num)
    let text = r.textOf(entry, nkInfoText)
    if not text.isBlank and not result.join(infoClaim(standard, text)):
      r.addNote(nkClaimDiffers, entry.num)

proc xmpPacket*(r: var PdfReader): string =
  ## Returns the bytes of the file's XMP packet as they stand, with the filters of its
  ## stream undone and decrypted: XML in the encoding that the file chose. Empty when the
  ## catalog has no `/Metadata`. `parseXmp` of `nimPDFio/doc/xmp` reads its fields and
  ## tells its faults one by one. The packets of single pages and images are not looked
  ## for.
  ##
  ## Unpacks the stream at each call. One that cannot be read, such as one beyond
  ## `maxDecodedStreamBytes` or with an unknown filter, gives nothing and is noted. One
  ## whose packed data is damaged gives the bytes before the damage, with `nkDataDamaged`.
  ## A file without a catalog is noted like by `documentInfo`, which tells when
  ## `PdfUnsupportedError` is raised.
  let catalog = r.findCatalog
  result = r.readPacket(catalog).data

proc documentInfo*(r: var PdfReader): DocumentInfo =
  ## Returns what the file says about itself: the entries of the `/Info` dictionary that
  ## the newest trailer names, the fields of the XMP packet that the catalog's `/Metadata`
  ## leads to, the catalog's language, and the version. An `/Info` that only an older
  ## trailer names does not count. None of it is checked against the file.
  ##
  ## Each field is that of `/Info`, as viewers show it. Where `/Info` has none, or blanks
  ## alone, it is the packet's, and `origins` tells which. Where the two say different
  ## things, a note such as `nkTitleDiffers` names the field, and nothing is corrected.
  ## These count as the same: texts that differ only in blanks at the ends or in the kind
  ## and number of blanks and line ends between words; the authors of the packet and one
  ## text that has their names in the same order, joined by commas, semicolons, `&` or
  ## `and`, a name in double quotes or not; and dates that are the same as far as both
  ## are written, whatever their zones: `D:20240315` is any moment of that day. When one
  ## of two dates tells no zone, their fields are compared as they stand.
  ##
  ## `claims` has what the packet says of PDF/A, PDF/UA and PDF/X, and what older files
  ## say in the `/GTS_PDFA1Version` and `/GTS_PDFXVersion` of `/Info`. When both places
  ## claim one standard differently, both claims are listed, with a note.
  ##
  ## A text or date of `/Info` that is no string is left out, and does not differ from
  ## what the packet says. A date that is none, such as
  ## one in a month 13, is given as its text alone and never as another date.
  ## `parsePdfDate` in `nimPDFio/textstring` tells which spellings are read. All of this is
  ## noted, as are an `/Info` that is no dictionary, a packet that cannot be read or has a
  ## fault, a version that is none, and a file without a catalog, which has neither a
  ## language nor a packet. A catalog beyond a limit is noted under the object `/Root`
  ## names; without a usable `/Root`, under 0. What is absent or null is not noted.
  ##
  ## Each call unpacks and reads the packet again, however large, so keep the result. An
  ## object beyond a limit counts as null, with a note. Raises `PdfUnsupportedError` when
  ## an object it needs, other than the packet, lies in an object stream with a filter
  ## that `decoded` refuses.
  result = DocumentInfo()
  # The search for a catalog can correct the file's table, which may have hidden /Info.
  let catalog = r.findCatalog
  result.version = r.readVersion(catalog)
  result.language = r.textOf(r.entry(catalog.dict, "Lang", catalog.id.num), nkLangWrong)
  let packet = r.readFields(r.readPacket(catalog))
  var join = r.initJoin
  result.title = join.text(r, ifTitle, "Title", packet.title)
  result.author = join.author(r, packet.authors)
  result.subject = join.text(r, ifSubject, "Subject", packet.subject)
  result.keywords = join.text(r, ifKeywords, "Keywords", packet.keywords)
  result.creator = join.text(r, ifCreator, "Creator", packet.creatorTool)
  result.producer = join.text(r, ifProducer, "Producer", packet.producer)
  result.created = join.date(r, ifCreated, "CreationDate", packet.created)
  result.modified = join.date(r, ifModified, "ModDate", packet.modified)
  result.claims = join.claims(r, packet)
  result.origins = join.origins
