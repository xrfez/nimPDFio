## Checks that any bytes, read as signature data, give a `PdfError` or a plain value whose places
## lie inside the data, whose bytes to hash are those that stand there, and which stays the same
## when zeros follow.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, options, strutils]
import nimPDFio/crypto/[cms, der]
import nimPDFio/[limits, objects]
import ../makecms

func cmsSeeds*(): seq[string] =
  ## Signature data with each part that is read, in DER and in unknown lengths.
  result = @[]
  let plain = initSignerParts()
  result.add initSignatureParts(plain.written).written & "\0\0\0"

  # All attributes, a key identifier, RSA-PSS and content inside.
  var full = plain
  full.id = tlv(0x80, "key")
  full.signed = tlv(
    0xa0,
    goodAttributes() &
      @[
        attribute(SigningCertificateOid, ownCertificate("", "hash")),
        attribute(
          SigningCertificateV2Oid, ownCertificate(algorithm(Sha384Oid), "other hash")
        ),
      ],
  )
  full.algorithm = algorithm(PssOid, pssParameters(Sha256Oid, Sha256Oid, 32))
  full.unsigned = tlv(0xa1, attribute(TimestampOid, tlv(0x30, "token")))
  var parts = initSignatureParts(full.written)
  parts.content = tlv(0x30, oid(DataOid), tlv(0xa0, tlv(0x04, "content")))
  parts.revocations = tlv(0xa1, tlv(0x30, "revoked"))
  result.add parts.written & "behind"

  # Two signers, one without signed attributes and one with them in an unknown length.
  var (bare, loose) = (plain, plain)
  bare.signed = ""
  bare.algorithm = algorithm("1.2.840.10045.4.3.2")
  loose.signed = endless(0xa0, goodAttributes())
  parts = initSignatureParts(bare.written, loose.written)
  parts.content =
    endless(0x30, oid(DataOid), endless(0xa0, endless(0x24, tlv(0x04, "content"))))
  result.add parts.written

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc checkPlace(place: Slice[int], data: string) =
  ## A whole value stands there.
  doAssert place.a >= 0 and place.b < data.len and place.len >= 2
  var c = initDerCursor(data.bytes, place)
  doAssert c.next(data.bytes).whole == place
  c.expectEnd()

proc checkSignedBytes(signer: CmsSigner, data: string) =
  ## They are one SET with the shortest header, and what it holds stands in the data. In order,
  ## unless a fault tells.
  let signed = signer.signedAttributes
  var c = initDerCursor(signed.bytes)
  let value = c.expect(signed.bytes, DerSet)
  c.expectEnd()
  let size = value.content.len
  var lengthBytes = 1
  if size >= 0x80:
    for shift in [0, 8, 16, 24]:
      if size shr shift > 0:
        inc lengthBytes
  doAssert value.content.a == 1 + lengthBytes, "the length is not the shortest"
  doAssert signed.substr(value.content.a) in data
  if signer.faults * {cfAttributesNotDer, cfDamaged} == {}:
    var previous = ""
    var rest = value.enter
    while rest.hasMore:
      let place = rest.next(signed.bytes).whole
      let attribute = signed.substr(place.a, place.b)
      doAssert previous <= attribute, "attributes out of order without a fault"
      previous = attribute

proc checkSigner(signer: CmsSigner, signature: CmsSignature, data: string) =
  case signer.id.kind
  of ciUnknown:
    doAssert cfDamaged in signer.faults
  of ciIssuerSerial:
    checkPlace(signer.id.issuer, data)
    let serial = signer.id.serial
    doAssert serial.len > 0 and serial.a > signer.id.issuer.b and serial.b < data.len
  of ciKeyId:
    discard
  if signer.signedAttributes.len > 0:
    signer.checkSignedBytes(data)
  else:
    doAssert signer.contentType == "" and signer.messageDigest.isNone
    doAssert signer.signingTime.isNone
  if signer.contentType notin ["", signature.contentType]:
    doAssert cfOtherContentType in signer.faults
  if signer.faults * {cfDamaged, cfHashNotListed} == {}:
    doAssert signer.digest in signature.digests
  if signer.faults * {cfDamaged, cfUnknownAlgorithm, cfParameters, cfOtherHash} == {}:
    doAssert signer.algorithm.scheme != csUnknown and signer.digest.hash != chUnknown
    doAssert signer.algorithm.digest == signer.digest
  for token in signer.timestamps:
    checkPlace(token, data)

proc checkCms*(data: string) {.raises: [].} =
  try:
    let signature = data.bytes.parseCms
    let limits = PdfLimits()
    doAssert signature.signers.len <= limits.maxSigners
    doAssert signature.certificates.len + signature.otherCertificates <=
      limits.maxCertificates
    doAssert signature.trailing in 0 .. data.len
    var behind = -1
    for certificate in signature.certificates:
      checkPlace(certificate, data)
      doAssert certificate.a > behind, "certificates out of order"
      behind = certificate.b
    if signature.content.isSome:
      checkPlace(signature.content.get.whole, data)
    for signer in signature.signers:
      signer.checkSigner(signature, data)
    let padded = data & "\0\0\0"
    doAssert $padded.bytes.parseCms == $signature,
      "zeros behind the end change something"
  except PdfError:
    discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in cmsSeeds():
      writeFile(corpus / ("cms-" & $i), seed)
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
      checkCms(input)
      result = 0
