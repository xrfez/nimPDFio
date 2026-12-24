## Reads an X.509 certificate into plain values: whose it is, who issued it, its key, its dates
## and what it may be used for. Nothing is verified or judged: no signature, no clock and no
## search for the issuer.
##
## What is odd but leaves the certificate usable is in its `faults`. A certificate that is too
## damaged to be read raises `PdfSyntaxError`.

import std/[algorithm, options, sets, strutils, times]
from std/unicode import toLower
import ../limits
import ./[cms, der]

type
  CertificateName* = object ## The name of a subject or an issuer.
    der*: string ## The bytes as they are written, with their header.
    form*: string
      ## Bytes to compare names by, not to show: the same for two names that differ only in the
      ## kind of text, in letter case, or in blanks at the ends or doubled inside. A value that
      ## is no text, or damaged, counts as it is written. Empty for an empty name.
    text*: string
      ## To show: the last common name, or else all parts, like "C=DE, O=Example". Characters
      ## are those of the certificate, line ends and the like too. A value that is no text, or
      ## damaged, is shown among the parts as "#" and its bytes in hex.

  KeyUsage* = enum ## What a key may be used for.
    kuDigitalSignature
    kuNonRepudiation
    kuKeyEncipherment
    kuDataEncipherment
    kuKeyAgreement
    kuCertSign ## Signs certificates.
    kuCrlSign ## Signs lists of withdrawn certificates.
    kuEncipherOnly
    kuDecipherOnly

  BasicConstraints* = object
    isCa*: bool ## The subject may issue certificates.
    maxPath*: Option[int]
      ## How many certificates of further issuers may stand between this one and the last one.

  CertificateFault* = enum ## Something odd about a certificate.
    xfVersion
      ## The version is none of 1 to 3, or it is below 3 and there are extensions. They are
      ## read all the same.
    xfSerial ## The serial number is 0 or negative.
    xfName ## A name has damaged text in it.
    xfTime
      ## A date is not written as a certificate must have it: in UTC, to the second and without
      ## a fraction. It is read all the same.
    xfUnknownAlgorithm
      ## The signature algorithm is damaged or not known, or it names no hash or one that is
      ## not known.
    xfParameters
      ## The signature algorithm has parameters that it cannot have, or RSA-PSS has none.
    xfOtherAlgorithm
      ## The signature algorithm inside the signed part is another than the one beside the
      ## signature, or is written in another way.
    xfSignature ## The signature is damaged, and is empty here.
    xfExtension
      ## An extension is damaged, and is not used. One that may be critical is among the
      ## `unhandledCritical`.
    xfExtensionRepeated ## An extension is there more than once. Only the first is used.
    xfTrailing ## Bytes follow the certificate.

  Certificate* = object
    ## What a certificate says. Without a certain extension its field is none or empty, and also
    ## when that extension is damaged: see `faults`.
    version*: int ## 1 to 3, or 0 for any other.
    serial*: string
      ## The bytes of the serial number as they are written, the highest first. At least one.
    issuer*, subject*: CertificateName
    notBefore*, notAfter*: Time
      ## The first and the last second in which it is valid. The last can be before the first.
    publicKey*: string ## The bytes of the key, for `readPublicKey`.
    basicConstraints*: Option[BasicConstraints]
    keyUsage*: Option[set[KeyUsage]]
    extendedKeyUsage*: Option[seq[string]]
      ## The purposes of the key as OIDs, like "1.3.6.1.5.5.7.3.4" for e-mail. One that cannot
      ## be read is empty.
    subjectKeyId*: string
    authorityKeyId*: string
      ## The key identifier of the issuer. Another way to name the issuer's certificate, by its
      ## own issuer and serial number, is left out.
    unhandledCritical*: seq[string]
      ## The OIDs of the critical extensions that this reader does not know, such as name
      ## constraints, or could not use. An OID that cannot be read is empty. Certificate
      ## policies and other names of the subject count as known, but are not given.
    algorithm*: CmsSignatureAlgorithm
      ## How the certificate is signed, as it stands beside the signature.
    signature*: string
    signed*: Slice[int] ## Where the bytes that the signature is over stand in the data.
    faults*: set[CertificateFault]

const
  Numbers = ["\x00", "\x01", "\x02"] ## Of the versions 1, 2 and 3, as they are written.
  LongestTime = "20501224101112Z".len

  SubjectKeyIdOid = "2.5.29.14"
  KeyUsageOid = "2.5.29.15"
  AlternativeNamesOid = "2.5.29.17"
  BasicConstraintsOid = "2.5.29.19"
  PoliciesOid = "2.5.29.32"
  AuthorityKeyIdOid = "2.5.29.35"
  ExtendedKeyUsageOid = "2.5.29.37"

  CommonNameOid = "2.5.4.3"
  ShortNames = [
    (CommonNameOid, "CN"),
    ("2.5.4.5", "serialNumber"),
    ("2.5.4.6", "C"),
    ("2.5.4.7", "L"),
    ("2.5.4.8", "ST"),
    ("2.5.4.10", "O"),
    ("2.5.4.11", "OU"),
    ("0.9.2342.19200300.100.1.25", "DC"),
    ("1.2.840.113549.1.9.1", "emailAddress"),
  ]
  Texts =
    [DerUtf8String, DerPrintableString, DerTeletexString, DerIa5String, DerBmpString]

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

func at(data: openArray[byte], place: Slice[int]): string =
  result = newString(place.len)
  for i, c in result.mpairs:
    c = char(data[place.a + i])

func readOidOrEmpty(value: DerValue, data: openArray[byte]): string =
  ## An OID as text. Empty for one that cannot be read, such as a sound one with a number of
  ## more than 64 bits.
  try:
    result = value.readOid(data)
  except PdfSyntaxError:
    result = ""

# Names

type NamePart = object ## One attribute of a name, such as the country.
  oid: string
  text: Option[string] ## None when the value is no text or damaged.
  shown: string ## Like "C=DE".
  form: string

func counted(s: string): string =
  ## The bytes with their number before them, so that what follows cannot be taken for a part
  ## of them.
  $s.len & ':' & s

func escaped(text: string): string =
  ## Marks the characters that stand between the parts of a name.
  text.multiReplace(("\\", "\\\\"), (",", "\\,"), ("+", "\\+"), ("=", "\\="))

func label(oid: string): string =
  ## The short name of an attribute, or its number when it has none.
  result = if oid.len > 0: oid else: "?"
  for (number, short) in ShortNames:
    if number == oid:
      result = short

func readPart(
    value: DerValue, data: openArray[byte], faults: var set[CertificateFault]
): NamePart =
  var pair = value.enter(DerSequence)
  let kind = pair.expect(data, DerOid)
  let content = pair.next(data)
  pair.expectEnd()

  result = NamePart(oid: kind.readOidOrEmpty(data))
  if content.tag in Texts:
    try:
      result.text = some(content.readText(data))
    except PdfSyntaxError:
      faults.incl xfName
  let written = data.at(content.whole)
  result.shown =
    result.oid.label & "=" &
    (if result.text.isSome: result.text.get.escaped
    else: "#" & written.toHex)
  result.form =
    data.at(kind.content).counted & (
      if result.text.isSome:
        "text" & result.text.get.toLower.splitWhitespace.join(" ").counted
      else:
        "bytes" & written.counted
    )

func readName(
    value: DerValue, data: openArray[byte], faults: var set[CertificateFault]
): CertificateName =
  result = CertificateName(der: data.at(value.whole))
  var commonName = ""
  var shown: seq[string] = @[]
  var steps = value.enter(DerSequence)
  while steps.hasMore:
    # Mostly one part. Several stand in a SET, so that their order says nothing.
    var texts, forms: seq[string] = @[]
    var rest = steps.next(data).enter(DerSet)
    while rest.hasMore:
      let part = rest.next(data).readPart(data, faults)
      texts.add part.shown
      forms.add part.form
      if part.oid == CommonNameOid and part.text.isSome:
        if not part.text.get.isEmptyOrWhitespace:
          commonName = part.text.get
    forms.sort()
    shown.add texts.join("+")
    result.form.add forms.join.counted
  result.text =
    if commonName.len > 0:
      commonName
    else:
      shown.join(", ")

# Extensions

func readSingle(data: openArray[byte], tag: DerTag, limits: PdfLimits): DerValue =
  ## The one value that the data hold, which must have this tag.
  var whole = initDerCursor(data, limits)
  result = whole.expect(data, tag)
  whole.expectEnd()

func readBasicConstraints(value: DerValue, data: openArray[byte]): BasicConstraints =
  var parts = value.enter
  result = BasicConstraints()
  let isCa = parts.optional(data, DerBoolean)
  if isCa.isSome:
    result.isCa = isCa.get.readBool(data)
  let most = parts.optional(data, DerInteger)
  if most.isSome:
    result.maxPath = some(most.get.readInt(data))
    if result.maxPath.get < 0:
      raise syntaxError(most.get.whole.a, "a path of negative length")
  parts.expectEnd()

func readKeyUsage(value: DerValue, data: openArray[byte]): set[KeyUsage] =
  ## Bits past the ones with a name are left out.
  let bits = value.readBits(data).bytes
  result = {}
  for usage in KeyUsage:
    let (at, bit) = (ord(usage) div 8, 0x80 shr (ord(usage) mod 8))
    if at < bits.len:
      if (ord(bits[at]) and bit) != 0:
        result.incl usage

func readPurposes(value: DerValue, data: openArray[byte]): seq[string] =
  result = @[]
  var rest = value.enter
  while rest.hasMore:
    result.add rest.expect(data, DerOid).readOidOrEmpty(data)

func readAuthorityKeyId(value: DerValue, data: openArray[byte]): string =
  var parts = value.enter
  let key = parts.optional(data, contextTag(0))
  result =
    if key.isSome:
      key.get.readBytes(data)
    else:
      ""

func take(
    c: var Certificate, oid: string, content: openArray[byte], limits: PdfLimits
): bool =
  ## Takes what the extension with this number says. False for one that is not known.
  result = true
  case oid
  of BasicConstraintsOid:
    let value = content.readSingle(DerSequence, limits)
    c.basicConstraints = some(value.readBasicConstraints(content))
  of KeyUsageOid:
    let value = content.readSingle(DerBitString, limits)
    c.keyUsage = some(value.readKeyUsage(content))
  of ExtendedKeyUsageOid:
    let value = content.readSingle(DerSequence, limits)
    c.extendedKeyUsage = some(value.readPurposes(content))
  of SubjectKeyIdOid:
    c.subjectKeyId = content.readSingle(DerOctetString, limits).readBytes(content)
  of AuthorityKeyIdOid:
    c.authorityKeyId =
      content.readSingle(DerSequence, limits).readAuthorityKeyId(content)
  of PoliciesOid, AlternativeNamesOid:
    # What they say makes no difference to whether the certificate can be trusted.
    discard content.readSingle(DerSequence, limits)
  else:
    result = false

func addExtension(
    c: var Certificate,
    extension: DerValue,
    data: openArray[byte],
    limits: PdfLimits,
    seen: var HashSet[string],
) =
  ## `seen` are the numbers of those before it.
  var oid = ""
  var critical = true # Until it is known not to be, so that damage cannot hide it.
  var used = false
  try:
    var parts = extension.enter(DerSequence)
    let number = parts.expect(data, DerOid)
    oid = number.readOidOrEmpty(data)
    let mark = parts.optional(data, DerBoolean)
    critical = mark.isSome and mark.get.readBool(data)
    let content = parts.expect(data, DerOctetString).readBytes(data)
    parts.expectEnd()
    if seen.containsOrIncl(data.at(number.content)):
      c.faults.incl xfExtensionRepeated
    else:
      used = c.take(oid, content.bytes, limits)
  except PdfSyntaxError:
    c.faults.incl xfExtension
  if critical and not used:
    c.unhandledCritical.add oid

func addExtensions(
    c: var Certificate, holder: DerValue, data: openArray[byte], limits: PdfLimits
) =
  if c.version != Numbers.len:
    c.faults.incl xfVersion
  var seen = initHashSet[string]()
  var rest = holder.unwrapped(data).enter(DerSequence)
  while rest.hasMore:
    c.addExtension(rest.next(data), data, limits, seen)

# The whole

func setVersion(c: var Certificate, holder: Option[DerValue], data: openArray[byte]) =
  ## Takes the version, which is 1 when none is written.
  var number = Numbers[0]
  if holder.isSome:
    var parts = holder.get.enter
    number = data.at(parts.expect(data, DerInteger).content)
    parts.expectEnd()
  c.version = Numbers.find(number) + 1
  if c.version == 0:
    c.faults.incl xfVersion

func setSerial(c: var Certificate, value: DerValue, data: openArray[byte]) =
  if value.constructed or value.content.len == 0:
    raise syntaxError(value.whole.a, "a damaged serial number")
  c.serial = data.at(value.content)
  if c.serial[0] >= '\x80' or c.serial.allCharsInSet({'\0'}):
    c.faults.incl xfSerial

proc readDate(
    value: DerValue, data: openArray[byte], faults: var set[CertificateFault]
): Time =
  result = value.readTime(data)
  # DER allows a fraction, which makes a time longer, and certificates do not.
  if not value.isStrictDer(data) or value.content.len > LongestTime:
    faults.incl xfTime

func setAlgorithm(c: var Certificate, value: DerValue, data: openArray[byte]) =
  var found: set[CmsFault] = {}
  try:
    c.algorithm = value.readSignatureAlgorithm(data, found)
  except PdfSyntaxError:
    found.incl cfUnknownAlgorithm
  if cfParameters in found:
    c.faults.incl xfParameters
  elif c.algorithm.digest.hash == chUnknown:
    # The number of a key alone, as a signer may give it, tells no hash.
    found.incl cfUnknownAlgorithm
  if cfUnknownAlgorithm in found:
    c.faults.incl xfUnknownAlgorithm

func setSignature(c: var Certificate, value: DerValue, data: openArray[byte]) =
  try:
    c.signature = value.readBitBytes(data)
  except PdfSyntaxError:
    c.faults.incl xfSignature

proc setSigned(
    c: var Certificate, signed: DerValue, data: openArray[byte], limits: PdfLimits
): DerValue =
  ## Takes all that the signature is over. Returns the signature algorithm that is named there.
  c.signed = signed.whole
  var parts = signed.enter
  c.setVersion(parts.optional(data, contextTag(0)), data)
  c.setSerial(parts.expect(data, DerInteger), data)
  result = parts.expect(data, DerSequence)
  c.issuer = parts.next(data).readName(data, c.faults)
  var dates = parts.expect(data, DerSequence).enter
  c.notBefore = dates.next(data).readDate(data, c.faults)
  c.notAfter = dates.next(data).readDate(data, c.faults)
  dates.expectEnd()
  c.subject = parts.next(data).readName(data, c.faults)
  c.publicKey = data.at(parts.expect(data, DerSequence).whole)
  for number in 1'i32 .. 2:
    # Numbers that tell apart two owners of one name. No search for an issuer needs them.
    discard parts.optional(data, contextTag(number))
  let extensions = parts.optional(data, contextTag(3))
  if extensions.isSome:
    c.addExtensions(extensions.get, data, limits)
  parts.expectEnd()

proc parseCertificate*(der: openArray[byte], limits = PdfLimits()): Certificate =
  ## Reads a certificate, such as one at a place that `CmsSignature.certificates` gives. The
  ## place `signed` is an offset into `der`. The key is not looked at.
  ##
  ## Raises `PdfSyntaxError` when `der` holds no certificate or is cut off, when a date cannot
  ## be, such as one in month 13, and for damage in any other part that no fault names. Raises
  ## `PdfLimitError` past `maxDepth`.
  var outer = initDerCursor(der, limits)
  var parts = outer.expect(der, DerSequence).enter
  let signed = parts.expect(der, DerSequence)
  let algorithm = parts.expect(der, DerSequence)
  let signature = parts.expect(der, DerBitString)
  parts.expectEnd()

  result = Certificate()
  let inside = result.setSigned(signed, der, limits)
  if der.at(inside.whole) != der.at(algorithm.whole):
    result.faults.incl xfOtherAlgorithm
  result.setAlgorithm(algorithm, der)
  result.setSignature(signature, der)
  if outer.hasMore:
    result.faults.incl xfTrailing
