## Reads the fields of an XMP packet, the XML in which a file says what it is: title,
## authors, dates, and the standards that it claims to follow.

include ../buildmode

import std/[options, parseutils, strutils, tables, unicode]
import ../[limits, textstring]

type
  XmpFault* = enum
    ## What is wrong with a packet. The text of each says it to a user.
    xfUtf32 = "the packet is in UTF-32, which is not read"
    xfNotXmp = "the packet holds something other than XMP"
    xfDamaged = "the XML of the packet is damaged or cut off"
    xfBytes = "the packet holds bytes that are no text"
    xfNumber = "a character in the packet is given by a number that stands for none"
    xfEntity = "the packet uses an entity of its own, which was left out"
    xfRepeated = "the packet gives a property more than once, and the first counts"
    xfValue = "a property in the packet has a value of an unknown form"
    xfDate = "a date in the packet is none"

  XmpDate* = object ## A date as a packet states it.
    date*: Option[PdfDate]
      ## None when the text is empty or is no date. Import `nimPDFio/textstring` to name
      ## its type.
    text*: string ## The text as written.

  XmpFields* = object
    ## What a packet says about its file. Every text is valid UTF-8, and empty when the
    ## packet gives none. The claims are the packet's own words: nothing checks them.
    title*: string
    authors*: seq[string] ## In the packet's order, without empty ones.
    subject*: string ## `dc:description`, which goes with `/Subject`.
    keywords*: string ## `pdf:Keywords`. The list `dc:subject` is not read.
    creatorTool*: string ## The program that made the document the PDF was made from.
    producer*: string ## The program that made the PDF.
    created*, modified*: XmpDate
    pdfaPart*: string ## The part of PDF/A that the file claims to follow, such as `2`.
    pdfaLevel*: string ## The level of PDF/A claimed, such as `B`. Part 4 may have none.
    pdfuaPart*: string ## The part of PDF/UA claimed, such as `1`.
    pdfxVersion*: string ## The version of PDF/X claimed, such as `PDF/X-4`.
    faults*: set[XmpFault]

  Space = enum
    ## The namespaces that count, by their addresses. `spOther` is any other and none.
    spOther = ""
    spXml = "http://www.w3.org/XML/1998/namespace"
    spRdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    spDc = "http://purl.org/dc/elements/1.1/"
    spXmp = "http://ns.adobe.com/xap/1.0/"
    spPdf = "http://ns.adobe.com/pdf/1.3/"
    spPdfa = "http://www.aiim.org/pdfa/ns/id/"
    spPdfua = "http://www.aiim.org/pdfua/ns/id/"
    spPdfx = "http://www.npes.org/pdfx/ns/id/"
    spPdfxOld = "http://ns.adobe.com/pdfx/1.3/"

  Name = object ## The name of an element or attribute, its prefix resolved.
    space: Space
    local: string

  Property = enum
    ppNone
    ppTitle
    ppAuthors
    ppSubject
    ppKeywords
    ppCreatorTool
    ppProducer
    ppCreated
    ppModified
    ppPdfaPart
    ppPdfaLevel
    ppPdfuaPart
    ppPdfxVersion
    ppPdfxOldVersion ## Where files of PDF/X-1a and PDF/X-3 repeat the entry of /Info.

  Role = enum ## What an element is to the reader, by its name and where it stands.
    rlOutside ## Not yet inside `rdf:RDF`, such as `x:xmpmeta`.
    rlUnread ## Passed over with all it holds.
    rlRdf
    rlDescription ## An `rdf:Description` whose children are properties of the file.
    rlProperty ## A property that is a field.
    rlList ## An `rdf:Alt`, `rdf:Bag` or `rdf:Seq` in a property.
    rlEntry ## An `rdf:li` of the list.
    rlQualified ## An `rdf:Description` around an `rdf:value` and its qualifiers.
    rlValue ## An `rdf:value`.

  Element = object ## An element whose end has not been read.
    tag: Slice[int] ## The name as written.
    role: Role
    rebound: int ## How many entries `Packet.rebound` had before it.
    hasElements: bool ## Its value is not the text directly in it.
    hasValue: bool ## One of its elements or attributes is a value or a list of them.
    isDefault: bool ## The nearest `xml:lang` around its text says `x-default`.
    text: string

  Attribute = object
    tag, value: Slice[int] ## The name and the value as written.

  Packet = object ## A packet being read.
    xml: string
    pos: int
    limits: PdfLimits
    spaces: Table[string, Space] ## What each prefix stands for here.
    rebound: seq[tuple[prefix: string, before: Space]]
      ## What to restore in `spaces` when the open elements end.
    open: seq[Element]
    hasRoot, hasRdf: bool
    seen: set[Property]
    property: Property ## The one being read.
    isDefault: bool ## Its text is the one marked `x-default`.
    texts: array[Property, string]
    authors: seq[string]
    faults: set[XmpFault]

const
  Utf8Mark = "\xef\xbb\xbf"
  BeMark = "\xfe\xff"
  LeMark = "\xff\xfe"
  Replacement = "\u{FFFD}"
  Blank = {' ', '\t', '\r', '\n'}
  NameEnd = Blank + {'<', '>', '/', '=', '"', '\'', '&'}
  ValueRoles = {rlProperty, rlEntry, rlValue}
  Properties = [
    (spDc, "title", ppTitle),
    (spDc, "creator", ppAuthors),
    (spDc, "description", ppSubject),
    (spPdf, "Keywords", ppKeywords),
    (spXmp, "CreatorTool", ppCreatorTool),
    (spPdf, "Producer", ppProducer),
    (spXmp, "CreateDate", ppCreated),
    (spXmp, "ModifyDate", ppModified),
    (spPdfa, "part", ppPdfaPart),
    (spPdfa, "conformance", ppPdfaLevel),
    (spPdfua, "part", ppPdfuaPart),
    (spPdfx, "GTS_PDFXVersion", ppPdfxVersion),
    (spPdfxOld, "GTS_PDFXVersion", ppPdfxOldVersion),
  ]

# From bytes to UTF-8

func isUtf32(packet: string): bool =
  ## Tells by the mark, or by the three zeros beside a first character of ASCII.
  packet.startsWith("\0\0\xfe\xff") or packet.startsWith("\xff\xfe\0\0") or (
    packet.len >= 4 and (
      (packet.startsWith("\0\0\0") and packet[3] != '\0') or
      (packet[0] != '\0' and packet.continuesWith("\0\0\0", 1))
    )
  )

func marked(packet: string): string =
  ## Returns the packet with the mark of its encoding. A packet begins with a character
  ## of ASCII, so in UTF-16 one of its first two bytes is zero.
  if packet.startsWith(Utf8Mark) or packet.startsWith(BeMark) or
      packet.startsWith(LeMark):
    result = packet
  elif packet.len >= 2 and packet[0] == '\0' and packet[1] != '\0':
    result = BeMark & packet
  elif packet.len >= 2 and packet[0] != '\0' and packet[1] == '\0':
    result = LeMark & packet
  else:
    result = Utf8Mark & packet

func replaceEscapes(bytes: var string): bool =
  ## Puts U+FFFD for each U+001B of marked bytes, and tells whether there was one. It is
  ## no character of XML, and `decodeTextString` would leave out what stands between two.
  result = false
  if bytes.startsWith(Utf8Mark):
    result = '\e' in bytes
    if result:
      bytes = bytes.replace("\e", Replacement)
  else:
    let high = int(bytes.startsWith(LeMark))
    for i in countup(2, bytes.len - 2, 2):
      if bytes[i + high] == '\0' and bytes[i + 1 - high] == '\e':
        bytes[i + high] = '\xff'
        bytes[i + 1 - high] = '\xfd'
        result = true

func decode(packet: string, faults: var set[XmpFault]): string =
  ## Returns the packet in valid UTF-8 without U+0000. Zeros behind it are padding.
  var bytes = marked(packet)
  let hasEscapes = replaceEscapes(bytes)
  var decoded = decodeTextString(bytes)
  if hasEscapes or decoded.repaired:
    faults.incl xfBytes
  result = move(decoded.text)
  var size = result.len
  while size > 0 and result[size - 1] == '\0':
    dec size
  result.setLen(size)
  if '\0' in result:
    faults.incl xfBytes
    result = result.replace("\0", Replacement)

# Text and references

proc damage(x: Packet, message: string): ref PdfSyntaxError =
  syntaxError(x.pos, message)

proc addNumber(x: var Packet, text: var string, digits: string) =
  ## Adds the character that `#228` or `#x1F600` stands for. U+001B becomes U+FFFD
  ## and is told as `xfBytes`, like the same character as a byte.
  var code = 0
  let isHex = digits.startsWith("#x")
  let first = if isHex: 2 else: 1
  let base = if isHex: 16 else: 10
  var isNumber = true
  for i in first ..< digits.len:
    let c = digits[i]
    if c in Digits or (isHex and c in HexDigits):
      let digit =
        if c in Digits:
          ord(c) - ord('0')
        else:
          ord(c.toLowerAscii) - ord('a') + 10
      # Stays above the last character once it is, so that no number overflows.
      code = min(code * base + digit, 0x110000)
    else:
      isNumber = false
  # Without a digit it is 0, which is no character either.
  if isNumber and code in 1 .. 0x10ffff and code notin 0xd800 .. 0xdfff:
    if code == ord('\e'):
      # No character of XML. A byte is already replaced; the number must be too.
      x.faults.incl xfBytes
      text.add Replacement
    else:
      text.add Rune(code)
  else:
    x.faults.incl xfNumber
    text.add Replacement

proc addReference(x: var Packet, text: var string, part: Slice[int]): int =
  ## Adds what the reference at the start of `part` stands for. Returns where it ends.
  result = part.a + 1
  while result <= part.b and x.xml[result] != ';' and x.xml[result] notin NameEnd:
    inc result
  if result > part.b or x.xml[result] != ';' or result == part.a + 1:
    # An & that somebody forgot to escape, as in "Q&A".
    x.faults.incl xfDamaged
    text.add '&'
    result = part.a + 1
  else:
    let name = x.xml.substr(part.a + 1, result - 1)
    inc result
    case name
    of "amp":
      text.add '&'
    of "lt":
      text.add '<'
    of "gt":
      text.add '>'
    of "quot":
      text.add '"'
    of "apos":
      text.add '\''
    elif name[0] == '#':
      x.addNumber(text, name)
    else:
      x.faults.incl xfEntity

proc addText(
    x: var Packet,
    text: var string,
    part: Slice[int],
    hasReferences = true,
    inAttribute = false,
) =
  ## Adds a part of the packet to a text. As XML has it, a line ends in LF however it is
  ## written, and an attribute has a space for each line end and tab.
  var pos = part.a
  while pos <= part.b:
    let c = x.xml[pos]
    if c == '&' and hasReferences:
      pos = x.addReference(text, pos .. part.b)
    else:
      inc pos
      if c == '\r' and pos <= part.b and x.xml[pos] == '\n':
        inc pos
      if c in {'\r', '\n', '\t'} and inAttribute:
        text.add ' '
      elif c == '\r':
        text.add '\n'
      else:
        text.add c
    if text.len > x.limits.maxStringBytes:
      raise limitError("maxStringBytes")

proc valueOf(x: var Packet, attribute: Attribute): string =
  result = ""
  x.addText(result, attribute.value, inAttribute = true)

# Names

proc bindPrefix(x: var Packet, attribute: Attribute) =
  ## Notes the namespace that an `xmlns` attribute gives a prefix, if it is one.
  let name = x.xml.substr(attribute.tag.a, attribute.tag.b)
  if name == "xmlns" or name.startsWith("xmlns:"):
    let prefix = name.substr("xmlns:".len)
    let address = x.valueOf(attribute)
    var space = spOther
    for known in Space:
      if $known == address:
        space = known
    let before = x.spaces.getOrDefault(prefix)
    if space != before:
      x.rebound.add (prefix, before)
      x.spaces[prefix] = space

proc resolve(x: Packet, tag: Slice[int], isAttribute = false): Name =
  let colon = x.xml.find(':', tag.a, tag.b)
  if colon >= 0:
    let space = x.spaces.getOrDefault(x.xml.substr(tag.a, colon - 1))
    result = Name(space: space, local: x.xml.substr(colon + 1, tag.b))
  else:
    # The namespace without a prefix is for elements alone.
    let space =
      if isAttribute:
        spOther
      else:
        x.spaces.getOrDefault("")
    result = Name(space: space, local: x.xml.substr(tag.a, tag.b))

func isRdf(name: Name, locals: varargs[string]): bool =
  name.space == spRdf and name.local in locals

func propertyOf(name: Name): Property =
  result = ppNone
  for (space, local, property) in Properties:
    if name.space == space and name.local == local:
      result = property

# Values

proc start(x: var Packet, property: Property): bool =
  ## Makes this the property being read. False when the packet gave it before.
  result = property notin x.seen
  if result:
    x.seen.incl property
    x.property = property
  else:
    x.faults.incl xfRepeated

proc deliver(x: var Packet, text: sink string, isDefault = false) =
  ## Takes a text for the property being read: every author, and of any other property
  ## the first text or the one marked `x-default`. An empty one says nothing.
  if text.len > 0:
    if x.property == ppAuthors:
      x.authors.add text
    elif x.texts[x.property].len == 0 or (isDefault and not x.isDefault):
      x.texts[x.property] = text
      x.isDefault = isDefault

func holder(x: Packet, index: int): int =
  ## Finds the property or entry that a value belongs to, which stands in the element
  ## at `index` of the open ones or is that element.
  result = index
  while x.open[result].role == rlQualified:
    dec result

proc setValue(x: var Packet, index: int, text: sink string, isDefault: bool) =
  ## Gives the element at `index` the text of an `rdf:value`, with the language that the
  ## text stood in. The first one counts.
  let holder = x.holder(index)
  if not x.open[holder].hasValue:
    x.open[holder].hasElements = true
    x.open[holder].hasValue = true
    x.open[holder].isDefault = isDefault
    x.open[holder].text = text

proc readLanguage(x: var Packet, attribute: Attribute) =
  ## Takes the language of the innermost open element, if the attribute is `xml:lang`.
  let name = x.resolve(attribute.tag, isAttribute = true)
  if name.space == spXml and name.local == "lang":
    x.open[^1].isDefault = cmpIgnoreCase(x.valueOf(attribute), "x-default") == 0

proc readAttributes(x: var Packet, attribute: Attribute) =
  ## Takes what an attribute of the innermost open element says: a property of the
  ## file or a value. Its language is known by now.
  let role = x.open[^1].role
  if role in ValueRoles + {rlDescription, rlQualified}:
    let name = x.resolve(attribute.tag, isAttribute = true)
    if role == rlDescription:
      let property = propertyOf(name)
      if property != ppNone and x.start(property):
        x.deliver(x.valueOf(attribute))
    elif name.isRdf("value", "resource"):
      x.setValue(x.open.high, x.valueOf(attribute), x.open[^1].isDefault)

# Elements

proc roleOf(x: var Packet, name: Name): Role =
  ## Tells what an element is that starts in the innermost open one.
  let parent =
    if x.open.len > 0:
      x.open[^1].role
    else:
      rlOutside
  result = rlUnread
  case parent
  of rlOutside:
    result = if name.isRdf("RDF"): rlRdf else: rlOutside
  of rlRdf:
    if name.isRdf("Description"):
      result = rlDescription
  of rlDescription:
    let property = propertyOf(name)
    if property != ppNone and x.start(property):
      result = rlProperty
  of rlProperty, rlValue, rlEntry:
    if name.isRdf("value"):
      result = rlValue
    elif name.isRdf("Description"):
      result = rlQualified
    elif name.isRdf("Alt", "Bag", "Seq") and parent != rlEntry:
      result = rlList
  of rlList:
    if name.isRdf("li"):
      result = rlEntry
  of rlQualified:
    if name.isRdf("value"):
      result = rlValue
  of rlUnread:
    discard

proc enter(x: var Packet, tag: Slice[int], rebound: int) =
  ## Opens an element, whose own prefixes are bound.
  if x.open.len >= x.limits.maxDepth:
    raise limitError("maxDepth")
  let role = x.roleOf(x.resolve(tag))
  var isDefault = false
  if x.open.len > 0:
    if not x.open[^1].hasElements:
      # What was read as its text is the blanks before its first element.
      x.open[^1].hasElements = true
      x.open[^1].text = ""
    if role == rlList:
      x.open[^1].hasValue = true
    # The language around it holds until an `xml:lang` of its own.
    isDefault = x.open[^1].isDefault
  x.hasRoot = true
  x.hasRdf = x.hasRdf or role == rlRdf
  x.open.add Element(tag: tag, role: role, rebound: rebound, isDefault: isDefault)

proc leave(x: var Packet) =
  ## Closes the innermost open element and takes its value.
  var element = x.open.pop
  if element.role in ValueRoles:
    if element.hasElements and not element.hasValue:
      x.faults.incl xfValue
    if element.role == rlValue:
      x.setValue(x.open.high, move(element.text), element.isDefault)
    else:
      x.deliver(move(element.text), element.isDefault)
  while x.rebound.len > element.rebound:
    let (prefix, before) = x.rebound.pop
    x.spaces[prefix] = before

# Markup

proc skipBlanks(x: var Packet) =
  x.pos += x.xml.skipWhile(Blank, x.pos)

proc readName(x: var Packet): Slice[int] =
  ## Returns an empty slice where no name stands.
  let size = x.xml.skipUntil(NameEnd, x.pos)
  result = x.pos ..< x.pos + size
  x.pos += size

proc skipPast(x: var Packet, ending: string) =
  let found = x.xml.find(ending, x.pos)
  if found < 0:
    raise x.damage("expected " & ending)
  x.pos = found + ending.len

proc nextAttribute(x: var Packet, attribute: var Attribute): bool =
  ## Reads the next attribute of a tag. Stays at anything else, such as the tag's end.
  result = false
  x.skipBlanks
  let start = x.pos
  let tag = x.readName
  x.skipBlanks
  if tag.len > 0 and x.xml.continuesWith("=", x.pos):
    inc x.pos
    x.skipBlanks
    if x.pos < x.xml.len and x.xml[x.pos] in {'"', '\''}:
      let first = x.pos + 1
      let last = x.xml.find({x.xml[x.pos], '<'}, first)
      if last >= 0 and x.xml[last] != '<':
        attribute = Attribute(tag: tag, value: first ..< last)
        x.pos = last + 1
        result = true
  if not result:
    x.pos = start

proc readStart(x: var Packet) =
  ## Reads the tag that starts an element. Of a damaged one the attributes before the
  ## damage count.
  if x.open.len == 0 and x.hasRoot:
    raise x.damage("a second root")
  inc x.pos
  let tag = x.readName
  if tag.len == 0:
    raise x.damage("expected a name")
  # A prefix may be bound behind the attributes that use it.
  let attributes = x.pos
  let rebound = x.rebound.len
  var attribute = Attribute()
  while x.nextAttribute(attribute):
    x.bindPrefix(attribute)
  x.enter(tag, rebound)
  # The language first: a value among the attributes is in it, wherever `xml:lang` stands.
  x.pos = attributes
  while x.nextAttribute(attribute):
    x.readLanguage(attribute)
  x.pos = attributes
  while x.nextAttribute(attribute):
    x.readAttributes(attribute)
  if x.xml.continuesWith("/>", x.pos):
    x.pos += 2
    x.leave
  elif x.xml.continuesWith(">", x.pos):
    inc x.pos
  else:
    raise x.damage("expected an attribute or >")

proc readEnd(x: var Packet) =
  x.pos += "</".len
  let tag = x.readName
  x.skipBlanks
  if x.open.len == 0 or not x.xml.continuesWith(">", x.pos):
    raise x.damage("unexpected end tag")
  let started = x.open[^1].tag
  if x.xml.toOpenArray(tag.a, tag.b) != x.xml.toOpenArray(started.a, started.b):
    raise x.damage("the end tag of another element")
  inc x.pos
  x.leave

proc skipDoctype(x: var Packet) =
  ## Passes over a document type. The entities that it defines are never used.
  var inSubset = false
  var isOpen = true
  while isOpen:
    x.pos += x.xml.skipUntil({'"', '\'', '[', ']', '<', '>'}, x.pos)
    if x.pos >= x.xml.len:
      raise x.damage("expected the end of the document type")
    if x.xml.continuesWith("<!--", x.pos):
      x.pos += "<!--".len
      x.skipPast("-->")
    elif x.xml.continuesWith("<?", x.pos):
      x.skipPast("?>")
    else:
      let c = x.xml[x.pos]
      inc x.pos
      case c
      of '"', '\'':
        x.skipPast($c)
      of '[':
        inSubset = true
      of ']':
        inSubset = false
      of '>':
        isOpen = inSubset
      else:
        discard

proc takeText(x: var Packet, part: Slice[int], isRaw = false) =
  ## Takes the text between two tags. Raw text has no references.
  if x.open.len == 0:
    if x.xml.skipWhile(Blank, part.a) < part.len:
      x.faults.incl xfDamaged
  elif x.open[^1].role in ValueRoles and not x.open[^1].hasElements:
    # Moved out and back, as the text belongs to the packet that is changed.
    var text = move(x.open[^1].text)
    x.addText(text, part, hasReferences = not isRaw)
    x.open[^1].text = move(text)

proc readMarkup(x: var Packet) =
  ## Reads what starts with the < at the current place.
  const CData = "<![CDATA["
  if x.xml.continuesWith("</", x.pos):
    x.readEnd
  elif x.xml.continuesWith("<?", x.pos):
    x.skipPast("?>")
  elif x.xml.continuesWith("<!--", x.pos):
    x.pos += "<!--".len
    x.skipPast("-->")
  elif x.xml.continuesWith(CData, x.pos):
    let first = x.pos + CData.len
    x.skipPast("]]>")
    x.takeText(first ..< x.pos - "]]>".len, isRaw = true)
  elif x.xml.continuesWith("<!DOCTYPE", x.pos) and x.open.len == 0:
    x.pos += "<!DOCTYPE".len
    x.skipDoctype
  else:
    x.readStart

proc read(x: var Packet) =
  ## Reads to the end or to the first damage that hides what follows.
  try:
    while x.pos < x.xml.len:
      let markup = x.xml.find('<', x.pos)
      let finish = if markup < 0: x.xml.len else: markup
      x.takeText(x.pos ..< finish)
      x.pos = finish
      if markup >= 0:
        x.readMarkup
    if x.open.len > 0:
      raise x.damage("expected an end tag")
  except PdfSyntaxError:
    x.faults.incl xfDamaged

proc takeDate(x: var Packet, property: Property): XmpDate =
  result = XmpDate(text: move(x.texts[property]))
  if result.text.len > 0:
    try:
      result.date = some(parsePdfDate(result.text))
    except PdfSyntaxError:
      x.faults.incl xfDate

proc parseXmp*(packet: string, limits = PdfLimits()): XmpFields =
  ## Returns the fields of a packet in UTF-8 or UTF-16, with or without a mark. What is
  ## wrong with it is told in `faults` and raises no error: the fields that could be
  ## read stand, and so do those before damage that hides the rest. A packet of blanks,
  ## or none, has no fields and no fault.
  ##
  ## A property is known by the address of its namespace, whatever its prefix. Of a text
  ## in several languages, `x-default` counts, else the first. The language of a text is
  ## the nearest `xml:lang` around it, down to its `rdf:value`. Where a packet has a list
  ## for a single text, its first entry counts. Empty entries count as absent.
  ##
  ## A date is read as `parsePdfDate` does. One that is none is given as its text alone.
  ## The entities that a packet defines are never used. Bytes and numbers that stand for
  ## no character become U+FFFD. So does U+001B, as a byte or by its number: it is no
  ## character of XML, and that is told as `xfBytes`.
  ##
  ## Raises `PdfLimitError` for elements nested deeper than `maxDepth` and for a text
  ## longer than `maxStringBytes`.
  if packet.isUtf32:
    result = XmpFields(faults: {xfUtf32})
  else:
    var x = Packet(limits: limits, spaces: {"xml": spXml}.toTable)
    x.xml = decode(packet, x.faults)
    x.read
    if not x.hasRdf and (x.hasRoot or x.faults != {}):
      x.faults.incl xfNotXmp
    if x.texts[ppPdfxVersion].len == 0:
      x.texts[ppPdfxVersion] = move(x.texts[ppPdfxOldVersion])
    result = XmpFields(
      title: move(x.texts[ppTitle]),
      authors: move(x.authors),
      subject: move(x.texts[ppSubject]),
      keywords: move(x.texts[ppKeywords]),
      creatorTool: move(x.texts[ppCreatorTool]),
      producer: move(x.texts[ppProducer]),
      created: x.takeDate(ppCreated),
      modified: x.takeDate(ppModified),
      pdfaPart: move(x.texts[ppPdfaPart]),
      pdfaLevel: move(x.texts[ppPdfaLevel]),
      pdfuaPart: move(x.texts[ppPdfuaPart]),
      pdfxVersion: move(x.texts[ppPdfxVersion]),
    )
    result.faults = x.faults
