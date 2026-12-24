## Checks the reader of certificates: six that openssl made, and what comes of one of them when a
## single part is changed.
##
## Each of these was removed alone, and the block named failed:
## the number of a version, and that extensions need version 3: `versions`; an empty and a
## constructed serial number, 0 and a negative one: `serials`; the kind of text, letter case,
## blanks at the ends and inside: `oneForm`; the length before a text and before a step, the order
## in a SET, a value that is no text, an OID too large to read: `otherForms`; damaged text, and the
## end of a part: `damagedNames`; marks before `,+=\`, and a blank common name: `nameTexts`; a time
## in another zone or without seconds, a fraction, the end of the dates: `times`; an algorithm
## inside that differs, a damaged one, its parameters, an unknown one and one without a hash:
## `algorithms`; damage in a signature: `signatures`; the kind and the end of an extension's value,
## damage kept inside its extension, that only critical and only unused ones are told, that
## policies and other names are known: `critical`; an extension that counts as critical until it
## is read, and its end: `damagedAround`; one that is there twice: `repeatedExtensions`; a negative
## path, the end of the constraints, the kind of a purpose, a usage without its byte:
## `extensionValues`; bytes behind the end: `behindTheEnd`; the kind of every part, the end of each
## level, the numbers of the owners: `notCertificates`.

import std/[assertions, options, random, sequtils, strutils, times]
import checksums/sha2
import nimPDFio/[limits, objects]
import nimPDFio/crypto/[cms, pubkey, x509]
import ./fuzz/fsignx509
import ./makecms except name
import ./makex509

const
  SubjectKeyIdOid = "2.5.29.14"
  KeyUsageOid = "2.5.29.15"
  AlternativeNamesOid = "2.5.29.17"
  BasicConstraintsOid = "2.5.29.19"
  NameConstraintsOid = "2.5.29.30"
  PoliciesOid = "2.5.29.32"
  AuthorityKeyIdOid = "2.5.29.35"
  ExtendedKeyUsageOid = "2.5.29.37"
  PrivateOid = "1.3.6.1.4.1.99999.1"
  HugeOid = hex"06 0c 69 83 ff ff ff ff ff ff ff ff ff 7f"
    ## 2.25 and a number of 72 bits: sound, and too large to read.
  CommonName = "2.5.4.3"
  Utf8 = 0x0c
  Printable = 0x13
  Teletex = 0x14
  Bmp = 0x1e

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc parsed(data: string, limits = PdfLimits()): Certificate =
  data.bytes.parseCertificate(limits)

proc parsed(parts: CertificateParts): Certificate =
  parts.written.parsed

proc at(data: string, place: Slice[int]): string =
  data.substr(place.a, place.b)

proc utcTime(year: int, month: Month, day, hour, minute, second: int): Time =
  dateTime(year, month, day, hour, minute, second, 0, utc()).toTime

template refused(words: string, body: untyped) =
  ## The body raises a syntax error with these words.
  var said = "no error"
  try:
    discard body
  except PdfSyntaxError as e:
    said = e.msg
  doAssert words in said, "expected '" & words & "', got '" & said & "'"

let sound = splitCertificate(Signer)

template changed(part, value: untyped): Certificate =
  ## The certificate `Signer` with one part changed.
  block:
    var parts = sound
    parts.part = value
    parts.parsed

proc withExtensions(list: varargs[string]): Certificate =
  changed(extensions, extensions(list))

# The six

block everyFact:
  let c = Signer.parsed
  doAssert c.faults == {} and c.version == 3 and c.serial == hex"12 67"
  doAssert c.issuer.der == sound.issuer and c.issuer.text == "Test Mid"
  doAssert c.subject.der == sound.subject and c.subject.text == "Zoë Beispiel"
  doAssert c.notBefore == utcTime(2026, mDec, 24, 7, 43, 20)
  doAssert c.notAfter == utcTime(2043, mMay, 29, 7, 43, 20)
  doAssert c.publicKey == sound.key
  doAssert c.basicConstraints.isNone
  doAssert c.keyUsage == some({kuDigitalSignature, kuNonRepudiation})
  doAssert c.extendedKeyUsage == some(@["1.3.6.1.5.5.7.3.4", "1.3.6.1.5.5.7.3.36"])
  doAssert c.subjectKeyId == hex"307C3F109C8ADF7EFD6A56FADB49816C67FA92E0"
  doAssert c.authorityKeyId == Mid.parsed.subjectKeyId
  doAssert c.unhandledCritical.len == 0
  let digest = CmsDigest(hash: chSha256, oid: Sha256Oid)
  doAssert c.algorithm ==
    CmsSignatureAlgorithm(
      scheme: csRsaPkcs1, oid: "1.2.840.113549.1.1.11", digest: digest
    )
  doAssert c.signature.len == 128 and Signer.endsWith(c.signature)

block theOthers:
  let (root, mid, pss) = (Root.parsed, Mid.parsed, Pss.parsed)
  doAssert root.faults == {} and mid.faults == {} and pss.faults == {}
  doAssert root.basicConstraints == some(BasicConstraints(isCa: true, maxPath: some(1)))
  doAssert root.keyUsage == some({kuCertSign, kuCrlSign})
  doAssert root.subject == root.issuer and mid.issuer == root.subject
  doAssert root.authorityKeyId == "" and root.extendedKeyUsage.isNone
  doAssert root.algorithm.scheme == csEcdsa and root.algorithm.digest.hash == chSha256
  doAssert mid.serial == hex"00f1e2d3c4b5a6978877665544332211"
  doAssert mid.basicConstraints == some(BasicConstraints(isCa: true, maxPath: some(0)))
  doAssert mid.unhandledCritical.len == 0, "critical policies are understood"
  doAssert pss.basicConstraints == some(BasicConstraints())
  doAssert pss.keyUsage == some({kuKeyAgreement, kuEncipherOnly, kuDecipherOnly})
  doAssert pss.algorithm.scheme == csRsaPss and pss.algorithm.saltLen == 20
  doAssert pss.algorithm.digest.hash == chSha384
  doAssert pss.algorithm.maskDigest.hash == chSha384
  doAssert pss.subject.text == "O=Invented Test Works, OU=No Common Name"

  let (old, late) = (Old.parsed, Late.parsed)
  doAssert old.faults == {} and old.version == 1
  doAssert old.basicConstraints.isNone and old.keyUsage.isNone
  doAssert late.faults == {xfSerial} and late.serial == "\xfb"
  doAssert late.notAfter == utcTime(2081, mSep, 26, 7, 43, 20)
  doAssert late.unhandledCritical == @[NameConstraintsOid, PrivateOid]

block signedPart:
  # The key of each issuer finds the signature right over the bytes that `signed` names.
  proc isSignedBy(certificate, issuer: string): bool =
    let c = certificate.parsed
    let key = readPublicKey(issuer.parsed.publicKey.bytes)
    let is384 = c.algorithm.digest.hash == chSha384
    var state = initSha_256()
    state.update(certificate.at(c.signed))
    var digest = $state.digest
    var kind = dkSha256
    if is384:
      var longer = initSha_384()
      longer.update(certificate.at(c.signed))
      digest = $longer.digest
      kind = dkSha384
    digest = parseHexStr(digest)
    result =
      case c.algorithm.scheme
      of csRsaPkcs1:
        key.verifyPkcs1(kind, digest.bytes, c.signature.bytes)
      of csRsaPss:
        key.verifyPss(kind, kind, c.algorithm.saltLen, digest.bytes, c.signature.bytes)
      of csEcdsa:
        key.verifyEcdsa(kind, digest.bytes, c.signature.bytes)
      of csUnknown:
        false

  for (certificate, issuer) in [
    (Root, Root), (Mid, Root), (Signer, Mid), (Pss, Pss), (Old, Old), (Late, Root)
  ]:
    doAssert certificate.isSignedBy(issuer), certificate.parsed.subject.text
  doAssert not Signer.isSignedBy(Pss)

# One part changed

block versions:
  doAssert sound.written == Signer
  for (number, version) in [
    ("\0", 1),
    ("\1", 2),
    ("\2", 3),
    ("\3", 0),
    ("\xff", 0),
    ("", 0),
    ("\0\2", 0),
    ('\1'.repeat(9), 0),
  ]:
    var parts = sound
    parts.version = tlv(0xa0, tlv(0x02, number))
    parts.extensions = ""
    let bare = parts.parsed
    doAssert bare.version == version, number.toHex
    doAssert bare.faults == (if version == 0: {xfVersion} else: {}), number.toHex
    # Extensions need version 3, and are read below it too.
    parts.extensions = sound.extensions
    let full = parts.parsed
    doAssert full.faults == (if version == 3: {} else: {xfVersion}), number.toHex
    doAssert full.keyUsage == some({kuDigitalSignature, kuNonRepudiation})
  let unwritten = changed(version, "")
  doAssert unwritten.version == 1 and unwritten.faults == {xfVersion}

block serials:
  for (content, faults) in [
    ("\x01", {}),
    ("\x00\x80", {}),
    ('\x7f'.repeat(30), {}),
    ("\x00", {xfSerial}),
    ("\x00\x00", {xfSerial}),
    ("\xfb", {xfSerial}),
    ("\x80\x00", {xfSerial}),
  ]:
    let c = changed(serial, tlv(0x02, content))
    doAssert c.serial == content and c.faults == faults, content.toHex
  refused("a damaged serial number", changed(serial, hex"02 00"))
  refused("a damaged serial number", changed(serial, hex"22 03 02 01 01"))

proc subject(parts: varargs[string]): CertificateName =
  let c = changed(subject, name(parts))
  doAssert c.faults == {}
  result = c.subject

proc common(lead: int, value: string): CertificateName =
  subject(namePart(CommonName, lead, value))

block oneForm:
  let plain = common(Utf8, "Zoe Test")
  for other in [
    common(Printable, "Zoe Test"),
    common(Teletex, "Zoe Test"),
    common(0x16, "Zoe Test"),
    common(Bmp, "\0Z\0o\0e\0 \0T\0e\0s\0t"),
    common(Utf8, "ZOE test"),
    common(Utf8, "  Zoe Test "),
    common(Utf8, "Zoe \t  Test"),
  ]:
    doAssert other.form == plain.form, other.text
    doAssert other.der != plain.der
  # Letters past ASCII, too.
  let umlaut = common(Utf8, "ZOË").form
  doAssert common(Utf8, "zoë").form == umlaut
  doAssert common(Teletex, "Zo\xeb").form == umlaut
  doAssert common(Bmp, "\0z\0o\0\xeb").form == umlaut
  for other in ["ZoeTest", "Zoe Tes", "Zoe Tést", ""]:
    doAssert common(Utf8, other).form != plain.form, other
  doAssert subject(namePart("2.5.4.10", Utf8, "Zoe Test")).form != plain.form

block otherForms:
  # What one name says in two parts, no other name says in one.
  let (a, b) = (namePart(CommonName, Utf8, "a"), namePart("2.5.4.10", Utf8, "b"))
  let steps = subject(a, b)
  doAssert subject(b, a).form != steps.form
  let together = subject(a & b)
  doAssert together.form != steps.form
  doAssert subject(b & a).form == together.form, "the order in a SET says nothing"
  doAssert subject(a).form != subject(a, a).form
  # Nor one whose text looks like the next part.
  let (c, d) = (namePart("1.2.3", Utf8, "c"), namePart("1.2.4", Utf8, "d"))
  let disguised = subject(namePart("1.2.3", Utf8, "c2:*\x04text1:d"))
  doAssert disguised.form != subject(c & d).form
  doAssert subject(namePart("1.2.3", Utf8, "c2:*\x04textd")).form != subject(c & d).form
  # Kinds that are no text count as they are written, and are not damaged.
  let number = subject(namePart(CommonName, 0x02, "a"))
  doAssert number.form != subject(a).form and number.text == "CN=#020161"
  doAssert subject(tlv(0x30, HugeOid, tlv(Utf8, "a"))).text == "?=a"

block damagedNames:
  for (lead, value) in [(Utf8, "\xeb"), (Printable, "\xeb"), (Bmp, "\0a\0")]:
    let part = namePart(CommonName, lead, value)
    for c in [changed(subject, name(part)), changed(issuer, name(part))]:
      doAssert c.faults == {xfName}, value.toHex
    let text = changed(subject, name(part)).subject.text
    doAssert text == "CN=#" & tlv(lead, value).toHex
  for odd in [
    tlv(0x31),
    tlv(0x30, tlv(0x30)),
    tlv(0x30, tlv(0x31, tlv(0x31))),
    name(tlv(0x30, oid(CommonName))),
    name(tlv(0x30, tlv(Utf8, "a"), tlv(Utf8, "a"))),
    name(tlv(0x30, oid(CommonName), tlv(Utf8, "a"), tlv(Utf8, "a"))),
  ]:
    doAssertRaises PdfSyntaxError:
      discard changed(subject, odd)
    doAssertRaises PdfSyntaxError:
      discard changed(issuer, odd)

block nameTexts:
  let (country, works) =
    (namePart("2.5.4.6", Printable, "ZZ"), namePart("2.5.4.10", Utf8, "A, B=C+D\\"))
  doAssert subject(country, works).text == "C=ZZ, O=A\\, B\\=C\\+D\\\\"
  doAssert subject(country & works).text == "C=ZZ+O=A\\, B\\=C\\+D\\\\"
  let (first, last) =
    (namePart(CommonName, Utf8, "first"), namePart(CommonName, Utf8, "last"))
  doAssert subject(first, works, last, country).text == "last"
  doAssert subject(country, namePart(CommonName, Utf8, " ")).text == "C=ZZ, CN= "
  doAssert subject(namePart("1.2.3", Utf8, "x")).text == "1.2.3=x"
  # An empty name is no fault.
  let nobody = subject()
  doAssert nobody == CertificateName(der: hex"30 00")
  doAssert Late.parsed.subject == nobody

proc until(date: string): Certificate =
  changed(dates, tlv(0x30, tlv(0x17, "261224101112Z"), date))

block times:
  for (date, year) in [
    (tlv(0x17, "490101000000Z"), 2049),
    (tlv(0x17, "500101000000Z"), 1950),
    (tlv(0x18, "20340101000000Z"), 2034),
    (tlv(0x18, "99990101000000Z"), 9999),
  ]:
    let c = until(date)
    doAssert c.faults == {} and c.notAfter == utcTime(year, mJan, 1, 0, 0, 0)
    # Before the start: both as they stand.
    doAssert c.notBefore == utcTime(2026, mDec, 24, 10, 11, 12)
  let plain = utcTime(2034, mJan, 1, 0, 0, 0)
  for (date, time) in [
    (tlv(0x18, "20340101000000.5Z"), plain + initDuration(milliseconds = 500)),
    (tlv(0x18, "20340101000000+0100"), plain - initDuration(hours = 1)),
    (tlv(0x17, "340101000000+0100"), plain - initDuration(hours = 1)),
    (tlv(0x17, "3401010000Z"), plain),
    (tlv(0x18, "203401010000Z"), plain),
  ]:
    let c = until(date)
    doAssert c.faults == {xfTime} and c.notAfter == time, date
    let swapped = changed(dates, tlv(0x30, date, tlv(0x17, "490101000000Z")))
    doAssert swapped.faults == {xfTime} and swapped.notBefore == time, date
  refused("a damaged time", until(tlv(0x17, "341301000000Z")))
  refused("a damaged time", until(tlv(0x18, "20340101000000")))
  refused("expected a time", until(tlv(0x04, "490101000000Z")))
  refused("after the last value"):
    until(tlv(0x17, "490101000000Z") & tlv(0x17, "490101000000Z"))

proc signedWith(algorithm: string): Certificate =
  ## With the same algorithm in both places.
  var parts = sound
  parts.inside = algorithm
  parts.algorithm = algorithm
  result = parts.parsed

block algorithms:
  const Sha256Rsa = "1.2.840.113549.1.1.11"
  doAssert algorithm(Sha256Rsa, Null).signedWith.faults == {}
  doAssert algorithm(Sha256Rsa).signedWith.faults == {}
  # The one beside the signature counts.
  let outside = changed(algorithm, algorithm("1.2.840.113549.1.1.12", Null))
  doAssert outside.faults == {xfOtherAlgorithm}
  doAssert outside.algorithm.digest.hash == chSha384
  doAssert changed(inside, algorithm(Sha256Rsa)).faults == {xfOtherAlgorithm}

  const Md5Rsa = "1.2.840.113549.1.1.4"
  let weak = algorithm(Md5Rsa, Null).signedWith
  doAssert weak.faults == {xfUnknownAlgorithm} and weak.algorithm.oid == Md5Rsa
  doAssert algorithm(RsaOid, Null).signedWith.faults == {xfUnknownAlgorithm}
  doAssert tlv(0x30, HugeOid).signedWith.faults == {xfUnknownAlgorithm}
  doAssert tlv(0x30).signedWith.faults == {xfUnknownAlgorithm}
  doAssert algorithm(Sha256Rsa, tlv(0x04)).signedWith.faults == {xfParameters}
  doAssert algorithm(PssOid).signedWith.faults == {xfParameters}
  let salted = algorithm(PssOid, pssParameters(Sha512Oid, Sha256Oid, 7)).signedWith
  doAssert salted.faults == {} and salted.algorithm.saltLen == 7
  doAssert salted.algorithm.digest.hash == chSha512
  doAssert salted.algorithm.maskDigest.hash == chSha256
  let unknownMask = algorithm(PssOid, pssParameters(Sha512Oid, "1.2.3", 7)).signedWith
  doAssert unknownMask.faults == {xfUnknownAlgorithm}

block signatures:
  for odd in [hex"03 00", hex"03 02 01 02", hex"03 02 08 00", hex"23 02 04 00"]:
    let c = changed(signature, odd)
    doAssert c.faults == {xfSignature} and c.signature == "", odd.toHex
  doAssert changed(signature, hex"03 03 00 01 02").signature == "\1\2"

# Extensions

const
  Ca = hex"30 03 01 01 ff"
  Email = tlv(0x30, oid("1.3.6.1.5.5.7.3.4"))

block critical:
  for (number, value) in [
    (SubjectKeyIdOid, tlv(0x04, "key")),
    (KeyUsageOid, hex"03 02 07 80"),
    (AlternativeNamesOid, tlv(0x30, tlv(0x81, "a@b.c"))),
    (BasicConstraintsOid, Ca),
    (PoliciesOid, tlv(0x30, tlv(0x30, oid("1.2.3")))),
    (AuthorityKeyIdOid, tlv(0x30, tlv(0x80, "key"))),
    (ExtendedKeyUsageOid, Email),
  ]:
    # Known: no matter whether it is critical.
    for isCritical in [false, true]:
      let c = withExtensions(extension(number, value, isCritical))
      doAssert c.faults == {} and c.unhandledCritical.len == 0, number
    # Damaged: a value behind it, another kind, and nothing.
    for odd in [value & Null, tlv(0x0c, "x"), ""]:
      let loose = withExtensions(extension(number, odd))
      doAssert loose.faults == {xfExtension}, number & " " & odd.toHex
      doAssert loose.unhandledCritical.len == 0
      let strict = withExtensions(extension(number, odd, critical = true))
      doAssert strict.faults == {xfExtension}, number & " " & odd.toHex
      doAssert strict.unhandledCritical == @[number]
      doAssert strict.keyUsage.isNone and strict.basicConstraints.isNone
      doAssert strict.extendedKeyUsage.isNone
      doAssert strict.subjectKeyId & strict.authorityKeyId == ""
  for number in [NameConstraintsOid, PrivateOid]:
    let loose = withExtensions(extension(number, Null))
    doAssert loose.faults == {} and loose.unhandledCritical.len == 0
    let strict = withExtensions(extension(number, Null, critical = true))
    doAssert strict.faults == {} and strict.unhandledCritical == @[number]
  # One written as not critical is not, and one with an OID that is too large is not damaged.
  let written = tlv(0x30, oid(PrivateOid), hex"01 01 00", tlv(0x04, Null))
  doAssert withExtensions(written).unhandledCritical.len == 0
  let huge = withExtensions(tlv(0x30, HugeOid, hex"01 01 ff", tlv(0x04, Null)))
  doAssert huge.faults == {} and huge.unhandledCritical == @[""]

block damagedAround:
  # Where the damage hides whether an extension is critical, it counts as critical.
  let number = oid(KeyUsageOid)
  let usage = tlv(0x04, hex"03 02 07 80")
  for (odd, unhandled) in [
    (tlv(0x31, number, usage), @[""]),
    (tlv(0x30, usage), @[""]),
    (tlv(0x30, number, hex"01 02 00 00", usage), @[KeyUsageOid]),
    (tlv(0x30, number, hex"01 01 ff"), @[KeyUsageOid]),
    (tlv(0x30, number, hex"01 01 ff", usage, Null), @[KeyUsageOid]),
    (tlv(0x30, number, usage, Null), @[]),
    (tlv(0x30, number), @[]),
  ]:
    let c = withExtensions(odd, extension(ExtendedKeyUsageOid, Email))
    doAssert c.faults == {xfExtension}, odd.toHex
    doAssert c.unhandledCritical == unhandled, odd.toHex
    doAssert c.keyUsage.isNone and c.extendedKeyUsage.isSome
  # A list that cannot be walked.
  refused("longer than", withExtensions(hex"30 05 06"))
  refused("found universal tag 17", changed(extensions, tlv(0xa3, tlv(0x31))))
  refused("after the last value", changed(extensions, tlv(0xa3, tlv(0x30), Null)))

block repeatedExtensions:
  let (one, two) = (hex"03 02 07 80", hex"03 02 06 40")
  let c = withExtensions(
    extension(KeyUsageOid, one),
    extension(ExtendedKeyUsageOid, Email),
    extension(KeyUsageOid, two),
  )
  doAssert c.faults == {xfExtensionRepeated} and c.unhandledCritical.len == 0
  doAssert c.keyUsage == some({kuDigitalSignature}) and c.extendedKeyUsage.isSome
  # A critical one that is not used is told, and a first one that is damaged stays the first.
  let strict = withExtensions(
    extension(KeyUsageOid, "", critical = true),
    extension(KeyUsageOid, two, critical = true),
  )
  doAssert strict.faults == {xfExtension, xfExtensionRepeated}
  doAssert strict.keyUsage.isNone
  doAssert strict.unhandledCritical == @[KeyUsageOid, KeyUsageOid]

block extensionValues:
  proc constraints(value: string): Certificate =
    withExtensions(extension(BasicConstraintsOid, value))

  doAssert constraints(tlv(0x30)).basicConstraints == some(BasicConstraints())
  doAssert constraints(hex"30 06 01 01 ff 02 01 05").basicConstraints ==
    some(BasicConstraints(isCa: true, maxPath: some(5)))
  for odd in [
    hex"30 06 01 01 ff 02 01 ff", # A path of -1.
    tlv(0x30, hex"01 01 ff", tlv(0x02, '\x01'.repeat(9))),
    hex"30 05 01 01 ff 05 00",
  ]:
    let c = constraints(odd)
    doAssert c.faults == {xfExtension} and c.basicConstraints.isNone, odd.toHex

  proc usage(value: string): Certificate =
    withExtensions(extension(KeyUsageOid, value))

  for i, bits in ["80", "40", "20", "10", "08", "04", "02", "01", "0080"]:
    let content = "\0" & parseHexStr(bits)
    doAssert usage(tlv(0x03, content)).keyUsage == some({KeyUsage(i)}), bits
  doAssert usage(hex"03 01 00").keyUsage == some(default(set[KeyUsage]))
  doAssert usage(hex"03 04 00 00 7f ff").keyUsage == some(default(set[KeyUsage]))

  proc purposes(value: string): Certificate =
    withExtensions(extension(ExtendedKeyUsageOid, value))

  # An empty list allows nothing, which is not the same as no list.
  doAssert purposes(tlv(0x30)).extendedKeyUsage == some(newSeq[string]())
  let mixed = purposes(tlv(0x30, HugeOid, oid("2.5.29.37.0")))
  doAssert mixed.extendedKeyUsage == some(@["", "2.5.29.37.0"]) and mixed.faults == {}
  doAssert purposes(tlv(0x30, oid("1.2.3"), Null)).faults == {xfExtension}

  # An issuer named by its own issuer and serial number only.
  let other = tlv(0x30, tlv(0xa1, tlv(0xa4, Issuer)), tlv(0x82, "\1"))
  let named = withExtensions(extension(AuthorityKeyIdOid, other))
  doAssert named.faults == {} and named.authorityKeyId == ""

# The whole

block behindTheEnd:
  for more in ["\n", "\0", Root]:
    var c = parsed(Signer & more)
    doAssert c.faults == {xfTrailing}
    c.faults = {}
    doAssert $c == $Signer.parsed

block notCertificates:
  refused("is missing", "".parsed)
  refused("found universal tag 17", tlv(0x31).parsed)
  for size in 1 ..< Signer.len:
    doAssertRaises PdfSyntaxError:
      discard Signer.substr(0, size - 1).parsed
  # Without each part, and with one too many at each level.
  template needed(part: untyped) =
    doAssertRaises PdfSyntaxError:
      discard changed(part, "")

  needed(serial)
  needed(inside)
  needed(issuer)
  needed(dates)
  needed(subject)
  needed(key)
  needed(algorithm)
  needed(signature)
  # Another kind in the place of a part.
  template wrongKind(part: untyped, lead: char, found: string) =
    refused("found universal tag " & found):
      changed(part, lead & sound.part.substr(1))

  wrongKind(serial, '\x04', "4")
  wrongKind(inside, '\x31', "17")
  wrongKind(issuer, '\x31', "17")
  wrongKind(dates, '\x31', "17")
  wrongKind(subject, '\x31', "17")
  wrongKind(key, '\x31', "17")
  wrongKind(algorithm, '\x31', "17")
  wrongKind(signature, '\x04', "4")
  refused("found universal tag 17", tlv(0x30, tlv(0x31)).parsed)
  let two = hex"02 01 02"
  refused("after the last value", changed(version, tlv(0xa0, two, two)))
  refused("found universal tag 4", changed(version, tlv(0xa0, hex"04 01 02")))
  refused("after the last value", changed(extensions, sound.extensions & Null))
  refused("after the last value", changed(signature, sound.signature & Null))
  # Numbers of the owners, which old certificates have, are stepped over.
  let ids = tlv(0x81, "\0a") & tlv(0x82, "\0b")
  doAssert changed(uniqueIds, ids).faults == {}
  doAssert changed(uniqueIds, ids).keyUsage.isSome

block deep:
  let shallow = Signer.parsed(PdfLimits(maxDepth: 6))
  doAssert shallow.faults == {}
  var limit = ""
  try:
    discard Signer.parsed(PdfLimits(maxDepth: 5))
  except PdfLimitError as e:
    limit = e.limit
  doAssert limit == "maxDepth"

block fuzzTwin:
  # The checks of the fuzz target: whole seeds, cut ones and ones with changed bytes.
  var rng = initRand(29)
  for seed in certificateSeeds():
    doAssert seed.parsed.publicKey.len > 0
    checkCertificate(seed)
    for size in 0 ..< seed.len:
      checkCertificate(seed.substr(0, size - 1))
    for _ in 1 .. 2000:
      var odd = seed
      for _ in 0 .. rng.rand(2):
        odd[rng.rand(odd.high)] = rng.rand(char)
      checkCertificate(odd)
