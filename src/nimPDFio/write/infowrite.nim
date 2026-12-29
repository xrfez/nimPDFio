## What a written file says about itself: its `/Info` dictionary and its XMP packet.
## Both are made from the same fields, so that they say the same.

import std/[options, strutils, unicode]
import ../[objects, textstring]

type InfoFields* = object ## Every text is UTF-8 and empty when not given.
  title*, subject*, keywords*, creator*, language*: string
  authors*: seq[string]
  created*, modified*: Option[PdfDate]

# The characters of UTF-8 text that XML 1.0 cannot hold, not even as a reference.
func isOutsideXml(rune: Rune): bool =
  let n = int(rune)
  result = n < 32 and n notin [9, 10, 13] or n in [0xfffe, 0xffff]

func needsPacket*(fields: InfoFields): bool =
  ## A file that has no more than a title and the date it was made has no packet, so
  ## that such a file does not change.
  fields.authors.len > 0 or fields.subject.len > 0 or fields.keywords.len > 0 or
    fields.creator.len > 0 or fields.language.len > 0 or fields.modified.isSome

iterator texts(fields: InfoFields): (string, string) =
  ## Each text with the name that an error gives it.
  yield ("title", fields.title)
  for author in fields.authors:
    yield ("author", author)
  yield ("subject", fields.subject)
  yield ("keywords", fields.keywords)
  yield ("creator", fields.creator)

func isLanguageTag(tag: string): bool =
  ## A tag such as `de-CH`: 2 or 3 letters, or `x` or `i` with a subtag. Each later
  ## subtag is 1 to 8 letters or digits; the last has at least 2, or 1 after `x`, and so
  ## does a subtag that follows a one-letter subtag other than `x`, as in an extension.
  let parts = tag.split('-')
  result = parts.len > 0 and parts[0].len > 0 and parts[0].allCharsInSet(Letters)
  if result:
    let head = parts[0]
    let privateUse = head.len == 1 and head[0].toLowerAscii in {'x', 'i'}
    result = head.len in 2 .. 3 or (privateUse and parts.len > 1)
    var afterX = head.len == 1 and head[0].toLowerAscii == 'x'
    var afterSingleton = head.len == 1 and not afterX
    for i in 1 ..< parts.len:
      let part = parts[i]
      let low =
        if afterX:
          1
        elif i < parts.len - 1 and not afterSingleton:
          1
        else:
          2
      result = result and part.len in low .. 8 and part.allCharsInSet(Letters + Digits)
      afterSingleton =
        part.len == 1 and part[0].isAlphaAscii and part[0].toLowerAscii != 'x'
      if part.len == 1 and part[0].toLowerAscii == 'x':
        afterX = true

func check*(fields: InfoFields) =
  ## Raises `PdfValueError`, naming the field, for what the file cannot hold.
  for (name, text) in fields.texts:
    try:
      discard encodeTextString(text)
    except PdfValueError as e:
      raise newException(PdfValueError, "PDF " & name & ": " & e.msg)
    if fields.needsPacket:
      for rune in text.runes:
        if rune.isOutsideXml:
          raise newException(
            PdfValueError,
            "PDF " & name & ": U+" & toHex(int(rune), 4) & " cannot be in XMP",
          )
  if fields.language.len > 0 and not fields.language.isLanguageTag:
    raise newException(PdfValueError, "PDF language is no tag such as de-CH")
  for (name, date) in [("created", fields.created), ("modified", fields.modified)]:
    if date.isSome:
      try:
        discard formatPdfDate(date.get)
      except PdfValueError as e:
        raise newException(PdfValueError, "PDF " & name & ": " & e.msg)

const AuthorBlanks = Whitespace + {'\0'}

func isAndWord(name: string): bool =
  ## The word `and`, alone or before a blank. The reader takes it for a join only before
  ## a blank; `andrea` is a name of its own.
  name.startsWith("and") and (name.len == 3 or name[3] in AuthorBlanks)

func infoAuthors(authors: openArray[string]): string =
  ## Several authors in one text. A later name that starts with `&`, or is the word
  ## `and`, is quoted, so a join is not read as cutting that name.
  var parts: seq[string] = @[]
  var seen = 0
  for author in authors:
    let name = author.strip(chars = AuthorBlanks)
    if name.len > 0:
      if seen > 0 and (name.startsWith("&") or name.isAndWord):
        parts.add "\"" & name & "\""
      else:
        parts.add author
      inc seen
  result = parts.join("; ")

func infoDict*(fields: InfoFields): PdfDict =
  ## The `/Info` dictionary. Several authors stand in one text, with semicolons. A
  ## later name that starts with `&`, or is the word `and`, is quoted, so it is read as
  ## one name.
  result = PdfDict()
  for (key, text) in {
    "Title": fields.title,
    "Author": infoAuthors(fields.authors),
    "Subject": fields.subject,
    "Keywords": fields.keywords,
    "Creator": fields.creator,
  }:
    if text.len > 0:
      result[key] = toPdf(encodeTextString(text))
  for (key, date) in {"CreationDate": fields.created, "ModDate": fields.modified}:
    if date.isSome:
      result[key] = toPdf(formatPdfDate(date.get))

func addEscaped(xml: var string, text: string) =
  for c in text:
    case c
    of '<':
      xml.add "&lt;"
    of '>':
      xml.add "&gt;"
    of '&':
      xml.add "&amp;"
    of '\r':
      xml.add "&#13;" # An XML reader makes a line feed of one that stands as it is.
    else:
      xml.add c

func addElement(xml: var string, name, text: string) =
  if text.len > 0:
    xml.add "<" & name & ">"
    xml.addEscaped(text)
    xml.add "</" & name & ">\n"

func addList(
    xml: var string, name, kind: string, entries: openArray[string], attributes = ""
) =
  if entries.len > 0:
    xml.add "<" & name & "><rdf:" & kind & ">\n"
    for entry in entries:
      xml.add "<rdf:li" & attributes & ">"
      xml.addEscaped(entry)
      xml.add "</rdf:li>\n"
    xml.add "</rdf:" & kind & "></" & name & ">\n"

func addAlternative(xml: var string, name, text: string) =
  if text.len > 0:
    xml.addList(name, "Alt", [text], " xml:lang=\"x-default\"")

func isoDate(date: Option[PdfDate]): string =
  ## The date in the packet's spelling. It is in UTC, as every date of a written file.
  result = ""
  if date.isSome:
    let at = date.get
    result =
      align($at.year, 4, '0') & "-" & align($at.month, 2, '0') & "-" &
      align($at.day, 2, '0') & "T" & align($at.hour, 2, '0') & ":" &
      align($at.minute, 2, '0') & ":" & align($at.second, 2, '0') & "Z"

func xmpPacket*(fields: InfoFields): string =
  ## The XMP packet in UTF-8. The fields must have passed `check`.
  result =
    "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n" &
    "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n" &
    "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n" &
    "<rdf:Description rdf:about=\"\"\n" &
    " xmlns:dc=\"http://purl.org/dc/elements/1.1/\"\n" &
    " xmlns:pdf=\"http://ns.adobe.com/pdf/1.3/\"\n" &
    " xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\">\n"
  result.addAlternative("dc:title", fields.title)
  result.addList("dc:creator", "Seq", fields.authors)
  result.addAlternative("dc:description", fields.subject)
  if fields.language.len > 0:
    result.addList("dc:language", "Bag", [fields.language])
  result.addElement("pdf:Keywords", fields.keywords)
  result.addElement("xmp:CreatorTool", fields.creator)
  result.addElement("xmp:CreateDate", isoDate(fields.created))
  result.addElement("xmp:ModifyDate", isoDate(fields.modified))
  result.add "</rdf:Description>\n</rdf:RDF>\n</x:xmpmeta>\n<?xpacket end=\"w\"?>"
