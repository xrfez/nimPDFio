## Checks the reader of signature data against odd input, and against what
## `openssl cms -cmsout -print` shows of signatures that openssl makes. Without openssl that part
## is skipped, except on Linux with CI set, where it fails.
##
## Each of these was removed alone, and the block named failed:
## the number of signature data, the tags on the way in, and each check that nothing follows a
## last value: `notSignatureData`, and inside a signer `damagedSigners`; zeros that do not count
## as trailing: `behindTheEnd`; the kind of a certificate: `certificates`; both checks of a
## serial number, and keeping damage inside its signer: `damagedSigners`; the list of digests:
## `digestList`; the content type that differs: `contentTypes`; the bound of a short length:
## `bytesToHash`; the order of attributes and of values, a known length, the shortest length, on
## all three headers: `orderOfAttributes`; a header anywhere inside the signed attributes that is
## not DER's (longer than need be, of unknown length, or a string in parts), bytes that are no
## values, and nesting past the limit, and not looking at the unsigned ones: `headersInside`;
## each missing attribute, one there twice, with two
## values or none, of another kind or damaged, and a number too large to read: `oddAttributes`;
## a damaged time: `signingTimes`; damage and an unknown hash in a certificate's hash:
## `signingCertificates`; the number of a timestamp: `timestamps`; PSS without parameters, the
## mask function and its hash, a negative salt, the trailer, unknown hashes: `pss`; an unknown
## algorithm, its parameters, another hash: `algorithms`; parameters of a digest algorithm:
## `digestAlgorithms`; the three limits: `limits`.

import
  std/[assertions, options, os, osproc, random, sequtils, strutils, tempfiles, times]
import nimPDFio/[limits, objects]
import nimPDFio/crypto/[cms, der]
import ./fuzz/fsigncms
import ./makecms

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc parsed(data: string, limits = PdfLimits()): CmsSignature =
  data.bytes.parseCms(limits)

proc only(p: SignerParts): CmsSigner =
  ## What is read of this signer, when it is the only one.
  let signature = initSignatureParts(p.written).written.parsed
  doAssert signature.signers.len == 1
  result = signature.signers[0]

proc withSigned(attributes: varargs[string]): CmsSigner =
  ## A signer with these signed attributes.
  var parts = initSignerParts()
  parts.signed = tlv(0xa0, attributes)
  result = parts.only

proc withAlgorithm(algorithm: string, digest = Sha256Oid): CmsSigner =
  var parts = initSignerParts()
  parts.algorithm = algorithm
  parts.digest = makecms.algorithm(digest, Null)
  var signature = initSignatureParts(parts.written)
  signature.digests = tlv(0x31, parts.digest)
  result = signature.written.parsed.signers[0]

template refused(words: string, body: untyped) =
  ## The body raises an error with these words.
  var said = "no error"
  try:
    discard body
  except PdfSyntaxError as e:
    said = e.msg
  doAssert words in said, "expected '" & words & "', got '" & said & "'"

template limited(name: string, body: untyped) =
  var limit = ""
  try:
    discard body
  except PdfLimitError as e:
    limit = e.limit
  doAssert limit == name, "expected the limit " & name & ", got '" & limit & "'"

proc at(data: string, place: Slice[int]): string =
  data.substr(place.a, place.b)

let
  good = initSignerParts().written
  sound = initSignatureParts(good).written

block everyFact:
  let signature = sound.parsed
  doAssert signature.version == 1
  doAssert signature.digests == @[CmsDigest(hash: chSha256, oid: Sha256Oid)]
  doAssert signature.contentType == DataOid and signature.content.isNone
  doAssert signature.certificates.mapIt(sound.at(it)) == @[tlv(0x30, "certificate")]
  doAssert signature.otherCertificates == 0 and signature.trailing == 0
  let signer = signature.signers[0]
  doAssert signer.faults == {} and signer.version == 1
  doAssert signer.id.kind == ciIssuerSerial
  doAssert sound.at(signer.id.issuer) == Issuer
  doAssert sound.at(signer.id.serial) == hex"00 99"
  doAssert signer.digest == CmsDigest(hash: chSha256, oid: Sha256Oid)
  doAssert signer.algorithm ==
    CmsSignatureAlgorithm(scheme: csRsaPkcs1, oid: RsaOid, digest: signer.digest)
  doAssert signer.signature == "signature"
  doAssert signer.signedAttributes == tlv(0x31, goodAttributes())
  doAssert signer.contentType == DataOid
  doAssert signer.messageDigest == some(Digest)
  doAssert signer.signingTime ==
    some(dateTime(2026, mDec, 24, 10, 11, 12, 0, utc()).toTime)
  doAssert signer.signingCertificate.isNone and signer.signingCertificateV2.isNone
  doAssert signer.timestamps.len == 0

block behindTheEnd:
  doAssert $parsed(sound & '\0'.repeat(200)) == $sound.parsed
  let more = parsed(sound & "\0ab\0c\0")
  doAssert more.trailing == 3 and more.signers.len == 1

block notSignatureData:
  for cut in [1, 100, sound.len - 1, sound.len]:
    refused(if cut < sound.len - 1: "longer than" else: "is missing"):
      sound.substr(0, sound.high - cut).parsed
  refused("is missing", "".parsed)
  refused("found universal tag 4", tlv(0x04, sound).parsed)
  let other = tlv(0x30, oid(DataOid), tlv(0xa0, tlv(0x30)))
  refused("not signature data", other.parsed)
  let inside = tlv(0x30, hex"02 01 01")
  let number = oid("1.2.840.113549.1.7.2")
  refused("is missing", tlv(0x30, number, tlv(0xa0, inside)).parsed)
  refused("is missing", tlv(0x30, number).parsed)
  refused("found universal tag 17"):
    tlv(0x30, number, tlv(0xa0, tlv(0x31))).parsed
  # Values that do not belong there, at each level.
  refused("after the last value", tlv(0x30, number, tlv(0xa0, inside), Null).parsed)
  refused("after the last value", tlv(0x30, number, tlv(0xa0, inside, Null)).parsed)
  var parts = initSignatureParts(good)
  parts.signers.add Null
  refused("after the last value", parts.written.parsed)
  parts = initSignatureParts(good)
  parts.content = tlv(0x30, oid(DataOid), Null)
  refused("after the last value", parts.written.parsed)
  parts.content = tlv(0x30, oid(DataOid), tlv(0xa0, tlv(0x04, "a"), tlv(0x04, "b")))
  refused("after the last value", parts.written.parsed)

block unknownLengths:
  let parts = initSignatureParts(good)
  let content =
    endless(0x30, oid(DataOid), endless(0xa0, endless(0x24, tlv(0x04, "ab"))))
  let signed = endless(
    0x30, parts.version, parts.digests, content, parts.certificates, parts.signers
  )
  let data = endless(0x30, oid("1.2.840.113549.1.7.2"), endless(0xa0, signed))
  let signature = parsed(data & '\0'.repeat(200))
  doAssert signature.trailing == 0 and signature.signers[0].faults == {}
  doAssert signature.content.get.readBytes(data.bytes) == "ab"
  refused("an end mark that ends nothing", data.substr(0, data.high - 1).parsed)
  refused("without an end mark", data.substr(0, data.high - 2).parsed)

block contentInside:
  var parts = initSignatureParts(good)
  parts.content = tlv(0x30, oid(DataOid), tlv(0xa0, tlv(0x04, "other bytes")))
  let data = parts.written
  let signature = data.parsed
  doAssert data.at(signature.content.get.content) == "other bytes"
  doAssert signature.signers[0].faults == {}

block versions:
  for version in [3, 9]:
    var parts = initSignatureParts(good)
    parts.version = tlv(0x02, $char(version))
    let signature = parts.written.parsed
    doAssert signature.version == version and signature.signers[0].faults == {}

block certificates:
  var parts = initSignatureParts(good)
  let (a, b) = (tlv(0x30, "issuer"), tlv(0x30, "signer"))
  parts.certificates = tlv(0xa0, a, b, tlv(0xa1, "attributes"), b)
  parts.revocations = tlv(0xa1, tlv(0x30, "revoked"))
  let data = parts.written
  let signature = data.parsed
  doAssert signature.certificates.mapIt(data.at(it)) == @[a, b, b]
  doAssert signature.otherCertificates == 1
  doAssert signature.signers[0].faults == {}
  parts.certificates = ""
  doAssert parts.written.parsed.certificates.len == 0
  parts.certificates = tlv(0xa0)
  doAssert parts.written.parsed.certificates.len == 0

block digestList:
  for digests in [tlv(0x31), tlv(0x31, algorithm(Sha1Oid), algorithm(Sha512Oid))]:
    var parts = initSignatureParts(good)
    parts.digests = digests
    doAssert parts.written.parsed.signers[0].faults == {cfHashNotListed}
  var parts = initSignatureParts(good)
  parts.digests = tlv(0x31, algorithm("1.2.3"), algorithm(Sha256Oid))
  let signature = parts.written.parsed
  doAssert signature.digests.mapIt(it.hash) == @[chUnknown, chSha256]
  doAssert signature.digests[0].oid == "1.2.3"
  doAssert signature.signers[0].faults == {}
  parts.digests = tlv(0x31, Null)
  refused("expected universal tag 16", parts.written.parsed)

block contentTypes:
  const TstInfo = "1.2.840.113549.1.9.16.1.4"
  var signer = initSignerParts()
  var attributes = goodAttributes()
  attributes[0] = attribute(ContentTypeOid, oid(TstInfo))
  signer.signed = tlv(0xa0, attributes)
  var parts = initSignatureParts(signer.written, good)
  parts.content = tlv(0x30, oid(TstInfo))
  let signature = parts.written.parsed
  doAssert signature.contentType == TstInfo
  doAssert signature.signers[0].contentType == TstInfo
  doAssert cfOtherContentType notin signature.signers[0].faults
  doAssert signature.signers[1].contentType == DataOid
  doAssert signature.signers[1].faults == {cfOtherContentType}

block byKeyId:
  var parts = initSignerParts()
  parts.id = tlv(0x80, "key")
  let signer = parts.only
  doAssert signer.faults == {} and signer.id.kind == ciKeyId
  doAssert signer.id.keyId == "key"

block severalSigners:
  doAssert initSignatureParts().written.parsed.signers.len == 0
  var second = initSignerParts()
  second.signature = tlv(0x04, "second")
  let both = initSignatureParts(good, second.written).written.parsed
  doAssert both.signers.mapIt(it.signature) == @["signature", "second"]

block damagedSigners:
  # Each one stands ahead of a sound signer, which is read all the same.
  proc damaged(signer: string): CmsSigner =
    let signature = initSignatureParts(signer, good).written.parsed
    doAssert signature.signers.len == 2 and signature.signers[1].faults == {}
    result = signature.signers[0]
    doAssert result.faults == {cfDamaged}, $result.faults

  doAssert tlv(0x30).damaged.id.kind == ciUnknown
  discard damaged(tlv(0x31, good.substr(2)))
  discard damaged(hex"04 01 41")
  var parts = initSignerParts()
  for serial in [hex"02 00", tlv(0x22, hex"02 01 05"), hex"02 01 05 05 00"]:
    parts.id = tlv(0x30, Issuer, serial)
    let signer = parts.written.damaged
    doAssert signer.version == 1 and signer.id.kind == ciUnknown
  parts = initSignerParts()
  parts.digest = tlv(0x30, oid(Sha256Oid), Null, Null)
  doAssert parts.written.damaged.digest.oid == ""
  # What stands beside damaged attributes is there.
  for bad in [
    Null,
    tlv(0x31, oid(DataOid), tlv(0x31)),
    tlv(0x30, oid(DataOid)),
    tlv(0x30, oid(DataOid), tlv(0x31), Null),
    tlv(0x30, oid(DataOid), tlv(0x30)),
  ]:
    parts = initSignerParts()
    parts.signed = tlv(0xa0, bad)
    var signer = parts.written.damaged
    doAssert signer.signature == "signature" and
      signer.signedAttributes == tlv(0x31, bad)
    parts = initSignerParts()
    parts.unsigned = tlv(0xa1, bad)
    signer = parts.written.damaged
    doAssert signer.messageDigest == some(Digest)
  parts = initSignerParts()
  parts.unsigned = Null
  doAssert parts.written.damaged.messageDigest.isSome

block noSignedAttributes:
  var parts = initSignerParts()
  parts.signed = ""
  let signer = parts.only
  doAssert signer.faults == {} and signer.signedAttributes == ""
  doAssert signer.contentType == "" and signer.messageDigest.isNone
  # None in the list is something else.
  parts.signed = tlv(0xa0)
  doAssert parts.only.faults == {cfAttributeMissing}
  doAssert parts.only.signedAttributes == tlv(0x31)

block bytesToHash:
  var parts = initSignerParts()
  parts.signed = endless(0xa0, goodAttributes())
  doAssert parts.only.signedAttributes == tlv(0x31, goodAttributes())
  doAssert parts.only.faults == {}
  # The length takes one byte more from 128 and from 256 on, and all these pass both.
  for size in 0 .. 200:
    let attributes = goodAttributes() & attribute("1.2.3", tlv(0x04, 'x'.repeat(size)))
    let signer = withSigned(attributes)
    doAssert signer.signedAttributes == tlv(0x31, attributes), $size

block orderOfAttributes:
  let attributes = goodAttributes()
  let backwards = @[attributes[2], attributes[1], attributes[0]]
  let signer = withSigned(backwards)
  doAssert signer.faults == {cfAttributesNotDer}
  doAssert signer.signedAttributes == tlv(0x31, backwards)
  doAssert signer.messageDigest == some(Digest)

  proc withFirst(contentType: string): set[CmsFault] =
    withSigned(contentType, attributes[1], attributes[2]).faults

  let (kind, value) = (oid(ContentTypeOid), oid(DataOid))
  doAssert withFirst(tlv(0x30, kind, tlv(0x31, value))) == {}
  doAssert withFirst(endless(0x30, kind, tlv(0x31, value))) == {cfAttributesNotDer}
  doAssert withFirst(tlv(0x30, kind, endless(0x31, value))) == {cfAttributesNotDer}
  let longKind = "\x06\x81" & kind.substr(1)
  doAssert withFirst(tlv(0x30, longKind, tlv(0x31, value))) == {cfAttributesNotDer}
  # The values of an attribute have an order too.
  let two = attribute("1.2.3", hex"04 01 41", hex"04 01 42")
  let turned = attribute("1.2.3", hex"04 01 42", hex"04 01 41")
  doAssert withSigned(two & attributes).faults == {}
  doAssert withSigned(turned & attributes).faults == {cfAttributesNotDer}

block oddAttributes:
  let attributes = goodAttributes()
  let (kind, time, digest) = (attributes[0], attributes[1], attributes[2])
  doAssert withSigned(time, digest).faults == {cfAttributeMissing}
  doAssert withSigned(kind, time).faults == {cfAttributeMissing}
  doAssert withSigned(kind, digest).faults == {}
  doAssert withSigned(kind, digest).signingTime.isNone

  let twice = withSigned(kind, time, digest, digest)
  doAssert twice.faults == {cfAttributeRepeated} and twice.messageDigest.isNone
  for values in [@[], @[tlv(0x04, Digest), tlv(0x04, Digest)]]:
    let signer = withSigned(attribute(MessageDigestOid, values), kind, time)
    doAssert signer.faults - {cfAttributesNotDer} == {cfAttributeValues}
    doAssert signer.messageDigest.isNone
  let text = withSigned(kind, time, attribute(MessageDigestOid, tlv(0x0c, Digest)))
  doAssert text.faults == {cfAttributeKind} and text.messageDigest.isNone
  let parts = withSigned(kind, attribute(MessageDigestOid, tlv(0x24, Null)))
  doAssert parts.faults - {cfAttributesNotDer} == {cfAttributeKind}
  doAssert parts.messageDigest.isNone
  let cut = withSigned(attribute(ContentTypeOid, hex"06 01 80"), time, digest)
  doAssert cut.faults == {cfAttributeKind} and cut.contentType == ""
  # A number of more than 64 bits is that of an attribute nobody looks for.
  let unknown = tlv(0x30, hex"06 0b 69 ff ff ff ff ff ff ff ff ff 7f", tlv(0x31, Null))
  doAssert withSigned(kind, unknown, time, digest).faults - {cfAttributesNotDer} == {}

block signingTimes:
  proc withTime(value: string): CmsSigner =
    let attributes = goodAttributes()
    withSigned(attributes[0], attribute(SigningTimeOid, value), attributes[2])

  let long = tlv(0x18, "20261224101112Z").withTime
  doAssert long.faults == {} and long.signingTime == sound.parsed.signers[0].signingTime
  let month99 = tlv(0x17, "269924101112Z").withTime
  doAssert month99.faults == {cfTime} and month99.signingTime.isNone
  doAssert month99.messageDigest == some(Digest)
  let text = tlv(0x0c, "261224101112Z").withTime
  doAssert text.faults == {cfAttributeKind} and text.signingTime.isNone

block signingCertificates:
  proc withOwn(first, second: string): CmsSigner =
    result = withSigned(
      goodAttributes() &
        @[
          attribute(SigningCertificateOid, first),
          attribute(SigningCertificateV2Oid, second),
        ]
    )
    result.faults.excl cfAttributesNotDer

  let one = 'a'.repeat(20)
  let two = 'b'.repeat(48)
  let both = withOwn(ownCertificate("", one), ownCertificate(algorithm(Sha384Oid), two))
  doAssert both.faults == {}
  doAssert both.signingCertificate.get.hash == one
  doAssert both.signingCertificate.get.digest.hash == chSha1
  doAssert both.signingCertificateV2.get.hash == two
  doAssert both.signingCertificateV2.get.digest.hash == chSha384
  # SHA-256 when none is named, and a hash that is not known.
  let plain = withOwn(ownCertificate("", one), ownCertificate("", Digest))
  doAssert plain.signingCertificateV2.get.digest ==
    CmsDigest(hash: chSha256, oid: Sha256Oid)
  let other = withOwn(ownCertificate("", one), ownCertificate(algorithm("1.2.3"), two))
  doAssert other.faults == {cfUnknownAlgorithm}
  doAssert other.signingCertificateV2.get.digest.oid == "1.2.3"
  # The first version cannot name a hash.
  let named =
    withOwn(ownCertificate(algorithm(Sha1Oid), one), ownCertificate("", Digest))
  doAssert named.faults == {cfAttributeKind} and named.signingCertificate.isNone
  doAssert named.signingCertificateV2.isSome
  let empty = withOwn(ownCertificate("", one), tlv(0x30, tlv(0x30)))
  doAssert empty.faults == {cfAttributeKind} and empty.signingCertificateV2.isNone

block timestamps:
  let (a, b) = (tlv(0x30, "token"), tlv(0x30, "other"))
  var signer = initSignerParts()
  signer.unsigned = tlv(
    0xa1,
    attribute("1.2.3", Null),
    attribute(TimestampOid, a),
    attribute(TimestampOid, b),
  )
  let data = initSignatureParts(signer.written).written
  let read = data.parsed.signers[0]
  doAssert read.faults == {}
  doAssert read.timestamps.mapIt(data.at(it)) == @[a, b]
  signer.unsigned = tlv(0xa1, attribute(TimestampOid, Null))
  doAssert signer.only.faults == {cfAttributeKind} and signer.only.timestamps.len == 0
  signer.unsigned = tlv(0xa1, attribute(TimestampOid, a, b))
  doAssert signer.only.faults == {cfAttributeValues}
  # Only an unsigned one counts.
  doAssert withSigned(goodAttributes() & attribute(TimestampOid, a)).timestamps.len == 0

block pss:
  let full = withAlgorithm(algorithm(PssOid, pssParameters(Sha256Oid, Sha512Oid, 32)))
  doAssert full.faults == {} and full.algorithm.scheme == csRsaPss
  doAssert full.algorithm.digest.hash == chSha256
  doAssert full.algorithm.maskDigest.hash == chSha512
  doAssert full.algorithm.saltLen == 32
  # Parameters that leave everything out mean SHA-1. That is not so without parameters.
  let short = withAlgorithm(algorithm(PssOid, tlv(0x30)), Sha1Oid)
  doAssert short.faults == {} and short.algorithm.saltLen == 20
  doAssert short.algorithm.digest.hash == chSha1
  doAssert short.algorithm.maskDigest.hash == chSha1
  doAssert withAlgorithm(algorithm(PssOid, tlv(0x30))).faults == {cfOtherHash}
  let unknown = algorithm(PssOid, pssParameters(Sha256Oid, "1.2.3", 32))
  doAssert withAlgorithm(unknown).faults == {cfUnknownAlgorithm}
  let odd = algorithm(PssOid, pssParameters("1.2.3", Sha256Oid, 32))
  doAssert withAlgorithm(odd).faults == {cfUnknownAlgorithm, cfOtherHash}
  doAssert withAlgorithm(algorithm(PssOid, tlv(0x30, hex"a3 03 02 01 01")), Sha1Oid).faults ==
    {}

  for bad in [
    "", # None at all.
    Null,
    tlv(0x31),
    tlv(0x30, hex"a2 03 02 01 ff"), # A salt of -1 bytes.
    tlv(0x30, hex"a3 03 02 01 02"), # An unknown trailer.
    tlv(0x30, tlv(0xa1, algorithm(Mgf1Oid))),
    tlv(0x30, tlv(0xa1, algorithm("1.2.3", algorithm(Sha1Oid)))),
    tlv(0x30, tlv(0xa0, algorithm(Sha256Oid, tlv(0x30)))),
    tlv(0x30, tlv(0xa0, algorithm(Sha256Oid), Null)),
    tlv(0x30, Null),
  ]:
    let signer = withAlgorithm(algorithm(PssOid, bad))
    doAssert signer.faults == {cfParameters}, $signer.faults
    doAssert signer.algorithm == CmsSignatureAlgorithm(scheme: csRsaPss, oid: PssOid)
    doAssert signer.signature == "signature" and signer.messageDigest.isSome

block algorithms:
  doAssert withAlgorithm(algorithm(RsaOid)).faults == {}
  let known = [
    ("1.2.840.113549.1.1.5", Sha1Oid, csRsaPkcs1),
    ("1.2.840.113549.1.1.14", "2.16.840.1.101.3.4.2.4", csRsaPkcs1),
    ("1.2.840.113549.1.1.11", Sha256Oid, csRsaPkcs1),
    ("1.2.840.113549.1.1.12", Sha384Oid, csRsaPkcs1),
    ("1.2.840.113549.1.1.13", Sha512Oid, csRsaPkcs1),
    ("1.2.840.10045.4.1", Sha1Oid, csEcdsa),
    ("1.2.840.10045.4.3.1", "2.16.840.1.101.3.4.2.4", csEcdsa),
    ("1.2.840.10045.4.3.2", Sha256Oid, csEcdsa),
    ("1.2.840.10045.4.3.3", Sha384Oid, csEcdsa),
    ("1.2.840.10045.4.3.4", Sha512Oid, csEcdsa),
  ]
  for (number, digest, scheme) in known:
    let signer = withAlgorithm(algorithm(number), digest)
    doAssert signer.faults == {}, number & " " & $signer.faults
    doAssert signer.algorithm.scheme == scheme and signer.algorithm.oid == number
    doAssert signer.algorithm.digest == signer.digest and signer.digest.oid == digest
    doAssert signer.digest.hash != chUnknown
  let otherHash = withAlgorithm(algorithm("1.2.840.113549.1.1.5", Null))
  doAssert otherHash.faults == {cfOtherHash}
  doAssert otherHash.algorithm.digest.hash == chSha1
  let ed25519 = withAlgorithm(algorithm("1.3.101.112"))
  doAssert ed25519.faults == {cfUnknownAlgorithm}
  doAssert ed25519.algorithm == CmsSignatureAlgorithm(oid: "1.3.101.112")
  let odd = withAlgorithm(algorithm(RsaOid, tlv(0x30)))
  doAssert odd.faults == {cfParameters} and odd.algorithm.scheme == csRsaPkcs1

block digestAlgorithms:
  var parts = initSignerParts()
  parts.digest = algorithm(Sha256Oid)
  doAssert parts.only.faults == {}
  parts.digest = algorithm(Sha256Oid, hex"02 01 01")
  doAssert parts.only.faults == {cfParameters}
  doAssert parts.only.digest.hash == chSha256
  let unknown = withAlgorithm(algorithm(RsaOid), "1.3.36.3.2.1")
  doAssert unknown.faults == {cfUnknownAlgorithm}
  doAssert unknown.digest == CmsDigest(oid: "1.3.36.3.2.1")

block limits:
  var bare = initSignerParts()
  bare.signed = ""
  let signers = bare.written.repeat(100)
  doAssert initSignatureParts(signers).written.parsed.signers.len == 100
  limited("maxSigners", initSignatureParts(signers, bare.written).written.parsed)

  var parts = initSignatureParts(good)
  # Those of other kinds count too.
  let certificates = tlv(0x30, "c").repeat(99) & tlv(0xa1, "c")
  parts.certificates = tlv(0xa0, certificates)
  doAssert parts.written.parsed.certificates.len == 99
  parts.certificates = tlv(0xa0, certificates, tlv(0x30, "c"))
  limited("maxCertificates", parts.written.parsed)

  # The attributes of all signers count together, signed or not.
  bare.unsigned = tlv(0xa1, attribute("1.2.3").repeat(499))
  var second = initSignerParts()
  second.unsigned = tlv(0xa1, attribute("1.2.3").repeat(498))
  doAssert initSignatureParts(bare.written, second.written).written.parsed.signers.len ==
    2
  second.unsigned = tlv(0xa1, attribute("1.2.3").repeat(499))
  limited(
    "maxAttributes", initSignatureParts(bare.written, second.written).written.parsed
  )
  limited("maxAttributes", sound.parsed(PdfLimits(maxAttributes: 2)))
  doAssert sound.parsed(PdfLimits(maxAttributes: 3)).signers.len == 1
  limited("maxDepth", sound.parsed(PdfLimits(maxDepth: 7)))

block fuzzTwin:
  # The checks of the fuzz target: whole seeds, cut ones and ones with changed bytes.
  var rng = initRand(23)
  for seed in cmsSeeds():
    doAssert seed.parsed.signers.allIt(it.faults - {cfAttributesNotDer} == {})
    checkCms(seed)
    for size in 0 ..< seed.len:
      checkCms(seed.substr(0, size - 1))
    for _ in 1 .. 2000:
      var changed = seed
      for _ in 0 .. rng.rand(2):
        changed[rng.rand(changed.high)] = rng.rand(char)
      checkCms(changed)

# What openssl shows

proc run(tool: string, args: openArray[string]): string =
  let (output, code) = execCmdEx(quoteShellCommand(@[tool] & @args))
  doAssert code == 0, args[0] & " failed:\n" & output
  result = output

proc after(shown, label: string): string =
  ## What `shown` holds from the end of this label on, which must be there.
  let at = shown.find(label)
  doAssert at >= 0, "openssl shows no '" & label & "' in\n" & shown
  result = shown.substr(at + label.len)

proc dumpAfter(shown, label: string): string =
  ## The bytes in the lines like "  000f - 13 70-10 a5   .p.." after the line with a label.
  result = ""
  var lines = shown.after(label).splitLines
  lines.delete 0
  var inside = true
  for line in lines:
    let parts = line.split(" - ", maxsplit = 1)
    inside = inside and parts.len == 2
    if inside:
      # The text beside them stands three places behind the last byte.
      let hex = parts[1].split("   ")[0]
      result.add parseHexStr(hex.multiReplace((" ", ""), ("-", "")))

proc numberAfter(shown, label: string): string =
  ## The OID in brackets on the first line after a label that has one.
  shown.after(label).after("(").split(')')[0]

proc compare(signer: CmsSigner, data, shown: string) =
  ## `shown` begins with this signer.
  doAssert shown.after("version: ").splitLines[0] == $signer.version
  if signer.id.kind == ciKeyId:
    doAssert shown.dumpAfter("subjectKeyIdentifier:") == signer.id.keyId
  else:
    let serial = shown.after("serialNumber: 0x").splitLines[0]
    let ours = data.at(signer.id.serial).toHex.strip(trailing = false, chars = {'0'})
    doAssert ours == serial.strip(trailing = false, chars = {'0'})
  doAssert shown.numberAfter("digestAlgorithm:") == signer.digest.oid
  doAssert shown.numberAfter("signatureAlgorithm:") == signer.algorithm.oid
  doAssert shown.dumpAfter("signature:") == signer.signature
  if signer.signedAttributes.len > 0:
    doAssert shown.dumpAfter("OCTET STRING:") == signer.messageDigest.get
    let time = signer.signingTime.get.utc.format("MMM d HH:mm:ss yyyy")
    let theirs = shown.after("UTCTIME:").splitLines[0].splitWhitespace
    doAssert theirs[0 .. 3].join(" ") == time

proc compareAll(tool: string) =
  let dir = createTempDir("nimPDFio", "cms")
  defer:
    removeDir(dir)
  let (config, message) = (dir / "openssl.cnf", dir / "message.txt")
  writeFile(message, "signed bytes\n\0".repeat(100))
  # Its own settings, since a machine can lack the usual file.
  writeFile(
    config,
    "[req]\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\n[ext]\n" &
      "keyUsage=critical,digitalSignature\nsubjectKeyIdentifier=hash\n",
  )
  for (name, kind) in [("rsa", "rsa:2048"), ("ec", "ec")]:
    var args = @[
      "req",
      "-x509",
      "-newkey",
      kind,
      "-nodes",
      "-days",
      "30",
      "-config",
      config,
      "-subj",
      "/O=Example/CN=" & name,
      "-keyout",
      dir / name & ".key",
      "-out",
      dir / name & ".pem",
    ]
    if name == "ec":
      args.add ["-pkeyopt", "ec_paramgen_curve:prime256v1"]
    discard tool.run(args)

  proc by(name: string): seq[string] =
    @["-signer", dir / name & ".pem", "-inkey", dir / name & ".key"]

  proc signed(options: varargs[string]): string =
    let path = dir / "signature.der"
    discard tool.run(
      @["cms", "-sign", "-binary", "-outform", "DER", "-in", message, "-out", path] &
        @options
    )
    result = readFile(path)
    let shown = tool.run ["cms", "-cmsout", "-print", "-inform", "DER", "-in", path]
    let signature = result.parsed
    var rest = shown.after("signerInfos:")
    doAssert rest.count("signatureAlgorithm:") == signature.signers.len
    for signer in signature.signers:
      signer.compare(result, rest)
      rest = rest.after("unsignedAttrs:")

  proc hashed(path, hash: string): string =
    let output = path & ".hash"
    discard tool.run ["dgst", "-" & hash, "-binary", "-out", output, path]
    result = readFile(output)

  proc isBy(signer: CmsSigner, name, hash: string): bool =
    ## Whether the signature is over the bytes to hash, by the key with this name.
    let (key, bytes, value) = (dir / "public.pem", dir / "bytes", dir / "value")
    discard tool.run ["pkey", "-in", dir / name & ".key", "-pubout", "-out", key]
    writeFile(bytes, signer.signedAttributes)
    writeFile(value, signer.signature)
    let output =
      tool.run ["dgst", "-" & hash, "-verify", key, "-signature", value, bytes]
    result = "Verified OK" in output

  block detached:
    let data = signed(@["-md", "sha256"] & by("rsa")) & '\0'.repeat(200)
    let signature = data.parsed
    doAssert signature.content.isNone and signature.trailing == 0
    let signer = signature.signers[0]
    doAssert signature.signers.len == 1 and signer.faults == {}
    doAssert signer.digest.hash == chSha256 and signer.algorithm.scheme == csRsaPkcs1
    doAssert signer.messageDigest.get.len == 32
    doAssert signer.messageDigest.get == message.hashed("sha256")
    doAssert signer.isBy("rsa", "sha256")
    let certificate = dir / "rsa.der"
    discard
      tool.run ["x509", "-in", dir / "rsa.pem", "-outform", "DER", "-out", certificate]
    doAssert signature.certificates.mapIt(data.at(it)) == @[readFile(certificate)]

  block contentInside:
    let data = signed(
      @["-md", "sha384", "-nodetach", "-keyid", "-cades"] & by("rsa") &
        @["-keyopt", "rsa_padding_mode:pss"]
    )
    let signature = data.parsed
    let signer = signature.signers[0]
    doAssert signature.content.get.readBytes(data.bytes) == readFile(message)
    doAssert signer.faults == {} and signer.id.kind == ciKeyId
    doAssert signer.algorithm.scheme == csRsaPss
    doAssert signer.algorithm.digest.hash == chSha384
    doAssert signer.algorithm.maskDigest.hash == chSha384
    let own = signer.signingCertificateV2.get
    doAssert own.digest.hash == chSha384
    doAssert own.hash == hashed(dir / "rsa.der", "sha384")

  block twoSigners:
    let data = signed(
      @["-md", "sha256", "-nodetach", "-stream", "-indef", "-noattr"] & by("rsa") &
        by("ec")
    )
    let signature = data.parsed
    doAssert signature.content.get.readBytes(data.bytes) == readFile(message)
    doAssert signature.signers.len == 2 and signature.certificates.len == 2
    var schemes: set[CmsScheme] = {}
    for signer in signature.signers:
      doAssert signer.faults == {} and signer.signedAttributes == ""
      schemes.incl signer.algorithm.scheme
    doAssert schemes == {csRsaPkcs1, csEcdsa}

block headersInside:
  # The header of a value, and of any value inside one, written longer than it need be, with an
  # unknown length or in parts. Each has a twin of the same size in DER, so the order is not it.
  # Broke the walk of those headers: every fault row below named nothing, and the rows that must
  # stay without the fault already passed.
  let attributes = goodAttributes()
  let (kind, time) = (attributes[0], attributes[1])
  proc faultsWith(last: string): set[CmsFault] =
    withSigned(kind, time, last).faults

  let long = 'd'.repeat(33)
  let own = ownCertificate(algorithm(Sha384Oid), 'h'.repeat(48))
  doAssert faultsWith(attribute(MessageDigestOid, tlv(0x04, long))) == {}
  # A signing time whose length is `81 0D` for `0D`, as openssl writes it. The twin takes the
  # same room in DER, so the order is not the cause; its extra byte is not a time.
  let zulu = "261224101112Z"
  let timeLong = hex"17 81 0D" & zulu
  let timeTwin = tlv(0x17, zulu & "0")
  doAssert timeLong.len == timeTwin.len
  doAssert cfAttributesNotDer notin
    withSigned(kind, attribute(SigningTimeOid, timeTwin), attributes[2]).faults
  let stated = withSigned(kind, attribute(SigningTimeOid, timeLong), attributes[2])
  doAssert stated.faults == {cfAttributesNotDer}
  doAssert stated.signingTime.isSome
  for odd in [
    hex"04 81 20" & Digest,
    tlv(0x24, tlv(0x04, Digest.substr(0, 15)), tlv(0x04, Digest.substr(16))),
    endless(0x24, tlv(0x04, Digest)),
  ]:
    let signer = withSigned(kind, time, attribute(MessageDigestOid, odd))
    doAssert signer.faults == {cfAttributesNotDer}, odd.toHex
    doAssert signer.messageDigest == some(Digest)
  doAssert faultsWith(attribute(SigningCertificateV2Oid, own)) == {cfAttributeMissing}
  for odd in [
    hex"30 81" & own.substr(1),
    endless(0x30, own.substr(2)),
    tlv(
      0x30, tlv(0x30, tlv(0x30, algorithm(Sha384Oid), hex"04 81 30" & 'h'.repeat(48)))
    ),
  ]:
    doAssert odd != own
    doAssert faultsWith(attribute(SigningCertificateV2Oid, odd)) ==
      {cfAttributeMissing, cfAttributesNotDer}, odd.toHex
  # In an attribute that nobody looks for, too.
  doAssert faultsWith(attribute("1.2.3", tlv(0x30, tlv(0x0c, long & "xx")))) ==
    {cfAttributeMissing}
  doAssert faultsWith(attribute("1.2.3", tlv(0x30, hex"0c 81 23" & long & "xx"))) ==
    {cfAttributeMissing, cfAttributesNotDer}
  # What a value says is not a header: a time with "+0000", a truth of 1, a SET backwards.
  doAssert withSigned(
    kind, attribute(SigningTimeOid, tlv(0x17, "261224101112+0000")), attributes[2]
  ).faults == {}
  doAssert faultsWith(
    attribute(
      "1.2.3",
      tlv(
        0x30,
        hex"01 01 01",
        tlv(0x31, hex"02 01 02", hex"02 01 01"),
        tlv(0x04, 'p'.repeat(40)),
      ),
    )
  ) == {cfAttributeMissing}
  # Bytes inside a value that are no values: not DER either.
  doAssert faultsWith(attribute("1.2.3", tlv(0x30, 'p'.repeat(60)))) ==
    {cfAttributeMissing, cfAttributesNotDer}
  # Unsigned attributes are not hashed, and are not looked at.
  var parts = initSignerParts()
  parts.unsigned = tlv(0xa1, attribute("1.2.3", hex"04 81 01" & "x"))
  doAssert parts.only.faults == {}
  # Nested deeper than the limit: refused, as everywhere. Not in the unsigned ones.
  var deep = hex"05 00"
  for _ in 1 .. 70:
    deep = tlv(0x30, deep)
  limited("maxDepth"):
    faultsWith(attribute("1.2.3", deep))
  parts = initSignerParts()
  parts.unsigned = tlv(0xa1, attribute("1.2.3", deep))
  doAssert parts.only.faults == {}

block besideOpenssl:
  let tool = findExe("openssl")
  if tool.len == 0:
    when defined(linux):
      doAssert not existsEnv("CI"), "openssl missing on Linux CI"
    echo "Skipping openssl (not installed)"
  else:
    compareAll(tool)
