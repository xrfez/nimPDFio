## Checks that any bytes give fields in valid UTF-8 and that the same packet gives the
## same fields in UTF-8 and in UTF-16.
##
## Build and run it with `nim fuzz fdocxmp`.
##
## Fuzz settings: release, max_len=1024

import std/[assertions, strutils, unicode]
import nimPDFio/[limits, textstring]
import nimPDFio/doc/xmp

const
  Start =
    "<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>" &
    "<rdf:Description xmlns:dc='http://purl.org/dc/elements/1.1/' " &
    "xmlns:pdf='http://ns.adobe.com/pdf/1.3/' xmlns:xmp='http://ns.adobe.com/xap/1.0/'"
  Finish = "</rdf:Description></rdf:RDF>"
  Seeds = [
    " pdf:Producer='A&amp;B' xmp:CreateDate='2024-03-15T12:30:45Z'>",
    "><dc:title><rdf:Alt><rdf:li xml:lang='de'>K</rdf:li><rdf:li xml:lang='x-default'>" &
      "M&#228;</rdf:li></rdf:Alt></dc:title>",
    "><dc:creator><rdf:Seq><rdf:li>A</rdf:li><rdf:li/></rdf:Seq></dc:creator>",
    "><pdf:Keywords rdf:parseType='Resource'><rdf:value>k</rdf:value></pdf:Keywords>",
    " xmlns:q='http://www.aiim.org/pdfa/ns/id/' q:part='2'><![CDATA[x]]><!-- y -->",
    "><dc:title>\xff\e\0&own;&#0;&</dc:title><xmp:ModifyDate>none</xmp:ModifyDate>",
  ]

proc fieldsOf(packet: string, limits: PdfLimits): (XmpFields, string) {.raises: [].} =
  ## The fields, or the limit that they exceed.
  result = (XmpFields(), "")
  try:
    result[0] = parseXmp(packet, limits)
  except PdfLimitError as error:
    result[1] = error.limit
  except CatchableError as error:
    doAssert false, "another error than a limit: " & error.msg

proc checkText(text: string) =
  # decodeTextString repairs what is no UTF-8, and U+001B, which no field holds.
  doAssert decodeTextString("\xef\xbb\xbf" & text) == DecodedText(text: text),
    "a field is no valid UTF-8"
  doAssert '\0' notin text, "a field holds U+0000"

proc utf16(text: string): string =
  ## In UTF-16LE with its mark.
  result = "\xff\xfe"
  for rune in text.runes:
    let code = int(rune)
    let units =
      if code < 0x10000:
        @[code]
      else:
        @[0xd7c0 + code shr 10, 0xdc00 + (code and 1023)]
    for unit in units:
      result.add char(unit and 255)
      result.add char(unit shr 8)

proc checkPacket(packet: string, limits: PdfLimits) {.raises: [].} =
  let (fields, limit) = fieldsOf(packet, limits)
  for text in fields.authors:
    checkText(text)
  for field in fields.fields:
    when field is string:
      checkText(field)
    elif field is XmpDate:
      checkText(field.text)
  let decoded = decodeTextString("\xef\xbb\xbf" & packet)
  # A zero can make the bytes look like another encoding, and a mark is no part of a text.
  if decoded == DecodedText(text: packet) and '\0' notin packet and
      not packet.startsWith("\xef\xbb\xbf"):
    doAssert fieldsOf(utf16(packet), limits) == (fields, limit),
      "UTF-16 gives other fields"

proc checkDocXmp*(data: string) {.raises: [].} =
  ## Checks the bytes as a packet and as the content of one, also with small limits.
  for packet in [data, Start & data & Finish]:
    checkPacket(packet, PdfLimits())
    checkPacket(packet, PdfLimits(maxDepth: 4, maxStringBytes: 50))

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in Seeds:
      writeFile(corpus / ("docxmp-" & $i), seed)
      writeFile(corpus / ("docxmp-whole-" & $i), Start & seed & Finish)
      writeFile(corpus / ("docxmp-wide-" & $i), utf16(Start & seed & Finish))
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
      for i in 0 ..< input.len:
        input[i] = char(data[i])
      checkDocXmp(input)
      result = 0
