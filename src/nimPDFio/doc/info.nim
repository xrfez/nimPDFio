## Reads what a file says about itself: its title and author, when and with what it was
## made, its language and its version.

import std/[options, strutils]
import ../[limits, objects, reader, textstring]
from ../xref import headerVersion
import ./catalog

type
  PdfVersion* = object
    ## A version of the PDF format, such as 1.7. 0.0 when a file states none.
    major*, minor*: int

  DocumentDate* = object ## A date as a file states it.
    date*: Option[PdfDate]
      ## None when the text is empty or is no date. Import `nimPDFio/textstring` to name
      ## its type.
    text*: string ## The text as written, in valid UTF-8. Empty when absent.

  DocumentInfo* = object
    ## What a file says about itself. Every text is valid UTF-8, and empty when the file
    ## gives none.
    title*, author*, subject*, keywords*: string
    creator*: string ## The program that made the document the PDF was made from.
    producer*: string ## The program that made the PDF.
    created*, modified*: DocumentDate
    language*: string ## The catalog's `/Lang`, such as `en-US`. It is not checked.
    version*: PdfVersion ## The higher of the header's and the catalog's.

  Entry = object ## The value of a dictionary's entry.
    value: PdfObject
    num: int32 ## The object a note about it names: the one the value stands in.
    isWritten: bool ## The entry is there and is not simply null.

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

proc dateOf(r: var PdfReader, entry: Entry): DocumentDate =
  result = DocumentDate(text: r.textOf(entry, nkInfoText))
  if result.text.len > 0:
    try:
      result.date = some(parsePdfDate(result.text))
    except PdfSyntaxError:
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

proc documentInfo*(r: var PdfReader): DocumentInfo =
  ## Returns what the file says about itself: the entries of the `/Info` dictionary that
  ## the newest trailer names, the catalog's language, and the version. An `/Info` that
  ## only an older trailer names does not count. None of it is checked against the file.
  ##
  ## A text or date that is no string is left out. A date that is none, such as one in a
  ## month 13, is given as its text alone and never as another date. `parsePdfDate` in
  ## `nimPDFio/textstring` tells which spellings are read. All of this is noted, as are
  ## an `/Info` that is no dictionary, a version that is none, and a file without a
  ## catalog, which has no language. A catalog beyond a limit is noted under the object
  ## `/Root` names; without a usable `/Root`, under 0. What is absent or null is not
  ## noted.
  ##
  ## An object beyond a limit counts as null, with a note. Raises `PdfUnsupportedError`
  ## when an object it needs lies in an object stream with a filter that `decoded`
  ## refuses.
  result = DocumentInfo()
  # The search for a catalog can correct the file's table, which may have hidden /Info.
  let catalog = r.findCatalog
  result.version = r.readVersion(catalog)
  result.language = r.textOf(r.entry(catalog.dict, "Lang", catalog.id.num), nkLangWrong)
  var info = r.entry(r.trailer, "Info", 0)
  if info.value.kind == pkDict:
    let dict = move(info.value.dictVal)
    template text(key: string): string =
      r.textOf(r.entry(dict, key, info.num), nkInfoText)

    result.title = text("Title")
    result.author = text("Author")
    result.subject = text("Subject")
    result.keywords = text("Keywords")
    result.creator = text("Creator")
    result.producer = text("Producer")
    result.created = r.dateOf(r.entry(dict, "CreationDate", info.num))
    result.modified = r.dateOf(r.entry(dict, "ModDate", info.num))
  elif info.isWritten:
    r.addNote(nkInfoWrong, info.num)
