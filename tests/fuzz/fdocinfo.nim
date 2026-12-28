## Reads what a file says about itself from both places: the fuzzer writes the entries of
## `/Info`, the XMP packet, and any objects that these refer to.
##
## Build and run it with `nim fuzz fdocinfo`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[assertions, options, strutils]
import nimPDFio/[limits, objects, reader, textstring]
import nimPDFio/doc/[info, infojoin, xmp]
import ./fdocpages

const
  Separator = "\n\xFF\n" ## Between the parts of the fuzzer's input.
  Start =
    "<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'>" &
    "<rdf:Description xmlns:dc='http://purl.org/dc/elements/1.1/' " &
    "xmlns:pdf='http://ns.adobe.com/pdf/1.3/' xmlns:xmp='http://ns.adobe.com/xap/1.0/' " &
    "xmlns:a='http://www.aiim.org/pdfa/ns/id/' " &
    "xmlns:x='http://www.npes.org/pdfx/ns/id/'"
  Finish = "</rdf:Description></rdf:RDF>"
  Seeds = [
    [
      "/Title(A)/Author(B; C)/CreationDate(D:20240315123045+01'00')",
      "><dc:title>A </dc:title><dc:creator><rdf:Seq><rdf:li>B</rdf:li><rdf:li>C</rdf:li>" &
        "</rdf:Seq></dc:creator><xmp:CreateDate>2024-03-15T11:30:45Z</xmp:CreateDate>",
    ],
    [
      "/Title 42/ModDate(soon)/Subject 5 0 R",
      " xmp:ModifyDate='2024' dc:title='T' dc:description='S'>",
    ],
    [
      "/GTS_PDFA1Version(PDF/A-1b:2005)/GTS_PDFXVersion(PDF/X-4)",
      " a:part='1' a:conformance='B' x:GTS_PDFXVersion='PDF/X-3'>",
    ],
    [
      "/Producer( )/Creator<FEFF0041>/Keywords(k)",
      " pdf:Producer='p' xmp:CreatorTool='&#66;' pdf:Keywords=''><dc:title>&",
    ],
    # U+001B by its number must not reach a field. /Info is empty, so the packet does.
    [
      "",
      " pdf:Keywords='&#27;' xmp:CreatorTool='&#27;' dc:title='&#x1B;' " &
        "dc:description='&#x1b;' pdf:Producer='&#0027;'>",
    ],
  ]

proc tryInfo(
    file: string, limits: PdfLimits
): tuple[info: DocumentInfo, packet: string, notes: seq[PdfNote]] {.raises: [].} =
  ## What a new reader finds. Nothing but a PDF error may stop it.
  result = (DocumentInfo(), "", @[])
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    try:
      var r = openPdf(file, limits)
      result.info = r.documentInfo
      let notes = r.notes
      doAssert r.documentInfo == result.info, "a second call gives something else"
      doAssert r.notes == notes, "a second call adds a note"
      result.packet = r.xmpPacket
      result.notes = r.notes
    except PdfError:
      discard

proc checkText(text: string, origin: InfoPlace) =
  # decodeTextString repairs what is no UTF-8, and U+001B, which no field holds.
  doAssert decodeTextString("\xef\xbb\xbf" & text) == DecodedText(text: text),
    "a field is no valid UTF-8"
  doAssert (text.len == 0) == (origin == ipNowhere),
    "a field comes from the wrong place"

proc checkInfo(info: DocumentInfo) =
  for (field, text) in {
    ifTitle: info.title,
    ifAuthor: info.author,
    ifSubject: info.subject,
    ifKeywords: info.keywords,
    ifCreator: info.creator,
    ifProducer: info.producer,
    ifCreated: info.created.text,
    ifModified: info.modified.text,
  }:
    checkText(text, info.origins[field])
  for date in [info.created, info.modified]:
    if date.date.isSome:
      doAssert sameMoment(date.date.get, date.date.get)
  doAssert info.claims.len <= 5
  for claim in info.claims:
    doAssert claim.name.len > 0 and claim.places != {} and ipNowhere notin claim.places

proc checkDocInfo*(input: string) {.raises: [].} =
  ## The parts of the input are the entries of /Info, the packet, and objects from 5 on.
  let parts = input.split(Separator)
  let packet =
    if parts.len > 1:
      parts[1]
    else:
      ""
  for data in [packet, Start & packet & Finish]:
    var objects = @[
      "<</Type/Catalog/Pages 2 0 R/Metadata 4 0 R>>",
      "<</Type/Pages/Kids[]/Count 0>>",
      "<<" & parts[0] & ">>",
      "<</Length " & $data.len & ">>stream\n" & data & "\nendstream",
    ]
    for i in 2 ..< parts.len:
      objects.add parts[i]
    let file = fileOf(objects, "<</Root 1 0 R/Info 3 0 R>>")
    let found = tryInfo(file, PdfLimits())
    {.cast(raises: []).}:
      checkInfo(found.info)
      # A reader that keeps nothing, and one with small limits.
      doAssert tryInfo(file, PdfLimits(maxCachedBytes: 0)) == found,
        "keeping objects changed what a file says"
      checkInfo(tryInfo(file, PdfLimits(maxDepth: 4, maxStringBytes: 50)).info)

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in Seeds:
      writeFile(corpus / ("docinfo-" & $i), seed.join(Separator))
      writeFile(
        corpus / ("docinfo-more-" & $i), (@seed & @["(five)", "6 0 R"]).join(Separator)
      )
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
      if input.len > 0:
        copyMem(addr input[0], data, input.len)
      checkDocInfo(input)
      result = 0
