## Runs alone: it compares the times that small and large packets take.
##
## Before the module existed, importing it failed. Each guard was removed alone, and the
## block named beside it failed.
##
## - UTF-32 is refused; UTF-16 without a mark; U+001B and U+0000: encodings, badCharacters
## - U+001B by its number, in each field and form: escapeByNumber
## - zeros behind a packet are padding: padding
## - numbers of no character, long numbers, a bare &: references
## - entities of the packet are left out, and its document type is passed over: entities
## - unread properties hold none of the file's: otherProperties
## - a prefix holds until its element ends, and an attribute without one has none:
##   prefixes
## - the first of a property counts, with a fault: repeated
## - `x-default` before the first, only the first `x-default`, no empty entries: languages,
##   lists
## - an element starts in the language around it, an `xml:lang` is read before the other
##   attributes of its tag, and an `rdf:value` hands its language on with its text:
##   languagePlaces
## - a value of an unknown form, the first `rdf:value`: valueForms, unknownValues
## - each check of the tags, a second root, text outside the root, `<` in an attribute, the
##   attributes before a damaged one: damaged, cutAnywhere
## - other content than XMP: otherContent
## - a date that is none: dates
## - both limits: limits
## - prefixes are found in a table, and an element copies no language: large
##
## Seen to fail, for how work grows, with a count through the whole packet at every 1024th element: large.
## Seen to fail with U+001B kept and no fault, before the number was replaced: escapeByNumber.

import std/[assertions, options, strutils, times, unicode]
import nimPDFio/[limits, objects, textstring]
import nimPDFio/doc/xmp

const
  Rdf = "xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\""
  Dc = "xmlns:dc=\"http://purl.org/dc/elements/1.1/\""
  Pdf = "xmlns:pdf=\"http://ns.adobe.com/pdf/1.3/\""
  Xmp = "xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\""
  Pdfa = "xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\""
  Pdfua = "xmlns:pdfuaid=\"http://www.aiim.org/pdfua/ns/id/\""
  Pdfx = "xmlns:pdfxid=\"http://www.npes.org/pdfx/ns/id/\""
  PdfxOld = "xmlns:pdfx=\"http://ns.adobe.com/pdfx/1.3/\""
  Spaces = [Rdf, Dc, Pdf, Xmp, Pdfa, Pdfua, Pdfx, PdfxOld].join(" ")
  Begin = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
  Finish = "\n<?xpacket end=\"w\"?>"

func rdf(content: string): string =
  "<rdf:RDF " & Spaces & ">" & content & "</rdf:RDF>"

func elements(content: string): string =
  rdf("<rdf:Description rdf:about=\"\">" & content & "</rdf:Description>")

func attributes(content: string): string =
  rdf("<rdf:Description rdf:about=\"\" " & content & "/>")

func wrapped(content: string): string =
  Begin & "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">" & content & "</x:xmpmeta>" & Finish

func utf16(text: string, little: bool): string =
  ## Without a mark.
  result = ""
  for rune in text.runes:
    let code = int(rune)
    let units =
      if code < 0x10000:
        @[code]
      else:
        @[0xd7c0 + code shr 10, 0xdc00 + (code and 1023)]
    for unit in units:
      let (high, low) = (char(unit shr 8), char(unit and 255))
      if little:
        result.add low & high
      else:
        result.add high & low

proc check(packet: string, expected: XmpFields) =
  let fields = parseXmp(packet)
  doAssert fields == expected,
    $fields & "\ninstead of\n" & $expected & "\nin " & packet.substr(0, 2000)

proc titleOf(value: string, faults: set[XmpFault] = {}): string =
  ## The title that a packet with this content of dc:title gives, with these faults.
  let fields = parseXmp(elements("<dc:title>" & value & "</dc:title>"))
  doAssert fields.faults == faults, value & ": " & $fields.faults
  result = fields.title

proc limitOf(packet: string, limits: PdfLimits): string =
  ## The limit that reading the packet exceeds, or "".
  result = ""
  try:
    discard parseXmp(packet, limits)
  except PdfLimitError as error:
    result = error.limit

func date(text: string): XmpDate =
  XmpDate(date: some(parsePdfDate(text)), text: text)

const
  FullElements =
    "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">Plan é😀</rdf:li></rdf:Alt></dc:title>" &
    "<dc:creator><rdf:Seq><rdf:li>Zoe</rdf:li><rdf:li>Adam</rdf:li></rdf:Seq></dc:creator>" &
    "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">Roads</rdf:li></rdf:Alt>" &
    "</dc:description><pdf:Keywords>a, b</pdf:Keywords><pdf:Producer>Maker</pdf:Producer>" &
    "<xmp:CreatorTool>Tool</xmp:CreatorTool>" &
    "<xmp:CreateDate>2024-03-15T12:30:45+01:00</xmp:CreateDate>" &
    "<xmp:ModifyDate>2024-03</xmp:ModifyDate><pdfaid:part>2</pdfaid:part>" &
    "<pdfaid:conformance>B</pdfaid:conformance><pdfuaid:part>1</pdfuaid:part>" &
    "<pdfxid:GTS_PDFXVersion>PDF/X-4</pdfxid:GTS_PDFXVersion>"
  Full = XmpFields(
    title: "Plan é😀",
    authors: @["Zoe", "Adam"],
    subject: "Roads",
    keywords: "a, b",
    creatorTool: "Tool",
    producer: "Maker",
    created: date("2024-03-15T12:30:45+01:00"),
    modified: date("2024-03"),
    pdfaPart: "2",
    pdfaLevel: "B",
    pdfuaPart: "1",
    pdfxVersion: "PDF/X-4",
  )

block everyField:
  check(wrapped(elements(FullElements)), Full)
  doAssert Full.created.date.get.offsetMinutes == some(60)

block wrappers:
  # Without xpacket, without x:xmpmeta, and with an XML declaration.
  let plain = elements(FullElements)
  check(plain, Full)
  check(Begin & plain & Finish, Full)
  check("<?xml version=\"1.0\"?>\n<!-- made up -->\n" & plain, Full)

block padding:
  let packet = wrapped(elements(FullElements))
  check(packet & repeat(' ', 1 shl 20) & "\n", Full)
  check(packet & repeat('\0', 100), Full)
  check(repeat(" \n", 100) & packet, Full)

block encodings:
  let packet = wrapped(elements(FullElements))
  check("\xef\xbb\xbf" & packet, Full)
  check("\xfe\xff" & packet.utf16(little = false), Full)
  check("\xff\xfe" & packet.utf16(little = true), Full)
  check(packet.utf16(little = false), Full)
  check(packet.utf16(little = true), Full)
  # The second character is not ASCII, or U+041B, whose low byte is that of U+001B.
  for little in [false, true]:
    check(("<Л/>" & "\n").utf16(little), XmpFields(faults: {xfNotXmp}))
  for (before, after) in [("", "\0\0\0"), ("\0\0\0", "")]:
    var wide = ""
    for c in elements("<pdf:Producer>Maker</pdf:Producer>"):
      wide.add before & c & after
    check(wide, XmpFields(faults: {xfUtf32}))
  check("\0\0\xfe\xff\0\0\0<", XmpFields(faults: {xfUtf32}))
  check("\xff\xfe\0\0<\0\0\0", XmpFields(faults: {xfUtf32}))

block badCharacters:
  # What came before stands, and so does what comes behind.
  for (bytes, text) in [
    ("Caf\xe9!", "Caf\u{FFFD}!"),
    ("\xc0\xaf", "\u{FFFD}\u{FFFD}"),
    ("\xed\xa0\x80", "\u{FFFD}\u{FFFD}\u{FFFD}"),
    ("A\eB\eC", "A\u{FFFD}B\u{FFFD}C"),
    ("A\0B", "A\u{FFFD}B"),
  ]:
    check(
      elements(
        "<pdf:Producer>Maker</pdf:Producer><dc:title>" & bytes &
          "</dc:title><pdf:Keywords>k</pdf:Keywords>"
      ),
      XmpFields(producer: "Maker", title: text, keywords: "k", faults: {xfBytes}),
    )
  for little in [false, true]:
    let packet = elements("<dc:title>A\eB\eC</dc:title>").utf16(little)
    check(packet, XmpFields(title: "A\u{FFFD}B\u{FFFD}C", faults: {xfBytes}))
  # Half of a pair, and half of a unit behind the packet.
  let halves = elements("<dc:title>A~B</dc:title>").utf16(little = false)
  check(
    halves.replace("\0~", "\xd8\x3d"), XmpFields(title: "A\u{FFFD}B", faults: {xfBytes})
  )
  check(halves & "\n", XmpFields(title: "A~B", faults: {xfBytes, xfDamaged}))

proc escapedFields(tag: string): XmpFields =
  ## What one field holds when its text is U+001B written as a number.
  const Gone = "\u{FFFD}"
  result = XmpFields(faults: {xfBytes})
  case tag
  of "dc:title":
    result.title = Gone
  of "dc:creator":
    result.authors = @[Gone]
  of "dc:description":
    result.subject = Gone
  of "pdf:Keywords":
    result.keywords = Gone
  of "xmp:CreatorTool":
    result.creatorTool = Gone
  of "pdf:Producer":
    result.producer = Gone
  of "xmp:CreateDate":
    result.created = XmpDate(text: Gone)
    result.faults.incl xfDate
  of "xmp:ModifyDate":
    result.modified = XmpDate(text: Gone)
    result.faults.incl xfDate
  of "pdfaid:part":
    result.pdfaPart = Gone
  of "pdfaid:conformance":
    result.pdfaLevel = Gone
  of "pdfuaid:part":
    result.pdfuaPart = Gone
  of "pdfxid:GTS_PDFXVersion", "pdfx:GTS_PDFXVersion":
    result.pdfxVersion = Gone
  else:
    doAssert false, tag

proc escapePacket(tag, form, number: string): string =
  if form == "attr":
    result = attributes(tag & "='" & number & "'")
  elif form == "elem":
    result = elements("<" & tag & ">" & number & "</" & tag & ">")
  else:
    result = elements(
      "<" & tag & "><rdf:" & form & "><rdf:li>" & number & "</rdf:li></rdf:" & form &
        "></" & tag & ">"
    )

block escapeByNumber:
  # U+001B by its number becomes U+FFFD and is told as xfBytes, like the byte in
  # badCharacters. Seen to fail with the number kept as "\e" and no fault.
  for number in ["&#27;", "&#x1B;", "&#x1b;", "&#0027;"]:
    check(
      elements("<dc:title>A" & number & "B</dc:title>"),
      XmpFields(title: "A\u{FFFD}B", faults: {xfBytes}),
    )
  let creator = elements("<xmp:CreatorTool>&#27;</xmp:CreatorTool>")
  let fromNumber = XmpFields(creatorTool: "\u{FFFD}", faults: {xfBytes})
  check("\xef\xbb\xbf" & creator, fromNumber)
  for little in [false, true]:
    check(creator.utf16(little), fromNumber)
  for tag in [
    "dc:title", "dc:creator", "dc:description", "pdf:Keywords", "xmp:CreatorTool",
    "pdf:Producer", "xmp:CreateDate", "xmp:ModifyDate", "pdfaid:part",
    "pdfaid:conformance", "pdfuaid:part", "pdfxid:GTS_PDFXVersion",
    "pdfx:GTS_PDFXVersion",
  ]:
    for form in ["attr", "elem", "Seq", "Alt", "Bag"]:
      for number in ["&#27;", "&#x1B;", "&#x1b;", "&#0027;"]:
        check(escapePacket(tag, form, number), escapedFields(tag))
  check(
    elements("<dc:title><rdf:value>&#27;</rdf:value></dc:title>"),
    XmpFields(title: "\u{FFFD}", faults: {xfBytes}),
  )
  check(
    elements("<pdf:Producer rdf:value='&#x1B;'/>"),
    XmpFields(producer: "\u{FFFD}", faults: {xfBytes}),
  )
  # Other numbers XML forbids stay as they were. U+0001 and U+FFFF are kept;
  # zero and a surrogate become U+FFFD and are told as xfNumber.
  doAssert titleOf("&#1;") == "\u{1}"
  doAssert titleOf("&#xFFFF;") == "\u{FFFF}"
  doAssert titleOf("&#0;", {xfNumber}) == "\u{FFFD}"
  doAssert titleOf("&#xD800;", {xfNumber}) == "\u{FFFD}"

block propertyForms:
  # As an attribute, with a value of its own, and with other prefixes.
  let expected = XmpFields(producer: "Maker", pdfaPart: "2", pdfaLevel: "B")
  check(
    attributes("pdf:Producer=\"Maker\" pdfaid:part='2' pdfaid:conformance = \"B\""),
    expected,
  )
  check(
    elements(
      "<pdf:Producer rdf:parseType=\"Resource\"><rdf:value>Maker</rdf:value>" &
        "<dc:title>no</dc:title></pdf:Producer>" &
        "<pdfaid:part><rdf:Description><dc:title>no</dc:title><rdf:value>2</rdf:value>" &
        "</rdf:Description></pdfaid:part><pdfaid:conformance rdf:value=\"B\"/>"
    ),
    expected,
  )
  check(
    "<r:RDF xmlns:r='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><r:Description " &
      "p:Producer='Maker' xmlns:p='http://ns.adobe.com/pdf/1.3/'>" &
      "<part xmlns='http://www.aiim.org/pdfa/ns/id/'>2</part>" &
      "<dc:conformance xmlns:dc='http://www.aiim.org/pdfa/ns/id/'>B</dc:conformance>" &
      "</r:Description></r:RDF>",
    expected,
  )
  # An address may be written with references.
  check(
    attributes("p:Producer='Maker' xmlns:p='http://ns.adobe.com/pdf/1&#46;3/'"),
    XmpFields(producer: "Maker"),
  )

block prefixes:
  # Another address, no address, an attribute without a prefix, and a prefix whose element
  # has ended.
  let nothing = XmpFields()
  check(elements("<dc:title xmlns:dc=\"http://example.com/\">no</dc:title>"), nothing)
  check(elements("<other:title>no</other:title>"), nothing)
  check(attributes("xmlns=\"http://ns.adobe.com/pdf/1.3/\" Producer=\"no\""), nothing)
  check(
    elements(
      "<a:b xmlns:a=\"http://ns.adobe.com/pdf/1.3/\"/><a:Producer>no</a:Producer>"
    ),
    nothing,
  )
  check(
    elements(
      "<a:b xmlns:dc=\"http://example.com/\" xmlns:a=\"a\"/><dc:title>yes</dc:title>"
    ),
    XmpFields(title: "yes"),
  )

block otherProperties:
  check(
    elements(
      "<xmp:Rating>5</xmp:Rating><dc:subject><rdf:Bag><rdf:li>x</rdf:li></rdf:Bag>" &
        "</dc:subject><xmp:Part rdf:parseType=\"Resource\"><dc:title>no</dc:title>" &
        "<rdf:RDF><rdf:Description pdf:Producer=\"no\"/></rdf:RDF></xmp:Part>"
    ),
    XmpFields(),
  )
  check(rdf("<dc:title>no</dc:title>"), XmpFields())

block claims:
  check(
    attributes("pdfx:GTS_PDFXVersion=\"PDF/X-3:2002\""),
    XmpFields(pdfxVersion: "PDF/X-3:2002"),
  )
  check(
    attributes("pdfx:GTS_PDFXVersion=\"PDF/X-3\" pdfxid:GTS_PDFXVersion=\"PDF/X-4\""),
    XmpFields(pdfxVersion: "PDF/X-4"),
  )
  # Nothing is judged.
  check(attributes("pdfaid:part=\"nine\""), XmpFields(pdfaPart: "nine"))

block lists:
  for kind in ["Alt", "Bag", "Seq"]:
    let list =
      "<rdf:$1>\n <rdf:li> One</rdf:li>\n <rdf:li/><rdf:li>Two</rdf:li></rdf:$1>" % kind
    doAssert titleOf("\n" & list & "\n") == " One"
    check(
      elements("<dc:creator>" & list & "</dc:creator>"),
      XmpFields(authors: @[" One", "Two"]),
    )
    doAssert titleOf("<rdf:$1/>" % kind) == ""
  check(
    elements("<dc:creator>Zoe, Adam</dc:creator>"), XmpFields(authors: @["Zoe, Adam"])
  )
  check(attributes("dc:creator=\"Zoe\""), XmpFields(authors: @["Zoe"]))
  check(elements("<dc:creator></dc:creator><dc:title/>"), XmpFields())
  check(
    elements(
      "<dc:creator><rdf:Seq><rdf:li rdf:parseType=\"Resource\"><rdf:value>Zoe</rdf:value>" &
        "<xmp:Role>x</xmp:Role></rdf:li><rdf:li rdf:resource=\"urn:a\"/></rdf:Seq></dc:creator>"
    ),
    XmpFields(authors: @["Zoe", "urn:a"]),
  )

func alternatives(texts: varargs[(string, string)]): string =
  result = "<rdf:Alt>"
  for (language, text) in texts:
    result.add "<rdf:li xml:lang=\"" & language & "\">" & text & "</rdf:li>"
  result.add "</rdf:Alt>"

block languages:
  doAssert titleOf(alternatives(("de", "Karte"), ("x-default", "Map"))) == "Map"
  doAssert titleOf(alternatives(("x-default", "Map"), ("de", "Karte"))) == "Map"
  doAssert titleOf(alternatives(("de", "Karte"), ("X-Default", "Map"))) == "Map"
  doAssert titleOf(alternatives(("x-default", "A"), ("X-Default", "B"))) == "A"
  doAssert titleOf(alternatives(("de", "Karte"), ("fr", "Carte"))) == "Karte"
  doAssert titleOf(alternatives(("de", ""), ("fr", "Carte"))) == "Carte"
  doAssert titleOf(alternatives(("de", "Karte"), ("x-default", ""))) == "Karte"
  # What one property had marked says nothing about the next.
  let list = alternatives(("de", "a"), ("x-default", "b"))
  check(
    elements("<dc:title>$1</dc:title><dc:description>$1</dc:description>" % list),
    XmpFields(title: "b", subject: "b"),
  )

type
  Place = enum ## Where an `xml:lang` can stand for a text, from the outside in.
    plRoot = "the root"
    plRdf = "rdf:RDF"
    plDescription = "rdf:Description"
    plProperty = "the property"
    plList = "the list"
    plEntry = "the entry"
    plQualified = "the qualified rdf:Description"
    plValue = "rdf:value"

  Form = enum
    ## How an entry holds its text: $4, with what its tags say besides at $1 (the entry),
    ## $2 (the qualified description) and $3 (the value).
    fmText = "<rdf:li$1>$4</rdf:li>"
    fmValue = "<rdf:li$1><rdf:value$3>$4</rdf:value></rdf:li>"
    fmQualified =
      "<rdf:li$1><rdf:Description$2><rdf:value$3>$4</rdf:value></rdf:Description></rdf:li>"
    fmAttribute = "<rdf:li$1 rdf:value=\"$4\"/>"
    fmAttributeFirst = "<rdf:li rdf:value=\"$4\"$1/>"
    fmQualifiedAttribute = "<rdf:li$1><rdf:Description$2 rdf:value=\"$4\"/></rdf:li>"
    fmQualifiedAttributeFirst =
      "<rdf:li$1><rdf:Description rdf:value=\"$4\"$2/></rdf:li>"

  Languages = array[Place, string] ## The `xml:lang` attribute at each place, or "".

const
  Default = " xml:lang=\"x-default\""
  German = " xml:lang=\"de\""
  NoLanguage = " xml:lang=\"\""
  PlainDefault = " lang=\"x-default\""
  SpaceDefault = " xml:space=\"x-default\""

func places(form: Form): set[Place] =
  result = {plRoot .. plEntry}
  if "$2" in $form:
    result.incl plQualified
  if "$3" in $form:
    result.incl plValue

func entry(form: Form, text: string, at: Languages): string =
  $form % [at[plEntry], at[plQualified], at[plValue], text]

func titled(at: Languages, entries: string): string =
  ## A packet whose title is a list of these entries.
  "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"" & at[plRoot] & "><rdf:RDF " & Spaces &
    at[plRdf] & "><rdf:Description rdf:about=\"\"" & at[plDescription] & "><dc:title" &
    at[plProperty] & "><rdf:Alt" & at[plList] & ">" & entries &
    "</rdf:Alt></dc:title></rdf:Description></rdf:RDF></x:xmpmeta>"

block languagePlaces:
  # Every packet has a text that is not the default one first and the default one, Plan,
  # second: a reader that misses a language at any place gives Karte.
  var german, default: Languages
  german[plEntry] = German
  default[plEntry] = Default
  for form in Form:
    for place in places(form):
      # Marked at one place alone.
      var at: Languages
      at[place] = Default
      check(
        titled(at, entry(fmText, "Karte", german) & entry(form, "Plan", at)),
        XmpFields(title: "Plan"),
      )
      # An attribute that is no `xml:lang` marks no default: `lang` lacks the prefix, and
      # `xml:space` has the prefix but another name. Each half of the name check in
      # `readLanguage` fails one of these rows.
      for notLanguage in [PlainDefault, SpaceDefault]:
        at = default(Languages)
        at[place] = notLanguage
        check(
          titled(at, entry(fmText, "Karte", german) & entry(form, "Plan", at)),
          XmpFields(title: "Karte"),
        )
      for nearer in places(form):
        if nearer > place:
          for farther in [German, NoLanguage, Default]:
            # The nearer `x-default` counts, whatever stands farther out.
            at = default(Languages)
            at[place] = farther
            at[nearer] = Default
            check(
              titled(at, entry(fmText, "Karte", german) & entry(form, "Plan", at)),
              XmpFields(title: "Plan"),
            )
          for other in [German, NoLanguage]:
            # A nearer language ends an `x-default` farther out: the first text has none.
            at = default(Languages)
            at[place] = Default
            at[nearer] = other
            check(
              titled(at, entry(form, "Karte", at) & entry(fmText, "Plan", default)),
              XmpFields(title: "Plan"),
            )
  # A value around the list is one more place.
  doAssert titleOf(
    "<rdf:value xml:lang=\"x-default\"><rdf:Alt><rdf:li xml:lang=\"de\">Karte</rdf:li>" &
      "<rdf:li>Plan</rdf:li></rdf:Alt></rdf:value>"
  ) == "Plan"
  # The language around one entry says nothing about the next.
  doAssert titleOf(
    "<rdf:Alt><rdf:li xml:lang=\"de\">Karte</rdf:li><rdf:li xml:lang=\"x-default\"/>" &
      "<rdf:li>Plan</rdf:li></rdf:Alt>"
  ) == "Karte"

block repeated:
  check(
    elements(
      "<dc:title>A</dc:title><dc:title>B</dc:title><dc:creator>C</dc:creator>" &
        "<dc:creator>D</dc:creator>"
    ),
    XmpFields(title: "A", authors: @["C"], faults: {xfRepeated}),
  )
  check(
    rdf(
      "<rdf:Description pdf:Producer=\"A\"/><rdf:Description>" &
        "<pdf:Producer>B</pdf:Producer></rdf:Description>" &
        "<rdf:Description pdf:Producer=\"C\"/>"
    ),
    XmpFields(producer: "A", faults: {xfRepeated}),
  )

block valueForms:
  doAssert titleOf("A<!-- <no> -->B<?no no?><![CDATA[<C> &amp;]]>") == "AB<C> &amp;"
  doAssert titleOf("a  b\r\nc\rd\te ") == "a  b\nc\nd\te "
  check(attributes("dc:title=\" a  b\r\nc\td \""), XmpFields(title: " a  b c d "))
  doAssert titleOf("<rdf:value>A</rdf:value><rdf:value>B</rdf:value>") == "A"
  doAssert titleOf(
    "<rdf:value>" & alternatives(("de", "A"), ("x-default", "B")) & "</rdf:value>"
  ) == "B"

block unknownValues:
  for value in [
    "Map <b>one</b>", "<rdf:Description><xmp:A>x</xmp:A></rdf:Description>",
    "<rdf:value><b/></rdf:value>",
    "<rdf:Seq><rdf:li><rdf:Seq><rdf:li>x</rdf:li></rdf:Seq></rdf:li></rdf:Seq>",
  ]:
    doAssert titleOf(value, {xfValue}) == "", value

block references:
  doAssert titleOf("&lt;&gt;&amp;&quot;&apos;&#228;&#x1F600;&#x1f600;") ==
    "<>&\"'ä😀😀"
  doAssert titleOf("&amp;lt;") == "&lt;"
  check(attributes("dc:title=\"&#228;&quot;\""), XmpFields(title: "ä\""))
  for number in [
    "&#0;", "&#x0;", "&#xD83D;", "&#xDFFF;", "&#x110000;", "&#;", "&#x;", "&#-5;",
    "&#1F;", "&#99999999999999999999999999;", "&#x10000000000000041;",
  ]:
    doAssert titleOf("A" & number & "B", {xfNumber}) == "A\u{FFFD}B", number
  for text in ["Q&A", "Q& A;", "&", "&;", "&amp", "&&&"]:
    doAssert titleOf(text, {xfDamaged}) == text, text

block entities:
  var types = "<!DOCTYPE r [\n<!-- ]> --><!-- don't --><?p ]>'?><!ENTITY l0 \"]>ha\">\n"
  for i in 1 .. 9:
    types.add "<!ENTITY l$1 '$2'>\n" % [$i, repeat("&l" & $(i - 1) & ";", 10)]
  types.add "]>"
  let inElement = elements("<dc:title>A&l9;B</dc:title><pdf:Keywords>k</pdf:Keywords>")
  let inAttribute = attributes("dc:title=\"A&l9;B\" pdf:Keywords=\"k\"")
  for packet in [inElement, inAttribute]:
    check(types & packet, XmpFields(title: "AB", keywords: "k", faults: {xfEntity}))
    check(packet, XmpFields(title: "AB", keywords: "k", faults: {xfEntity}))
  # A document type alone takes nothing away.
  check(types & elements("<dc:title>A</dc:title>"), XmpFields(title: "A"))
  check(
    "<!DOCTYPE r SYSTEM 'a>b'>" & inElement.replace("&l9;"),
    parseXmp(inElement.replace("&l9;")),
  )

block dates:
  check(
    attributes("xmp:CreateDate=\"2024\" xmp:ModifyDate=\"D:20240315\""),
    XmpFields(created: date("2024"), modified: date("D:20240315")),
  )
  for text in ["2024-13-01", "yesterday", "2024-03-15T", " "]:
    check(
      attributes("xmp:CreateDate=\"" & text & "\" pdf:Producer=\"p\""),
      XmpFields(created: XmpDate(text: text), producer: "p", faults: {xfDate}),
    )
  check(attributes("xmp:CreateDate=\"\""), XmpFields())

block damaged:
  let expected = XmpFields(title: "A", faults: {xfDamaged})
  const Title = "<dc:title>A</dc:title>"
  for rest in [
    "<pdf:Producer>B", "<pdf:Producer>B</dc:title>", "<xmp:A><xmp:B></xmp:A>", "<",
    "< pdf:Producer>B</pdf:Producer>", "<xmp:A b/>", "<xmp:A b=c/>", "<xmp:A b=\"c/>",
    "<xmp:A b=\"<\"/>", "<xmp:A / >", "<></>", "<xmp:A b/></xmp:A>", "<!DOCTYPE a>",
    "<!-- ", "<![CDATA[ ", "<?a ", "<!ELEMENT a>", "</rdf:Description x>",
  ]:
    check(elements(Title & rest & "<pdf:Keywords>k</pdf:Keywords>"), expected)
  # A second root, and what stands outside the root.
  let whole = elements(Title)
  check(whole & attributes("pdf:Producer=\"B\""), expected)
  check(whole & "</a>", expected)
  check(whole & " B", expected)
  check("B " & whole, expected)
  check("<!DOCTYPE a [ " & whole, XmpFields(faults: {xfDamaged, xfNotXmp}))
  # The attributes before the damage stand.
  check(attributes("dc:title=\"A\" pdf:Producer=\"B").replace("/>"), expected)
  check(attributes("dc:title=\"A\" pdf:Producer=B pdf:Keywords=\"k\""), expected)

block cutAnywhere:
  # What a cut packet gives is what the whole one gives, or nothing.
  let packet = elements(
    FullElements.replace("é😀", "&#233;😀") &
      "<rdf:nothing a=\"b\"/><!-- c --><![CDATA[d]]>"
  )
  check(packet, Full)
  for size in 1 ..< packet.len:
    let cut = parseXmp(packet.substr(0, size - 1))
    doAssert xfDamaged in cut.faults, $size
    doAssert cut.authors == Full.authors[0 ..< cut.authors.len], $size
    for name, whole, part in fieldPairs(Full, cut):
      when whole is string:
        doAssert part in ["", whole], name & " cut at " & $size
      elif whole is XmpDate:
        doAssert part in [XmpDate(), whole], name & " cut at " & $size

block otherContent:
  for packet in ["", " \r\n\t", "\0\0\0\0", "\xef\xbb\xbf", "\xfe\xff", Begin & Finish]:
    check(packet, XmpFields())
  check(
    "<html xmlns=\"http://www.w3.org/1999/xhtml\"><title>no</title></html>",
    XmpFields(faults: {xfNotXmp}),
  )
  for packet in [
    "<!doctype html><html><title>no</title><br></html>", "no", "%PDF-1.7",
    "\x89PNG\r\n\x1a\n",
  ]:
    let fields = parseXmp(packet)
    doAssert xfNotXmp in fields.faults, packet
    doAssert fields == XmpFields(faults: fields.faults), packet
  # An RDF without anything in it is XMP.
  check(rdf(""), XmpFields())

block limits:
  func nested(depth: int): string =
    ## `rdf:RDF` and `rdf:Description` are two of the elements.
    elements(repeat("<xmp:A>", depth - 2) & repeat("</xmp:A>", depth - 2))

  doAssert limitOf(nested(64), PdfLimits()) == ""
  doAssert limitOf(nested(65), PdfLimits()) == "maxDepth"
  doAssert limitOf(nested(4), PdfLimits(maxDepth: 3)) == "maxDepth"
  doAssert limitOf(nested(3), PdfLimits(maxDepth: 3)) == ""
  doAssert limitOf(nested(100_000), PdfLimits()) == "maxDepth"
  let short = PdfLimits(maxStringBytes: 100)
  for (size, limit) in [(100, ""), (101, "maxStringBytes")]:
    let text = repeat('a', size)
    doAssert limitOf(elements("<dc:title>" & text & "</dc:title>"), short) == limit
    doAssert limitOf(attributes("dc:title=\"" & text & "\""), short) == limit
    # In pieces, and as numbers, which count as the bytes they give.
    let halves = repeat('a', size - 50) & "<!-- -->" & repeat('a', 50)
    doAssert limitOf(elements("<dc:title>" & halves & "</dc:title>"), short) == limit
    let numbers = repeat("&#97;", size)
    doAssert limitOf(elements("<dc:title>" & numbers & "</dc:title>"), short) == limit
  # What is passed over is not kept, so no limit holds it.
  doAssert limitOf(elements("<xmp:A>" & repeat('a', 200) & "</xmp:A>"), short) == ""

# Packets in the form in which some programs write them. All values are made up.

block acrobat:
  check(
    Begin &
      """<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 9.1-c001 79.675d0f7, 2023/06/11-19:21:16        ">
   <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/"
            xmlns:pdf="http://ns.adobe.com/pdf/1.3/">
         <xmp:ModifyDate>2024-05-06T07:08:09-05:00</xmp:ModifyDate>
         <xmp:CreateDate>2024-05-06T07:08:09-05:00</xmp:CreateDate>
         <xmp:MetadataDate>2024-05-06T07:08:10-05:00</xmp:MetadataDate>
         <xmp:CreatorTool>Example Writer 3</xmp:CreatorTool>
         <dc:format>application/pdf</dc:format>
         <dc:title>
            <rdf:Alt>
               <rdf:li xml:lang="x-default">Harbour &amp; Quay</rdf:li>
            </rdf:Alt>
         </dc:title>
         <dc:creator>
            <rdf:Seq>
               <rdf:li>N. Nobody</rdf:li>
            </rdf:Seq>
         </dc:creator>
         <dc:subject>
            <rdf:Bag>
               <rdf:li>harbour</rdf:li>
               <rdf:li>quay</rdf:li>
            </rdf:Bag>
         </dc:subject>
         <xmpMM:DocumentID>uuid:00000000-0000-0000-0000-000000000000</xmpMM:DocumentID>
         <pdf:Producer>Example Library 24</pdf:Producer>
         <pdf:Keywords>harbour; quay</pdf:Keywords>
      </rdf:Description>
   </rdf:RDF>
</x:xmpmeta>""" &
      repeat(repeat(' ', 100) & "\n", 20) & "<?xpacket end=\"w\"?>",
    XmpFields(
      title: "Harbour & Quay",
      authors: @["N. Nobody"],
      keywords: "harbour; quay",
      creatorTool: "Example Writer 3",
      producer: "Example Library 24",
      created: date("2024-05-06T07:08:09-05:00"),
      modified: date("2024-05-06T07:08:09-05:00"),
    ),
  )

block libreOffice:
  check(
    Begin & """<x:xmpmeta xmlns:x="adobe:ns:meta/">
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">
   <pdfaid:part>2</pdfaid:part>
   <pdfaid:conformance>B</pdfaid:conformance>
  </rdf:Description>
  <rdf:Description rdf:about="" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/">
   <pdfuaid:part>1</pdfuaid:part>
  </rdf:Description>
  <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">
   <dc:title>
    <rdf:Alt>
     <rdf:li xml:lang="x-default">Garden plan</rdf:li>
    </rdf:Alt>
   </dc:title>
   <dc:description>
    <rdf:Alt>
     <rdf:li xml:lang="x-default">Beds</rdf:li>
    </rdf:Alt>
   </dc:description>
  </rdf:Description>
  <rdf:Description rdf:about="" xmlns:pdf="http://ns.adobe.com/pdf/1.3/">
   <pdf:Producer>LibreOffice 7.0</pdf:Producer>
  </rdf:Description>
  <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">
   <xmp:CreatorTool>Writer</xmp:CreatorTool>
   <xmp:CreateDate>2024-05-06T07:08:09+02:00</xmp:CreateDate>
  </rdf:Description>
 </rdf:RDF>
</x:xmpmeta>""" &
      Finish,
    XmpFields(
      title: "Garden plan",
      subject: "Beds",
      creatorTool: "Writer",
      producer: "LibreOffice 7.0",
      created: date("2024-05-06T07:08:09+02:00"),
      pdfaPart: "2",
      pdfaLevel: "B",
      pdfuaPart: "1",
    ),
  )

block word:
  check(
    Begin & """<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="3.1-701">
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about=""  xmlns:pdf="http://ns.adobe.com/pdf/1.3/">
<pdf:Producer>Example® Word</pdf:Producer></rdf:Description>
<rdf:Description rdf:about=""  xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:creator><rdf:Seq><rdf:li>N. Nobody</rdf:li></rdf:Seq></dc:creator></rdf:Description>
<rdf:Description rdf:about=""  xmlns:xmp="http://ns.adobe.com/xap/1.0/">
<xmp:CreatorTool>Example® Word</xmp:CreatorTool><xmp:CreateDate>2024-05-06T07:08:09+02:00</xmp:CreateDate><xmp:ModifyDate>2024-05-06T07:08:09+02:00</xmp:ModifyDate></rdf:Description>
<rdf:Description rdf:about=""  xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/">
<xmpMM:DocumentID>uuid:00000000-0000-0000-0000-000000000000</xmpMM:DocumentID></rdf:Description>
</rdf:RDF></x:xmpmeta>""" &
      Finish,
    XmpFields(
      authors: @["N. Nobody"],
      creatorTool: "Example® Word",
      producer: "Example® Word",
      created: date("2024-05-06T07:08:09+02:00"),
      modified: date("2024-05-06T07:08:09+02:00"),
    ),
  )

block ghostscript:
  check(
    "<?xpacket begin='\u{FEFF}' id='W5M0MpCehiHzreSzNTczkc9d'?>\n" &
      """<?adobe-xap-filters esc="CRLF"?>
<x:xmpmeta xmlns:x='adobe:ns:meta/' x:xmptk='XMP toolkit 2.9.1-13, framework 1.6'>
<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#' xmlns:iX='http://ns.adobe.com/iX/1.0/'>
<rdf:Description rdf:about='uuid:0' xmlns:pdf='http://ns.adobe.com/pdf/1.3/' pdf:Producer='GPL Ghostscript 9.5'/>
<rdf:Description rdf:about='uuid:0' xmlns:xmp='http://ns.adobe.com/xap/1.0/'><xmp:ModifyDate>2024-05-06T07:08:09Z</xmp:ModifyDate>
<xmp:CreateDate>2024-05-06T07:08:09Z</xmp:CreateDate>
<xmp:CreatorTool>dvips(k)</xmp:CreatorTool></rdf:Description>
<rdf:Description rdf:about='uuid:0' xmlns:dc='http://purl.org/dc/elements/1.1/' dc:format='application/pdf'><dc:title><rdf:Alt><rdf:li xml:lang='x-default'>paper.dvi</rdf:li></rdf:Alt></dc:title></rdf:Description>
<rdf:Description rdf:about='uuid:0' xmlns:pdfaid='http://www.aiim.org/pdfa/ns/id/' pdfaid:part='1' pdfaid:conformance='B'/>
</rdf:RDF>
</x:xmpmeta>
""" &
      "\n<?xpacket end='w'?>",
    XmpFields(
      title: "paper.dvi",
      creatorTool: "dvips(k)",
      producer: "GPL Ghostscript 9.5",
      created: date("2024-05-06T07:08:09Z"),
      modified: date("2024-05-06T07:08:09Z"),
      pdfaPart: "1",
      pdfaLevel: "B",
    ),
  )

block large:
  # Millions of bytes of one kind. Work that grew with the square would take minutes.
  const Size = 10_000_000
  const Fewer = Size div 64
  let title = "<dc:title>A</dc:title>"
  func filled(piece: string, size: int): string =
    repeat(piece, size div piece.len)
  func declarations(size: int): string =
    result = ""
    while result.len < size:
      result.add " xmlns:p" & $result.len & "=\"http://ns.adobe.com/pdf/1.3/\""
  func inLanguage(size: int, content: string): string =
    ## A packet whose root has a language of this many bytes.
    var at: Languages
    at[plRoot] = " xml:lang=\"" & filled("a", size) & "\""
    titled(at, "<rdf:li>A</rdf:li>").replace("<dc:title", content & "<dc:title")

  let cases = [
    (
      "declarations",
      rdf("<rdf:Description" & declarations(Size) & ">" & title & "</rdf:Description>"),
      rdf("<rdf:Description" & declarations(Fewer) & ">" & title & "</rdf:Description>"),
    ),
    (
      "attributes",
      rdf(
        "<rdf:Description" & filled(" a:b=\"\"", Size) & ">" & title &
          "</rdf:Description>"
      ),
      rdf(
        "<rdf:Description" & filled(" a:b=\"\"", Fewer) & ">" & title &
          "</rdf:Description>"
      ),
    ),
    (
      "elements",
      elements(filled("<xmp:A/>", Size) & title),
      elements(filled("<xmp:A/>", Fewer) & title),
    ),
    (
      "declaring elements",
      elements(
        filled("<b:A xmlns:b=\"http://ns.adobe.com/pdf/1.3/\"></b:A>", Size) & title
      ),
      elements(
        filled("<b:A xmlns:b=\"http://ns.adobe.com/pdf/1.3/\"></b:A>", Fewer) & title
      ),
    ),
    (
      "elements in a long language",
      inLanguage(Size div 2, filled("<xmp:A/>", Size div 2)),
      inLanguage(Fewer div 2, filled("<xmp:A/>", Fewer div 2)),
    ),
    (
      "comments",
      elements(filled("<!---->", Size) & title),
      elements(filled("<!---->", Fewer) & title),
    ),
    (
      "ampersands",
      elements("<xmp:A a=\"" & filled("&", Size) & "\"/>" & title),
      elements("<xmp:A a=\"" & filled("&", Fewer) & "\"/>" & title),
    ),
    (
      "blanks",
      elements(title) & filled(" ", Size),
      elements(title) & filled(" ", Fewer),
    ),
  ]
  # On the clock, as a count would stand in the loop over each byte. 64 times the bytes
  # may take ten times 64 as long; work that grows with the square takes 4096 times.
  for (name, packet, smallerPacket) in cases:
    let started = cpuTime()
    check(packet, XmpFields(title: "A"))
    let fullTime = cpuTime() - started
    let smallerStarted = cpuTime()
    check(smallerPacket, XmpFields(title: "A"))
    let smallerTime = cpuTime() - smallerStarted
    doAssert fullTime < 640 * smallerTime + 0.05, name
  let authors = filled("<rdf:li>x</rdf:li>", Size)
  let fewerAuthors = filled("<rdf:li>x</rdf:li>", Fewer)
  let started = cpuTime()
  let fields =
    parseXmp(elements("<dc:creator><rdf:Seq>" & authors & "</rdf:Seq></dc:creator>"))
  let fullTime = cpuTime() - started
  doAssert fields.authors.len == Size div "<rdf:li>x</rdf:li>".len
  let smallerStarted = cpuTime()
  let smallerFields = parseXmp(
    elements("<dc:creator><rdf:Seq>" & fewerAuthors & "</rdf:Seq></dc:creator>")
  )
  let smallerTime = cpuTime() - smallerStarted
  doAssert smallerFields.authors.len == Fewer div "<rdf:li>x</rdf:li>".len
  doAssert fullTime < 640 * smallerTime + 0.05, "authors"
