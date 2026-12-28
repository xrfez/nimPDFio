## Tells whether a signer's certificate can be believed: whether a way leads from it, from each
## certificate to the one of its issuer, to one that the caller trusts.
##
## Nothing is looked up: no network, no list of the system, no clock. Whether a certificate was
## withdrawn is not asked, so an answer without a doubt does not say that it was not.
##
## `import nimPDFio` leaves this module out. It compiles the C parts that `pubkey` needs.
## nimPDFio does not install nim-bearssl: add
## `requires "https://github.com/status-im/nim-bearssl >= 0.3.1"` to your `.nimble` file.

import std/[algorithm, heapqueue, math, options, sequtils, sets, tables, times]
import checksums/[sha1, sha2]
import ../[limits, objects]
import ./[cms, pubkey, x509]

type
  TrustDoubt* = enum
    ## Why a certificate, or the way as a whole, should not be believed. `$` gives a text to
    ## show. The gravest come first: see `findTrust` for what the order decides.
    tdNoWay = "no way leads to a trusted certificate"
      ## Of the whole way or an unfilled link.
    tdSearchCut = "the search ended at its limit, so a better way may have been missed"
      ## Of the whole way.
    tdSignature =
      "its signature does not fit any certificate at hand that bears its issuer's name"
      ## The way ends here for that reason.
    tdUnknownAlgorithm =
      "it is signed by a method that is not known here, so its signature was not checked"
    tdUnknownKey = "its key could not be read, so what it signed was not checked"
    tdMd5 = "it is signed with MD5, which is too weak, so its signature was not checked"
    tdSha1 = "it is signed with SHA-1, which is too weak"
    tdWeakKey = "its RSA key has fewer than 2,048 bits, which is too weak"
    tdNotCa = "it is not an issuer's, and yet a certificate was signed with it"
    tdNoCertSign = "its key may not sign certificates"
    tdPathTooLong = "more issuers stand below it than it allows"
    tdNotForDocuments = "its key may not sign documents" ## Only of the signer.
    tdCriticalExtension =
      "it holds a critical extension that is not known here or damaged"
    tdDamaged = "its extensions or its signature algorithm are damaged or told twice"
      ## The first of two extensions, and what could be read, was used.
    tdExpired = "it is no longer valid at that time"
    tdNotYetValid = "it is not yet valid at that time"

  CertificateOrigin* = enum ## Which argument of `findTrust` a certificate comes from.
    coSigner
    coOthers
    coTrusted

  CertificatePlace* = object ## Where a certificate was handed over.
    origin*: CertificateOrigin
    index*: int ## Among the `others` or the `trusted`.

  TrustLink* = object ## One certificate of a way.
    place*: CertificatePlace
      ## Among the `trusted` when it is one of them, wherever else it is too.
    certificate*: Certificate
    assessedDoubts: Option[set[TrustDoubt]]
      ## Absent until this certificate has been assessed.

  Trust* = object ## What `findTrust` found.
    way*: seq[TrustLink]
      ## From the signer's certificate to the trusted one, each issued by the next. With
      ## `tdNoWay` it ends where no issuer could be found.
    assessedDoubts: Option[set[TrustDoubt]] ## Absent until the way has been assessed.
    unreadable*: seq[CertificatePlace]
      ## The certificates that are too damaged to be read. They were left out.

  Candidate = object ## A certificate that may stand in the way.
    place: CertificatePlace
    certificate: Certificate
    signed: string ## The bytes that its signature is over.
    key: Option[PublicKey]
    unknownKey: bool ## It has no `key` because this library does not know the kind.
    searched: bool ## The next two are filled in.
    issuers: seq[int]
    wrongSignature: bool ## It fits none of the certificates with the issuer's name.

  Search = object
    candidates: seq[Candidate]
    bySubject: Table[string, seq[int]] ## By the `form` of the name.
    triesLeft: int
    cut: bool ## An issuer was left untried for want of tries.

  Step = object ## A way from the signer up to one certificate.
    candidate: int
    previous: int ## Among the steps already taken, or -1.
    length: int
    below: int
      ## How many certificates between this one and the signer's count for the length of path.
    doubts: set[TrustDoubt] ## Of this certificate.
    counts: array[TrustDoubt, int] ## Of all certificates up to this one.
    otherKeyIds: int ## How many key identifiers on the way disagree.
    number: int ## The order in which the steps were found.

const
  Md5Oid = "1.2.840.113549.2.5"
  Md5WithRsaOid = "1.2.840.113549.1.1.4"
  MinRsaBits = 2048
  SigningPurposes = [
    "2.5.29.37.0", # Any.
    "1.3.6.1.5.5.7.3.4", # E-mail.
    "1.3.6.1.5.5.7.3.36", # Signing documents, by ISO and the IETF.
    "1.2.840.113583.1.1.5", # Signing documents, by Adobe.
  ]

func doubts*(link: TrustLink): set[TrustDoubt] {.inline.} =
  ## Doubts about this certificate. An unfilled link has `{tdNoWay}`.
  link.assessedDoubts.get({tdNoWay})

func doubts*(trust: Trust): set[TrustDoubt] {.inline.} =
  ## Doubts about the links and the way as a whole. Empty when the signer can be trusted.
  ## An unfilled answer has `{tdNoWay}`.
  trust.assessedDoubts.get({tdNoWay})

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

# Signatures

func toDigestKind(hash: CmsHash): Option[DigestKind] =
  ## None for a hash that `pubkey` cannot check.
  case hash
  of chSha1:
    some(dkSha1)
  of chSha256:
    some(dkSha256)
  of chSha384:
    some(dkSha384)
  of chSha512:
    some(dkSha512)
  of chUnknown, chSha224:
    none(DigestKind)

func isKnown(algorithm: CmsSignatureAlgorithm): bool =
  ## Whether a signature made this way can be checked, given the key.
  case algorithm.scheme
  of csUnknown:
    false
  of csRsaPkcs1, csEcdsa:
    algorithm.digest.hash.toDigestKind.isSome
  of csRsaPss:
    algorithm.digest.hash.toDigestKind.isSome and
      algorithm.maskDigest.hash.toDigestKind.isSome

proc digest(data: string, kind: DigestKind): seq[byte] =
  template sha2(state: untyped): seq[byte] =
    var whole = state
    whole.update(data)
    @(whole.digest).mapIt(byte(it))

  case kind
  of dkSha1:
    @(Sha1Digest(secureHash(data)))
  of dkSha256:
    sha2(initSha_256())
  of dkSha384:
    sha2(initSha_384())
  of dkSha512:
    sha2(initSha_512())

proc fits(
    signature: string,
    algorithm: CmsSignatureAlgorithm,
    digest: seq[byte],
    key: PublicKey,
): bool =
  ## Whether the key made the signature. The algorithm must be a known one.
  let kind = algorithm.digest.hash.toDigestKind.get
  case algorithm.scheme
  of csRsaPkcs1:
    key.verifyPkcs1(kind, digest, signature.bytes)
  of csRsaPss:
    let maskKind = algorithm.maskDigest.hash.toDigestKind.get
    key.verifyPss(kind, maskKind, algorithm.saltLen, digest, signature.bytes)
  of csEcdsa:
    key.verifyEcdsa(kind, digest, signature.bytes)
  of csUnknown:
    false

# Doubts about one certificate

func isTrusted(c: Candidate): bool =
  c.place.origin == coTrusted

func isSelfIssued(c: Certificate): bool =
  c.issuer.form == c.subject.form

func dateDoubts(c: Certificate, at: Time): set[TrustDoubt] =
  ## Counts whole seconds, so that the last one belongs to the validity up to its end.
  result = {}
  if at.toUnix < c.notBefore.toUnix:
    result.incl tdNotYetValid
  if at.toUnix > c.notAfter.toUnix:
    result.incl tdExpired

func strengthDoubts(c: Candidate): set[TrustDoubt] =
  ## What is weak or odd about the signature and the key.
  result = {}
  let algorithm = c.certificate.algorithm
  if algorithm.oid == Md5WithRsaOid or algorithm.digest.oid == Md5Oid:
    result.incl tdMd5
  elif not algorithm.isKnown:
    result.incl tdUnknownAlgorithm
  elif algorithm.digest.hash == chSha1:
    result.incl tdSha1
  if c.certificate.faults * {xfOtherAlgorithm, xfParameters} != {}:
    result.incl tdDamaged
  if c.key.isSome:
    if c.key.get.kind == kkRsa and c.key.get.modulusBits < MinRsaBits:
      result.incl tdWeakKey

func commonDoubts(c: Candidate, at: Time): set[TrustDoubt] =
  ## Those that do not depend on where in the way the certificate stands.
  result = c.certificate.dateDoubts(at)
  if c.certificate.unhandledCritical.len > 0:
    result.incl tdCriticalExtension
  if c.certificate.faults * {xfExtension, xfExtensionRepeated} != {}:
    # The part that is not used may have taken a right away.
    result.incl tdDamaged
  if not c.isTrusted:
    result = result + c.strengthDoubts

func signerDoubts(c: Candidate): set[TrustDoubt] =
  result = {}
  if c.key.isNone:
    result.incl tdUnknownKey
  let certificate = c.certificate
  if certificate.keyUsage.isSome:
    if certificate.keyUsage.get * {kuDigitalSignature, kuNonRepudiation} == {}:
      result.incl tdNotForDocuments
  if certificate.extendedKeyUsage.isSome:
    if not certificate.extendedKeyUsage.get.anyIt(it in SigningPurposes):
      result.incl tdNotForDocuments

func issuerDoubts(c: Candidate, below: int): set[TrustDoubt] =
  ## `below` certificates between it and the signer's count for the length of path.
  result = {}
  if c.certificate.basicConstraints.isSome:
    let basic = c.certificate.basicConstraints.get
    if not basic.isCa:
      result.incl tdNotCa
    elif below > basic.maxPath.get(high(int)):
      result.incl tdPathTooLong
  elif not (c.isTrusted and c.certificate.version == 1):
    # Version 1 has no place to say it. Whoever lists such a certificate vouches for it.
    result.incl tdNotCa
  if kuCertSign notin c.certificate.keyUsage.get({kuCertSign}):
    result.incl tdNoCertSign
  if c.unknownKey:
    result.incl tdUnknownKey

# The certificates at hand

proc initCandidate(der: string, place: CertificatePlace, limits: PdfLimits): Candidate =
  ## Raises `PdfError` for a certificate that cannot be read, but not for its key.
  let certificate = der.bytes.parseCertificate(limits)
  result = Candidate(
    place: place,
    certificate: certificate,
    signed: der.substr(certificate.signed.a, certificate.signed.b),
  )
  try:
    result.key = some(readPublicKey(certificate.publicKey.bytes, limits))
  except PdfUnsupportedError:
    result.unknownKey = true
  except PdfError:
    discard # A damaged key fits no signature.

proc add(search: var Search, c: sink Candidate) =
  search.bySubject.mgetOrPut(c.certificate.subject.form, @[]).add search.candidates.len
  search.candidates.add c

proc collect(
    search: var Search,
    signer: string,
    others, trusted: openArray[string],
    limits: PdfLimits,
): tuple[signer: int, unreadable: seq[CertificatePlace]] =
  ## Takes each certificate once, those of the caller first: what a file holds cannot use up the
  ## tries before them. `signer` is the number of the signer's.
  var listed = initTable[string, int]()
    # By the signed bytes, as the rest does not count.
  var seen = initHashSet[string]()
  result.unreadable = @[]
  for i, der in trusted:
    let place = CertificatePlace(origin: coTrusted, index: i)
    try:
      let c = initCandidate(der, place, limits)
      if not listed.hasKeyOrPut(c.signed, search.candidates.len):
        search.add c
    except PdfError:
      result.unreadable.add place

  let first = initCandidate(signer, CertificatePlace(origin: coSigner), limits)
  result.signer = listed.getOrDefault(first.signed, search.candidates.len)
  if result.signer == search.candidates.len:
    search.add first
  seen.incl signer

  for i, der in others:
    if not seen.containsOrIncl(der):
      let place = CertificatePlace(origin: coOthers, index: i)
      try:
        let c = initCandidate(der, place, limits)
        if c.signed notin listed:
          search.add c
      except PdfError:
        result.unreadable.add place

# The search

func hasOtherKeyId(issued, issuer: Certificate): bool =
  ## Whether the two name different keys. One that names none does not disagree.
  issued.authorityKeyId.len > 0 and issuer.subjectKeyId.len > 0 and
    issued.authorityKeyId != issuer.subjectKeyId

func namedIssuers(search: Search, c: Certificate): seq[int] =
  ## Those with the right name, the ones whose key identifier disagrees last.
  result = @[]
  var last: seq[int] = @[]
  for number in search.bySubject.getOrDefault(c.issuer.form):
    if c.hasOtherKeyId(search.candidates[number].certificate):
      last.add number
    else:
      result.add number
  result.add last

proc possibleIssuers(search: Search, c: Candidate, named: openArray[int]): seq[int] =
  ## Those whose key fits the signature. When that cannot be checked, the name must do.
  let algorithm = c.certificate.algorithm
  if algorithm.isKnown:
    let digest = c.signed.digest(algorithm.digest.hash.toDigestKind.get)
    result = @[]
    for number in named:
      if search.candidates[number].unknownKey:
        result.add number
      elif search.candidates[number].key.isSome:
        let key = search.candidates[number].key.get
        if c.certificate.signature.fits(algorithm, digest, key):
          result.add number
  else:
    result = @named

proc findIssuers(search: var Search, number: int) =
  ## Fills in who may have issued this certificate. One that signed itself is among them.
  let named = search.namedIssuers(search.candidates[number].certificate)
  let tried = min(named.len, search.triesLeft)
  search.triesLeft -= tried
  let issuers =
    search.possibleIssuers(search.candidates[number], named.toOpenArray(0, tried - 1))
  if tried < named.len:
    search.cut = true
  elif named.len > 0 and issuers.len == 0:
    search.candidates[number].wrongSignature = true
  search.candidates[number].issuers = issuers
  search.candidates[number].searched = true

func `<`(a, b: Step): bool =
  ## Whether the way `a` is the better one. No way gets better by going on, which the search
  ## relies on.
  var order = cmp(a.counts.sum, b.counts.sum)
  for doubt in TrustDoubt:
    if order == 0:
      order = cmp(a.counts[doubt], b.counts[doubt])
  if order == 0:
    order = cmp(a.otherKeyIds, b.otherKeyIds)
  if order == 0:
    order = cmp(a.length, b.length)
  if order == 0:
    order = cmp(a.number, b.number)
  result = order < 0

func count(step: var Step, doubts: set[TrustDoubt]) =
  step.doubts = doubts
  for doubt in doubts:
    inc step.counts[doubt]

func toIssuer(search: Search, steps: seq[Step], issuer: int, at: Time): Step =
  ## The way on from the last of `steps` to one of its issuers.
  let last = steps[^1]
  let issued = search.candidates[last.candidate].certificate
  result = last
  result.candidate = issuer
  result.previous = steps.high
  inc result.length
  if last.length > 1 and not issued.isSelfIssued:
    inc result.below
  let c = search.candidates[issuer]
  if issued.hasOtherKeyId(c.certificate):
    inc result.otherKeyIds
  result.count(c.commonDoubts(at) + c.issuerDoubts(result.below))

proc findWay(
    search: var Search, signer: int, at: Time
): tuple[steps: seq[Step], last: int] =
  ## Goes on from the best way so far until one reaches a trusted certificate: that is the best
  ## of all. `last` is its end among the steps, or that of the longest way if none does.
  let c = search.candidates[signer]
  var first = Step(candidate: signer, previous: -1, length: 1)
  first.count(c.commonDoubts(at) + c.signerDoubts)
  var waiting = [first].toHeapQueue
  var found = 1
  # By certificate. To come to one again only helps with fewer below it, so circles end.
  var fewestBelow = newSeqWith(search.candidates.len, high(int))
  result = (steps: @[], last: 0)
  var arrived = false
  while waiting.len > 0 and not arrived:
    let step = waiting.pop
    if step.below < fewestBelow[step.candidate]:
      fewestBelow[step.candidate] = step.below
      result.steps.add step
      arrived = search.candidates[step.candidate].isTrusted
      if arrived or step.length > result.steps[result.last].length:
        result.last = result.steps.high
      if not arrived:
        if not search.candidates[step.candidate].searched:
          search.findIssuers(step.candidate)
        for issuer in search.candidates[step.candidate].issuers:
          var next = search.toIssuer(result.steps, issuer, at)
          next.number = found
          inc found
          waiting.push next

func toTrust(search: Search, steps: seq[Step], last: int): Trust =
  result = Trust()
  var at = last
  while at >= 0:
    let c = search.candidates[steps[at].candidate]
    result.way.add TrustLink(
      place: c.place, certificate: c.certificate, assessedDoubts: some(steps[at].doubts)
    )
    at = steps[at].previous
  result.way.reverse()
  var doubts: set[TrustDoubt] = {}
  let ending = search.candidates[steps[last].candidate]
  if not ending.isTrusted:
    doubts.incl tdNoWay
    if ending.wrongSignature:
      result.way[^1].assessedDoubts.get.incl tdSignature
  for link in result.way:
    doubts = doubts + link.doubts
  if search.cut and doubts != {}:
    doubts.incl tdSearchCut
  result.assessedDoubts = some(doubts)

proc findTrust*(
    signer: string,
    others, trusted: openArray[string],
    at: Time,
    limits = PdfLimits(),
    maxTries: Natural = 100,
): Trust =
  ## Looks for a way from the certificate `signer` to one of the `trusted` through the `others`,
  ## which are those that the signature brought along and any that the caller knows. Each string
  ## holds the bytes of one certificate, and their order makes no difference to the doubts. `at`
  ## is the time at which all must be valid, their last second included.
  ##
  ## A trusted certificate ends the way whatever it is: a root, one between or the signer's own.
  ## Its signature and the strength of its key are not looked at, its dates and rights are.
  ##
  ## Who issued a certificate is decided by its signature, among those that bear the issuer's
  ## name. Of several ways the one without a doubt is given, or else the one with the fewest
  ## doubts, each counted for each certificate. Of ways with as many, it is the one with fewer of
  ## the gravest, in the order of `TrustDoubt`, then the one whose key identifiers agree, then the
  ## shortest. When there is no way, the longest that was found is given: its last certificate is
  ## the one whose issuer is missing.
  ##
  ## If the signer's key cannot be read, it has `tdUnknownKey` even when its certificate is listed.
  ## The only key usage checked for an issuer is certificate signing.
  ##
  ## Tries at most `maxTries` issuers, and so checks no more signatures than that. Past it the
  ## answer has `tdSearchCut`, unless a way without a doubt was found.
  ##
  ## Raises `PdfSyntaxError` or `PdfLimitError` when `signer` cannot be read, as
  ## `parseCertificate` does. Any other certificate that cannot be read is among the `unreadable`.
  var search = Search(triesLeft: maxTries)
  let known = search.collect(signer, others, trusted, limits)
  let (steps, last) = search.findWay(known.signer, at)
  result = search.toTrust(steps, last)
  result.unreadable = known.unreadable
