## Reads the signature data that a signed PDF holds (CMS SignedData, once called PKCS #7) into
## plain values. Nothing is judged or computed: no hash, no key, no certificate and no clock.
##
## What is odd about a signer is in its `faults`, and never keeps the other signers from being
## read. Big parts are given as places in the caller's data, not as copies.
##
## Damage outside the signers raises `PdfSyntaxError`, and data past `PdfLimits` raise
## `PdfLimitError`.

import std/[options, sets, times]
import ../limits
import ./der

type
  CmsHash* = enum ## A hash this reader knows by its number.
    chUnknown = "unknown"
    chSha1 = "SHA-1"
    chSha224 = "SHA-224"
    chSha256 = "SHA-256"
    chSha384 = "SHA-384"
    chSha512 = "SHA-512"

  CmsDigest* = object ## A digest algorithm.
    hash*: CmsHash
    oid*: string
      ## Its number, like "2.16.840.1.101.3.4.2.1", also when `hash` is unknown.

  CmsScheme* = enum ## How a signature is made from a hash and a key.
    csUnknown = "unknown"
    csRsaPkcs1 = "RSA PKCS #1 v1.5"
    csRsaPss = "RSA-PSS"
    csEcdsa = "ECDSA"

  CmsSignatureAlgorithm* = object ## A signature algorithm and the hash it names.
    scheme*: CmsScheme
    oid*: string ## Its number, also when `scheme` is unknown.
    digest*: CmsDigest
      ## The hash that the algorithm or its parameters name, or the signer's `digest` when the
      ## algorithm names none, as rsaEncryption does. Empty when `scheme` is unknown, and for
      ## RSA-PSS with `cfParameters`.
    maskDigest*: CmsDigest ## The hash of the mask function MGF1. Only for RSA-PSS.
    saltLen*: int ## In bytes, 0 or more. Only for RSA-PSS.

  CmsSignerIdKind* = enum ## By what a signer names its certificate.
    ciUnknown ## The signer is damaged before this, see `cfDamaged`.
    ciIssuerSerial
    ciKeyId

  CmsSignerId* = object ## The certificate a signer names.
    case kind*: CmsSignerIdKind
    of ciUnknown:
      discard
    of ciIssuerSerial:
      issuer*: Slice[int] ## Where the whole Name of the issuer stands in the data.
      serial*: Slice[int] ## Where the content of the INTEGER stands in the data.
    of ciKeyId:
      keyId*: string ## The bytes of the subject key identifier.

  CmsCertificateHash* = object ## What a signer says its own certificate hashes to.
    digest*: CmsDigest
    hash*: string

  CmsFault* = enum ## Something odd about a signer.
    cfDamaged
      ## Its structure breaks the format. What stands behind that place is not read.
    cfUnknownAlgorithm ## A digest or signature algorithm is not known, see its `oid`.
    cfParameters
      ## An algorithm has parameters that it cannot have, or RSA-PSS has none. The defaults of
      ## RSA-PSS are not filled in then.
    cfHashNotListed ## Its digest algorithm is not among the signature's `digests`.
    cfOtherHash ## The signature algorithm names another hash than the digest algorithm.
    cfAttributeMissing ## There are signed attributes, but no content type or no digest.
    cfAttributeRepeated ## A signed attribute is there more than once. None is used.
    cfAttributeValues ## An attribute has two values, or none. None is used.
    cfAttributeKind
      ## The value of an attribute is of the wrong kind or damaged, and is not used.
    cfTime ## The signing time cannot be, such as one in month 99.
    cfOtherContentType ## The signed content type is not the one of the content.
    cfAttributesNotDer
      ## The signed attributes, or the values of one, are not in DER's order, or a header
      ## anywhere inside them is not DER's: longer than need be, of unknown length, or of a
      ## string in parts. What a value says, such as a time with +0000, is not looked at, nor is
      ## the order in a SET deeper inside. It does not say that the signature is wrong. Programs
      ## can then differ in the bytes they hash: OpenSSL writes every header anew but those of
      ## and inside a value that is a SEQUENCE, a SET or not of a universal kind.

  CmsSigner* = object
    ## One signer. The fields from `contentType` to `signingCertificateV2` come from the signed
    ## attributes; for one that is absent, or whose fault is named, they are empty.
    version*: int
    id*: CmsSignerId
    digest*: CmsDigest ## The hash of the content, and of `signedAttributes`.
    algorithm*: CmsSignatureAlgorithm
    signature*: string
    signedAttributes*: string
      ## The exact bytes that the signature is over: the signed attributes as they are written,
      ## under the header of a SET. Empty when there are none: then it is over the content.
      ## With `cfAttributesNotDer` other programs may hash other bytes.
    contentType*: string ## An OID like "1.2.840.113549.1.7.1".
    messageDigest*: Option[string] ## The hash of the content, as the signer states it.
    signingTime*: Option[Time] ## The signer's own word.
    signingCertificate*: Option[CmsCertificateHash]
      ## Of the first version, always SHA-1.
    signingCertificateV2*: Option[CmsCertificateHash] ## Of the second, with any hash.
    timestamps*: seq[Slice[int]]
      ## Where the timestamp tokens among the unsigned attributes stand, each one signature data
      ## of its own for `parseCms`. Mostly none or one.
    faults*: set[CmsFault]

  CmsSignature* = object ## What signature data hold.
    version*: int
    digests*: seq[CmsDigest] ## The digest algorithms listed ahead of the content.
    contentType*: string ## An OID, "1.2.840.113549.1.7.1" for plain data.
    content*: Option[DerValue]
      ## The signed content when it stands inside, mostly an OCTET STRING for `readBytes`. None
      ## when it is detached.
    certificates*: seq[Slice[int]]
      ## Where each X.509 certificate stands in the data, in the order written. None is opened,
      ## and one can be there twice.
    otherCertificates*: int ## How many certificates of other kinds were left out.
    signers*: seq[CmsSigner]
    trailing*: int
      ## How many bytes behind the end are not zero. Zeros are what is left of the room that a
      ## PDF file keeps for a signature.

  AlgorithmId = object
    oid: string
    parameters: Option[DerValue]

  KnownSignature = object
    oid: string
    scheme: CmsScheme
    hash: CmsHash ## Unknown when the number alone does not tell.

  Attribute = object
    oid: string
      ## Empty when it cannot be read, as one with a number of more than 64 bits.
    values: int
    first: Option[DerValue]

  Attributes = object
    list: seq[Attribute]
    isDer: bool
      ## They and the values of each are in DER's order, and every header inside is DER's. What
      ## a value says is not looked at.

const
  SignedDataOid = "1.2.840.113549.1.7.2"
  Mgf1Oid = "1.2.840.113549.1.1.8"
  HashOids: array[CmsHash, string] = [
    chUnknown: "",
    chSha1: "1.3.14.3.2.26",
    chSha224: "2.16.840.1.101.3.4.2.4",
    chSha256: "2.16.840.1.101.3.4.2.1",
    chSha384: "2.16.840.1.101.3.4.2.2",
    chSha512: "2.16.840.1.101.3.4.2.3",
  ]
  KnownSignatures = [
    KnownSignature(oid: "1.2.840.113549.1.1.1", scheme: csRsaPkcs1),
    KnownSignature(oid: "1.2.840.113549.1.1.5", scheme: csRsaPkcs1, hash: chSha1),
    KnownSignature(oid: "1.2.840.113549.1.1.14", scheme: csRsaPkcs1, hash: chSha224),
    KnownSignature(oid: "1.2.840.113549.1.1.11", scheme: csRsaPkcs1, hash: chSha256),
    KnownSignature(oid: "1.2.840.113549.1.1.12", scheme: csRsaPkcs1, hash: chSha384),
    KnownSignature(oid: "1.2.840.113549.1.1.13", scheme: csRsaPkcs1, hash: chSha512),
    KnownSignature(oid: "1.2.840.113549.1.1.10", scheme: csRsaPss),
    KnownSignature(oid: "1.2.840.10045.4.1", scheme: csEcdsa, hash: chSha1),
    KnownSignature(oid: "1.2.840.10045.4.3.1", scheme: csEcdsa, hash: chSha224),
    KnownSignature(oid: "1.2.840.10045.4.3.2", scheme: csEcdsa, hash: chSha256),
    KnownSignature(oid: "1.2.840.10045.4.3.3", scheme: csEcdsa, hash: chSha384),
    KnownSignature(oid: "1.2.840.10045.4.3.4", scheme: csEcdsa, hash: chSha512),
  ]
  ContentTypeOid = "1.2.840.113549.1.9.3"
  MessageDigestOid = "1.2.840.113549.1.9.4"
  SigningTimeOid = "1.2.840.113549.1.9.5"
  SigningCertificateOid = "1.2.840.113549.1.9.16.2.12"
  SigningCertificateV2Oid = "1.2.840.113549.1.9.16.2.47"
  TimestampOid = "1.2.840.113549.1.9.16.2.14"

# Algorithms

func toDigest(oid: string): CmsDigest =
  result = CmsDigest(oid: oid)
  for hash, known in HashOids:
    if known == oid:
      result.hash = hash

func toDigest(hash: CmsHash): CmsDigest =
  CmsDigest(hash: hash, oid: HashOids[hash])

func readAlgorithm(value: DerValue, data: openArray[byte]): AlgorithmId =
  var rest = value.enter(DerSequence)
  result = AlgorithmId(oid: rest.expect(data, DerOid).readOid(data))
  if rest.hasMore:
    result.parameters = some(rest.next(data))
  rest.expectEnd()

func checkNoParameters(algorithm: AlgorithmId) =
  ## Raises unless the parameters are absent or a NULL. Both are in use for the same algorithms.
  if algorithm.parameters.isSome:
    algorithm.parameters.get.checkNull()

func readDigest(value: DerValue, data: openArray[byte]): CmsDigest =
  ## Raises for parameters, which no digest algorithm here has.
  let algorithm = value.readAlgorithm(data)
  algorithm.checkNoParameters()
  algorithm.oid.toDigest

func readMaskDigest(value: DerValue, data: openArray[byte]): CmsDigest =
  ## The hash of a mask function, which must be MGF1.
  let mask = value.readAlgorithm(data)
  if mask.oid != Mgf1Oid or mask.parameters.isNone:
    raise syntaxError(value.whole.a, "a mask function other than MGF1 with a hash")
  mask.parameters.get.readDigest(data)

func withPssParameters(
    algorithm: CmsSignatureAlgorithm, parameters: DerValue, data: openArray[byte]
): CmsSignatureAlgorithm =
  ## Fills in the parameters of RSA-PSS. One that is left out has the default that RFC 4055
  ## gives it.
  result = algorithm
  result.digest = chSha1.toDigest
  result.maskDigest = chSha1.toDigest
  result.saltLen = 20
  var rest = parameters.enter(DerSequence)
  let hash = rest.optional(data, contextTag(0))
  if hash.isSome:
    result.digest = hash.get.unwrapped(data).readDigest(data)
  let mask = rest.optional(data, contextTag(1))
  if mask.isSome:
    result.maskDigest = mask.get.unwrapped(data).readMaskDigest(data)
  let salt = rest.optional(data, contextTag(2))
  if salt.isSome:
    result.saltLen = salt.get.unwrapped(data).readInt(data)
    if result.saltLen < 0:
      raise syntaxError(salt.get.whole.a, "a salt of negative length")
  let trailer = rest.optional(data, contextTag(3))
  if trailer.isSome:
    if trailer.get.unwrapped(data).readInt(data) != 1:
      raise syntaxError(trailer.get.whole.a, "an unknown trailer of RSA-PSS")
  rest.expectEnd()

template noting(faults: var set[CmsFault], fault: CmsFault, body: untyped) =
  ## Runs the body, and turns damage that it meets into a fault.
  try:
    body
  except PdfSyntaxError:
    faults.incl fault

func noteUnknown(faults: var set[CmsFault], digest: CmsDigest) =
  if digest.hash == chUnknown:
    faults.incl cfUnknownAlgorithm

func readSignatureAlgorithm*(
    value: DerValue,
    data: openArray[byte],
    faults: var set[CmsFault],
    digest = CmsDigest(),
): CmsSignatureAlgorithm =
  ## Reads the signature algorithm of a signer or of a certificate. `digest` is the hash to
  ## take when the algorithm names none.
  ##
  ## Adds `cfUnknownAlgorithm` and `cfParameters` to `faults`. Raises `PdfSyntaxError` when the
  ## value is not an algorithm with a readable number.
  let algorithm = value.readAlgorithm(data)
  var known = KnownSignature()
  for candidate in KnownSignatures:
    if candidate.oid == algorithm.oid:
      known = candidate
  result = CmsSignatureAlgorithm(scheme: known.scheme, oid: algorithm.oid)
  case known.scheme
  of csUnknown:
    faults.incl cfUnknownAlgorithm
  of csRsaPss:
    if algorithm.parameters.isNone:
      faults.incl cfParameters
    else:
      faults.noting(cfParameters):
        result = result.withPssParameters(algorithm.parameters.get, data)
        faults.noteUnknown(result.digest)
        faults.noteUnknown(result.maskDigest)
  of csRsaPkcs1, csEcdsa:
    result.digest = if known.hash == chUnknown: digest else: known.hash.toDigest
    faults.noting(cfParameters):
      algorithm.checkNoParameters()

# Signers

func setDigest(signer: var CmsSigner, algorithm: AlgorithmId, listed: HashSet[string]) =
  ## Takes the digest algorithm. `listed` are the numbers of those ahead of the content.
  signer.digest = algorithm.oid.toDigest
  signer.faults.noteUnknown(signer.digest)
  if algorithm.oid notin listed:
    signer.faults.incl cfHashNotListed
  signer.faults.noting(cfParameters):
    algorithm.checkNoParameters()

func setAlgorithm(signer: var CmsSigner, value: DerValue, data: openArray[byte]) =
  ## Takes the signature algorithm. The digest algorithm must be there already.
  signer.algorithm = value.readSignatureAlgorithm(data, signer.faults, signer.digest)
  let named = signer.algorithm.digest.oid
  if named.len > 0 and named != signer.digest.oid:
    signer.faults.incl cfOtherHash

func readSignerId(rest: var DerCursor, data: openArray[byte]): CmsSignerId =
  let key = rest.optional(data, contextTag(0))
  if key.isSome:
    result = CmsSignerId(kind: ciKeyId, keyId: key.get.readBytes(data))
  else:
    var parts = rest.expect(data, DerSequence).enter
    let issuer = parts.expect(data, DerSequence)
    let serial = parts.expect(data, DerInteger)
    if serial.constructed or serial.content.len == 0:
      raise syntaxError(serial.whole.a, "a damaged serial number")
    parts.expectEnd()
    result =
      CmsSignerId(kind: ciIssuerSerial, issuer: issuer.whole, serial: serial.content)

# Attributes

func setHeader(size: int): string =
  ## The header of a SET with this many bytes in it, as DER wants it.
  result = "\x31"
  if size < 0x80:
    result.add char(size)
  else:
    var length = ""
    var left = size
    while left > 0:
      length = char(left and 0xff) & length
      left = left shr 8
    result.add char(0x80 or length.len)
    result.add length

func asSet(attributes: DerValue, data: openArray[byte]): string =
  ## The bytes that a signature over signed attributes is over (RFC 5652, 5.4): not their own
  ## tag and length, but those of a SET.
  result = setHeader(attributes.content.len)
  let start = result.len
  result.setLen start + attributes.content.len
  for i in 0 ..< attributes.content.len:
    result[start + i] = char(data[attributes.content.a + i])

func readAttribute(whole: DerValue, data: openArray[byte], isDer: var bool): Attribute =
  ## Reads one attribute, and clears `isDer` when its values are not in DER's order.
  var parts = whole.enter(DerSequence)
  let kind = parts.expect(data, DerOid)
  let values = parts.expect(data, DerSet)
  parts.expectEnd()

  result = Attribute()
  try:
    result.oid = kind.readOid(data)
  except PdfSyntaxError:
    discard # None of those that are looked for, and others are ignored.
  var previous = 0 .. -1
  var rest = values.enter
  while rest.hasMore:
    let value = rest.next(data)
    if result.values == 0:
      result.first = some(value)
    inc result.values
    isDer = isDer and data.comesFirst(previous, value.whole)
    previous = value.whole

func readAttributes(
    holder: DerValue, data: openArray[byte], left: var int
): Attributes =
  ## `left` is how many attributes may still be read from the signature data.
  result = Attributes(isDer: true)
  var previous = 0 .. -1
  var rest = holder.enter
  while rest.hasMore:
    if left <= 0:
      raise limitError("maxAttributes")
    dec left
    let whole = rest.next(data)
    result.list.add whole.readAttribute(data, result.isDer)
    result.isDer = result.isDer and data.comesFirst(previous, whole.whole)
    previous = whole.whole

func take(
    signer: var CmsSigner, attribute: Attribute, kinds: varargs[DerTag]
): Option[DerValue] =
  ## The value of an attribute, if it is the only one and has one of these tags.
  result = none(DerValue)
  if attribute.values != 1:
    signer.faults.incl cfAttributeValues
  elif attribute.first.get.tag notin kinds:
    signer.faults.incl cfAttributeKind
  else:
    result = attribute.first

func take(
    signer: var CmsSigner, attributes: Attributes, oid: string, kinds: varargs[DerTag]
): Option[DerValue] =
  ## The value of the attribute with this number, which may be there only once.
  result = none(DerValue)
  var found = 0
  var last = Attribute()
  for attribute in attributes.list:
    if attribute.oid == oid:
      inc found
      last = attribute
  if found == 1:
    result = signer.take(last, kinds)
  elif found > 1:
    signer.faults.incl cfAttributeRepeated

func contains(attributes: Attributes, oid: string): bool =
  result = false
  for attribute in attributes.list:
    result = result or attribute.oid == oid

func readCertificateHash(
    value: DerValue, data: openArray[byte], isV2: bool
): CmsCertificateHash =
  ## The hash in a SigningCertificate, or in a SigningCertificateV2. The first one in the list
  ## is the signer's own; those of its issuers may follow.
  var lists = value.enter
  var ids = lists.expect(data, DerSequence).enter
  var id = ids.expect(data, DerSequence).enter
  result = CmsCertificateHash(digest: chSha1.toDigest)
  if isV2:
    let algorithm = id.optional(data, DerSequence)
    result.digest =
      if algorithm.isSome:
        algorithm.get.readDigest(data)
      else:
        chSha256.toDigest
  result.hash = id.expect(data, DerOctetString).readBytes(data)

func takeCertificateHash(
    signer: var CmsSigner, attributes: Attributes, data: openArray[byte], isV2: bool
): Option[CmsCertificateHash] =
  result = none(CmsCertificateHash)
  let oid = if isV2: SigningCertificateV2Oid else: SigningCertificateOid
  let value = signer.take(attributes, oid, DerSequence)
  if value.isSome:
    signer.faults.noting(cfAttributeKind):
      let hash = value.get.readCertificateHash(data, isV2)
      signer.faults.noteUnknown(hash.digest)
      result = some(hash)

proc setSigned(
    signer: var CmsSigner,
    attributes: Attributes,
    data: openArray[byte],
    contentType: string,
) =
  ## Takes what the signed attributes say. `contentType` is the one of the content.
  if not attributes.isDer:
    signer.faults.incl cfAttributesNotDer
  if ContentTypeOid notin attributes or MessageDigestOid notin attributes:
    signer.faults.incl cfAttributeMissing

  let stated = signer.take(attributes, ContentTypeOid, DerOid)
  if stated.isSome:
    signer.faults.noting(cfAttributeKind):
      signer.contentType = stated.get.readOid(data)
      if signer.contentType != contentType:
        signer.faults.incl cfOtherContentType
  let digest = signer.take(attributes, MessageDigestOid, DerOctetString)
  if digest.isSome:
    signer.faults.noting(cfAttributeKind):
      signer.messageDigest = some(digest.get.readBytes(data))
  let time = signer.take(attributes, SigningTimeOid, DerUtcTime, DerGeneralizedTime)
  if time.isSome:
    signer.faults.noting(cfTime):
      signer.signingTime = some(time.get.readTime(data))
  signer.signingCertificate = signer.takeCertificateHash(attributes, data, isV2 = false)
  signer.signingCertificateV2 =
    signer.takeCertificateHash(attributes, data, isV2 = true)

func setUnsigned(signer: var CmsSigner, attributes: Attributes) =
  ## Takes the timestamp tokens. Other unsigned attributes are ignored.
  for attribute in attributes.list:
    if attribute.oid == TimestampOid:
      let token = signer.take(attribute, DerSequence)
      if token.isSome:
        signer.timestamps.add token.get.whole

# The whole

proc readSigner(
    value: DerValue,
    data: openArray[byte],
    listed: HashSet[string],
    contentType: string,
    attributesLeft: var int,
): CmsSigner =
  ## Reads a signer as far as it is sound. Its attributes come last, so that damage in them
  ## hides nothing else.
  result = CmsSigner()
  result.faults.noting(cfDamaged):
    var rest = value.enter(DerSequence)
    result.version = rest.expect(data, DerInteger).readInt(data)
    result.id = rest.readSignerId(data)
    result.setDigest(rest.next(data).readAlgorithm(data), listed)
    let signed = rest.optional(data, contextTag(0))
    if signed.isSome:
      result.signedAttributes = signed.get.asSet(data)
    result.setAlgorithm(rest.next(data), data)
    result.signature = rest.expect(data, DerOctetString).readBytes(data)
    if signed.isSome:
      var attributes = signed.get.readAttributes(data, attributesLeft)
      attributes.isDer = attributes.isDer and signed.get.holdsDerHeaders(data)
      result.setSigned(attributes, data, contentType)
    let unsigned = rest.optional(data, contextTag(1))
    if unsigned.isSome:
      result.setUnsigned(unsigned.get.readAttributes(data, attributesLeft))
    rest.expectEnd()

func setContent(signature: var CmsSignature, info: DerValue, data: openArray[byte]) =
  ## Takes the type of the content, and its place when it is inside.
  var parts = info.enter
  signature.contentType = parts.expect(data, DerOid).readOid(data)
  let wrapper = parts.optional(data, contextTag(0))
  if wrapper.isSome:
    signature.content = some(wrapper.get.unwrapped(data))
  parts.expectEnd()

func addCertificates(
    signature: var CmsSignature, holder: DerValue, data: openArray[byte], most: int
) =
  var rest = holder.enter
  var count = 0
  while rest.hasMore:
    if count >= most:
      raise limitError("maxCertificates")
    inc count
    let certificate = rest.next(data)
    if certificate.tag == DerSequence:
      signature.certificates.add certificate.whole
    else:
      inc signature.otherCertificates

proc addSigners(
    signature: var CmsSignature,
    holder: DerValue,
    data: openArray[byte],
    limits: PdfLimits,
) =
  ## The digests and the content must be there already.
  var listed = initHashSet[string]()
  for digest in signature.digests:
    listed.incl digest.oid
  var attributesLeft = limits.maxAttributes
  var rest = holder.enter
  while rest.hasMore:
    if signature.signers.len >= limits.maxSigners:
      raise limitError("maxSigners")
    let signer = rest.next(data)
    signature.signers.add signer.readSigner(
      data, listed, signature.contentType, attributesLeft
    )

proc parseCms*(data: openArray[byte], limits = PdfLimits()): CmsSignature =
  ## Reads signature data, such as the `/Contents` of a PDF signature with the zeros behind it.
  ## All places in the result are offsets into `data`.
  ##
  ## Raises `PdfSyntaxError` when `data` hold no signature data or are cut off. Raises
  ## `PdfLimitError` past `maxSigners`, `maxCertificates`, `maxAttributes` or `maxDepth`.
  ## Damage inside one signer is a fault of that signer.
  var outer = initDerCursor(data, limits)
  let info = outer.expect(data, DerSequence)
  var parts = info.enter
  let kind = parts.expect(data, DerOid)
  if kind.readOid(data) != SignedDataOid:
    raise syntaxError(kind.whole.a, "not signature data")
  let wrapper = parts.expect(data, contextTag(0))
  parts.expectEnd()

  var rest = wrapper.unwrapped(data).enter(DerSequence)
  result = CmsSignature(version: rest.expect(data, DerInteger).readInt(data))
  var digests = rest.expect(data, DerSet).enter
  while digests.hasMore:
    result.digests.add digests.next(data).readAlgorithm(data).oid.toDigest
  result.setContent(rest.expect(data, DerSequence), data)
  let certificates = rest.optional(data, contextTag(0))
  if certificates.isSome:
    result.addCertificates(certificates.get, data, limits.maxCertificates)
  discard rest.optional(data, contextTag(1)) # Lists of withdrawn certificates.
  result.addSigners(rest.expect(data, DerSet), data, limits)
  rest.expectEnd()

  for i in info.whole.b + 1 .. data.high:
    if data[i] != 0:
      inc result.trailing
