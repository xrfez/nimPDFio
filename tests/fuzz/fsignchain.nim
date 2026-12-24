## Checks that any certificates, whole or changed, give a way of which each one was issued by
## the next, and whose doubts are those of its certificates; that their order changes no doubt,
## that one more of them never makes the answer worse, and that a bound on the tries never makes
## it better.
##
## Build and run it with `nim fuzz fsignchain`.
##
## Sixteen certificates to an input: each is tried by the others many times over.
##
## Fuzz settings: release, max_len=66

import std/[algorithm, assertions, base64, sequtils, strutils, tables, times]
import nimPDFio/crypto/[chain, x509]
import nimPDFio/objects

const
  Lines = staticRead("../data/certificates/chains.txt").strip.splitLines
  Middle = 1_800_000_000 ## In January 2027, when most of the certificates are valid.
  Whole = {tdNoWay, tdSearchCut} ## What is said of no single certificate.

proc readCertificates(): OrderedTable[string, string] =
  result = initOrderedTable[string, string]()
  for line in Lines:
    let words = line.splitWhitespace
    result[words[0]] = decode(words[1])

let Certificates* = readCertificates()
  ## Those of tests/data/certificates, by their names.

type
  Bundle* = object ## What `findTrust` is asked with.
    signer*: string
    others*, trusted*: seq[string]
    at*: Time
    maxTries*: int

  Part = enum
    ptSigner
    ptOther
    ptTrusted
    ptRest ## All bytes that follow are one of the others.

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

# An input is the day, the tries, and four bytes for each certificate: its part, which one it
# is, and what is added to which of its bytes.

proc toInput*(signer: string, others, trusted: openArray[string]): string =
  ## The input that asks with these certificates, given by name, unchanged.
  proc add(input: var string, part: Part, name: string) =
    let number = toSeq(Certificates.keys).find(name)
    doAssert number >= 0, name
    input.add char(ord(part)) & char(number) & "\0\0"

  result = "\x80\xff"
  result.add(ptSigner, signer)
  for name in others:
    result.add(ptOther, name)
  for name in trusted:
    result.add(ptTrusted, name)

proc readBundle(input: string): Bundle =
  let all = toSeq(Certificates.values)
  result = Bundle(signer: all[0])
  if input.len >= 2:
    # Around the middle, in steps of 40 days: some fall outside of the validity.
    result.at = fromUnix(Middle + (ord(input[0]) - 128) * 40 * 86_400)
    result.maxTries = ord(input[1])
  var pos = 2
  while pos + 4 <= input.len:
    let part = Part(ord(input[pos]) mod 4)
    var der = all[ord(input[pos + 1]) mod all.len]
    let place = der.high * ord(input[pos + 3]) div 255
    der[place] = char((ord(der[place]) + ord(input[pos + 2])) and 0xff)
    pos += 4
    case part
    of ptSigner:
      result.signer = der
    of ptOther:
      result.others.add der
    of ptTrusted:
      result.trusted.add der
    of ptRest:
      result.others.add input.substr(pos)
      pos = input.len

proc find(b: Bundle, maxTries = high(int)): Trust =
  findTrust(b.signer, b.others, b.trusted, b.at, maxTries = maxTries)

proc grade(t: Trust): tuple[noWay: bool, doubts: int] =
  ## Less is better.
  result = (noWay: tdNoWay in t.doubts, doubts: 0)
  if not result.noWay:
    # How long a way that leads nowhere is says nothing.
    for link in t.way:
      result.doubts += link.doubts.card

proc checkWay(b: Bundle, t: Trust) =
  doAssert t.way.len > 0
  var doubts: set[TrustDoubt] = {}
  var seen: seq[CertificatePlace] = @[]
  for i, link in t.way:
    let der =
      case link.place.origin
      of coSigner:
        b.signer
      of coOthers:
        b.others[link.place.index]
      of coTrusted:
        b.trusted[link.place.index]
    let c = der.bytes.parseCertificate
    doAssert $c == $link.certificate
    doAssert link.place notin seen, "a certificate is there twice"
    seen.add link.place
    let isLast = i == t.way.high
    doAssert link.place.origin != coTrusted or isLast
    doAssert (link.place.origin == coSigner) <= (i == 0)
    if isLast:
      doAssert (link.place.origin == coTrusted) == (tdNoWay notin t.doubts)
    else:
      doAssert c.issuer.form == t.way[i + 1].certificate.subject.form
    let isValid = b.at.toUnix in c.notBefore.toUnix .. c.notAfter.toUnix
    doAssert isValid == (link.doubts * {tdExpired, tdNotYetValid} == {})
    doAssert link.doubts * Whole == {}
    doubts = doubts + link.doubts
  doAssert t.doubts - Whole == doubts
  let signed = b.signer.bytes.parseCertificate
  doAssert t.way[0].certificate.publicKey == signed.publicKey

proc checkBundle(b: Bundle) =
  let whole = b.find
  b.checkWay(whole)
  doAssert tdSearchCut notin whole.doubts
  let cut = b.find(b.maxTries)
  b.checkWay(cut)
  doAssert whole.grade <= cut.grade, "a bound finds a better way"
  if tdSearchCut notin cut.doubts and cut.doubts != {}:
    doAssert whole.doubts == cut.doubts, "a missing certificate is not told"

  var turned = b
  turned.others.reverse()
  turned.trusted.reverse()
  doAssert turned.find.grade == whole.grade, "the order makes a difference"
  if b.others.len > 0:
    var fewer = b
    discard fewer.others.pop
    doAssert whole.grade <= fewer.find.grade, "one more makes it worse"
    fewer.others.add b.others & b.others
    doAssert $fewer.find.doubts == $whole.doubts, "one that is there twice counts"

proc checkChain*(input: string) {.raises: [].} =
  let b = input.readBundle
  try:
    checkBundle(b)
  except PdfError:
    # Only the signer's own can be the cause.
    var isRead = true
    try:
      discard b.signer.bytes.parseCertificate
    except PdfError:
      isRead = false
    doAssert not isRead

proc chainSeeds*(): seq[string] =
  @[
    toInput("signer", ["mid"], ["root"]),
    toInput("signerTwo", ["two", "one"], ["root"]),
    toInput("signerLoop", ["loopA", "loopB", "loopC", "loopOut"], ["root"]),
    toInput(
      "signer", ["mid", "midExpired", "midByOne", "midByTwo", "one", "two"], ["root"]
    ),
    toInput("signerNoKeyId", ["midTwin", "mid"], ["rootTwin", "root"]),
    toInput("lone", [], ["lone"]),
    toInput("signerPss", [], ["rsaRootTwin", "rsaRoot"]),
    toInput("signerMd5", ["rsaRoot"], ["rsaRootTwin"]),
    toInput("signerSha1", [], ["rsaRootSha1"]),
    toInput("signerUnderSelf", ["twoUnderSelf", "oneSelf", "oneLast"], ["root"]),
    toInput("signerKoblitz", [], ["koblitzRoot"]),
    toInput("signerBy1024", ["mid1024"], ["root"]),
    toInput("signerCritical", ["midConstrained", "midNoSign"], ["rootOldVersion"]),
  ]

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in chainSeeds():
      writeFile(corpus / ("chain-" & $i), seed)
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
      if len > 0:
        copyMem(addr input[0], data, len)
      checkChain(input)
      result = 0
