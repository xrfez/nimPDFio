## Checks which way `findTrust` finds from a signer's certificate to a trusted one, and what it
## doubts. The certificates are in tests/data/certificates.
##
## Each of these was removed alone, and the test failed. The block named is about it:
## that a trusted certificate ends the way: `endsAtTrusted`; that its signature and strength are
## not looked at, and that it is known by its signed bytes: `trustedSignature`; that no way is a
## doubt, and that the longest is given: `noWay`; that a circle ends: `circles`; that each
## certificate is taken once: `tenTimes`; the bound, what is said at it, and that the caller's are
## tried first: `bound`; the number of doubts, the order among them, the length, and coming to a
## certificate again with fewer below it: `fewestDoubts`; the key that made a signature, and the
## doubt about one that fits none: `signatureDecides`; the key identifier: `keyIdentifiers`; each
## side of the dates and the whole last second: `dates`; that an issuer is a CA, and the exception
## for version 1: `issuersMustBeCa`; that it may sign certificates: `issuersMaySignCertificates`;
## the length of path, and that self-issued ones and the signer do not count: `lengthOfPath`; the
## usage, the purposes and each one that is allowed: `signersKey`; critical extensions:
## `criticalExtensions`; damaged and repeated ones, an algorithm told in two ways: `damaged`;
## SHA-1 and both places of MD5: `hashes`; the size of an RSA key: `keys`; a method, a mask or a
## key that is not known: `unknown`; leaving out what cannot be read, and naming it: `unreadable`.
## Removing the signer's missing-key doubt makes `signerPublicKey` fail.
## Removing the default doubt from either type makes `unanswered` or `unfilledLink` fail.
## Leaving the doubts unset in a completed answer makes `endsAtTrusted` fail.

import
  std/
    [assertions, base64, enumutils, options, random, sequtils, strutils, tables, times]
import nimPDFio/[limits, objects]
import nimPDFio/crypto/[chain, x509]
import ./fuzz/fsignchain
import ./makecms except name
import ./makex509

const
  Now = 1_800_000_000 ## In January 2027.
  Sound: set[TrustDoubt] = {}

proc named(names: string): seq[string] =
  names.splitWhitespace.mapIt(Certificates[it])

proc find(
    signer: string, others, trusted: openArray[string], at = Now, maxTries = 100
): Trust =
  findTrust(signer, others, trusted, fromUnix(at), maxTries = maxTries)

proc shown(t: Trust, others, trusted: string): string =
  ## Each certificate of the way by its name, with its doubts, then those of the whole.
  result = ""
  for link in t.way:
    result.add(
      case link.place.origin
      of coSigner:
        "signer"
      of coOthers:
        others.splitWhitespace[link.place.index]
      of coTrusted:
        trusted.splitWhitespace[link.place.index] & "!"
    )
    for doubt in link.doubts:
      result.add "-" & doubt.symbolName.substr(2)
    result.add ' '
  for doubt in t.doubts * {tdNoWay, tdSearchCut}:
    result.add doubt.symbolName.substr(2)
  result = result.strip
  var all = t.doubts * {tdNoWay, tdSearchCut}
  for link in t.way:
    all = all + link.doubts
  doAssert all == t.doubts

proc way(signer, others, trusted: string, at = Now): string =
  Certificates[signer].find(others.named, trusted.named, at).shown(others, trusted)

template expect(signer, others, trusted, answer: string, at = Now) =
  ## The answer is like "signer mid-Expired root! NoWay": the certificates of the way, a trusted
  ## one with "!", each with its doubts, and those of the whole at the end.
  let found = way(signer, others, trusted, at)
  doAssert found == answer, "expected '" & answer & "', got '" & found & "'"

proc changed(name: string, change: proc(parts: var CertificateParts)): string =
  ## A certificate with one part changed after it was signed.
  var parts = splitCertificate(Certificates[name])
  change(parts)
  result = parts.written

proc flipped(name: string): string =
  ## With one bit of the signature turned.
  changed(name) do(parts: var CertificateParts):
    let last = parts.signature.high
    parts.signature[last] = chr(ord(parts.signature[last]) xor 1)

# END: a certificate that the caller lists ends the way, whatever it is

block endsAtTrusted:
  expect("signer", "mid", "root", "signer mid root!")
  expect("signer", "", "mid", "signer mid!")
  expect("signer", "mid", "mid root", "signer mid!")
  expect("signer", "mid", "signer", "signer!")
  expect("lone", "", "lone", "lone!")
  expect("lone", "lone", "lone", "lone!")

block noWay:
  # As far as it went.
  expect("signerTwo", "two one root", "", "signer two one root NoWay")
  expect("signerTwo", "two", "root", "signer two NoWay")
  expect("signer", "", "", "signer NoWay")
  expect("lone", "lone", "root", "signer NoWay")
  # The certificate that is missing is the one of the longest way.
  expect("signer", "midExpired midByTwo two", "", "signer midByTwo two NoWay")

block trustedSignature:
  # The signature of a trusted certificate is not looked at, nor how it was made.
  for name in ["root", "lone"]:
    let signer = if name == "root": "signer" else: name
    let t = Certificates[signer].find(named("mid"), [name.flipped])
    doAssert t.doubts == {} and t.way[^1].place.origin == coTrusted, name
  expect("signerSha256", "", "rsaRootSha1", "signer rsaRootSha1!")
  expect("signerSha256", "", "rsaRootMd5", "signer rsaRootMd5!")
  # A damaged copy in the file is the listed one too.
  let copy = Certificates["signer"].find([flipped("mid")], named("mid"))
  doAssert copy.doubts == {} and copy.way.len == 2

block trustedDatesAndRights:
  expect("signer", "mid", "rootExpired", "signer mid rootExpired!-Expired")
  expect("signer", "mid", "rootNotCa", "signer mid rootNotCa!-NotCa")
  expect("signer", "mid", "rootNoSign", "signer mid rootNoSign!-NoCertSign")
  expect("signer", "mid", "rootCritical", "signer mid rootCritical!-CriticalExtension")
  expect("loneNoRight", "", "loneNoRight", "loneNoRight!-NotForDocuments")

# SEARCH: every candidate of the right name is tried, whatever the order

block anyOrder:
  expect("signerTwo", "two one", "root", "signer two one root!")
  expect("signerTwo", "one two", "root", "signer two one root!")
  expect(
    "signerTwo", "loopA one midTwin two mid", "rootTwin root", "signer two one root!"
  )
  for (others, trusted) in [
    ("midTwin mid", "rootTwin root"), ("mid midTwin", "root rootTwin")
  ]:
    expect("signerNoKeyId", others, trusted, "signer mid root!")
  expect(
    "signerLong", "link0 link1 link2 link3 link4 link5 link6 link7", "root",
    "signer link7 link6 link5 link4 link3 link2 link1 link0 root!",
  )

block circles:
  expect("signerLoop", "loopA loopB loopC", "root", "signer loopA loopB loopC NoWay")
  expect(
    "signerLoop", "loopA loopB loopC loopOut", "root",
    "signer loopA loopB loopOut root!",
  )

block tenTimes:
  # Each counts once. The signer has a doubt, so that a try too few would be told.
  let (mid, root) = (named("mid"), named("root"))
  let signer = Certificates["signerServer"]
  let t = signer.find(mid.cycle(10), root.cycle(10), maxTries = 2)
  doAssert t.doubts == {tdNotForDocuments}
  doAssert t.way.mapIt(it.place.index) == [0, 0, 0]
  # So does a copy of a trusted one with another signature.
  let copy = signer.find([flipped("mid")], mid, maxTries = 1)
  doAssert copy.doubts == {tdNotForDocuments}

block bound:
  var twins: seq[string] = @[]
  for i in 1 .. 200:
    twins.add changed("mid") do(parts: var CertificateParts):
      let last = parts.key.high
      parts.key[last] = chr((ord(parts.key[last]) + i) and 0xff)
  let all = twins & Certificates["mid"]
  let root = named("root")
  const Name = "signerNoKeyId"
  # The right one is the last of 201, and then the root is tried.
  doAssert Certificates[Name].find(all, root, maxTries = 202).doubts == {}
  let short = Certificates[Name].find(all, root, maxTries = 201)
  doAssert short.doubts == {tdNoWay, tdSearchCut} and short.way.len == 2
  # Not that the signature is wrong: that is not known.
  let shorter = Certificates[Name].find(all, root)
  doAssert shorter.doubts == {tdNoWay, tdSearchCut} and shorter.way.len == 1
  doAssert Certificates[Name].find(all, root, maxTries = 0).doubts ==
    {tdNoWay, tdSearchCut}
  # Those of the caller are tried before those of the file.
  doAssert Certificates[Name].find(all, named("mid"), maxTries = 1).doubts == {}
  # With an answer that has a doubt a better one may have been missed.
  let doubtful =
    Certificates["signerServer"].find(named("midTwin"), named("mid"), maxTries = 1)
  doAssert doubtful.doubts == {tdNotForDocuments, tdSearchCut}

  # A name alone, where no signature can be checked, counts as a try too.
  let unchecked = Certificates["signerMd5"].find([], named("rsaRoot"), maxTries = 0)
  doAssert unchecked.doubts == {tdNoWay, tdSearchCut, tdMd5}

block withoutDoubtFirst:
  expect("signer", "midExpired mid", "root", "signer mid root!")
  expect("signer", "mid midExpired", "root", "signer mid root!")
  expect("signer", "midExpired midByOne one", "root", "signer midByOne one root!")
  expect("signer", "mid", "rootExpired root", "signer mid root!")

block fewestDoubts:
  # Two mild ones or a grave one, two or one of them, the milder of one, the shorter way.
  for others in ["midBackwards midNoSign", "midNoSign midBackwards"]:
    expect("signer", others, "root", "signer midNoSign-NoCertSign root!")
  expect(
    "signer", "midExpiredNoSign midNoSign", "root", "signer midNoSign-NoCertSign root!"
  )
  for others in ["midNoSign midExpired", "midExpired midNoSign"]:
    expect("signer", others, "root", "signer midExpired-Expired root!")
  expect("signer", "midByOne one mid", "root", "signer mid root!")
  expect(
    "signer", "midByTwo two midExpired", "oneExpired root",
    "signer midExpired-Expired root!",
  )
  # The better way comes to `one` second, with fewer issuers below it.
  expect(
    "signer", "midByTwo two one", "rootTwoBelow",
    "signer midByTwo two one rootTwoBelow!-PathTooLong",
  )
  expect(
    "signer", "midByTwo two one midByOneExpired", "rootTwoBelow",
    "signer midByOneExpired-Expired one rootTwoBelow!",
  )

block signatureDecides:
  expect("signer", "midTwin", "root", "signer-Signature NoWay")
  expect("signer", "mid", "rootTwin", "signer mid-Signature NoWay")
  # One that signed itself has a signature that fits.
  expect("signer", "mid root", "rootTwin", "signer mid root NoWay")
  let mid = named("mid")
  let root = named("root")
  doAssert flipped("signer").find(mid, root).way[0].doubts == {tdSignature}
  doAssert Certificates["signer"].find([flipped("mid")], root).way[1].doubts ==
    {tdSignature}
  let body = changed("signer") do(parts: var CertificateParts):
    parts.serial = tlv(0x02, "")
  doAssert body.find(mid, root).doubts == {tdNoWay, tdSignature}

block keyIdentifiers:
  # One that disagrees changes nothing when it is the only one.
  expect("signerOtherKeyId", "mid", "root", "signer mid root!")
  # And it puts a candidate last, which shows where no signature can be checked,
  for trusted in ["rsaRootTwin rsaRoot", "rsaRoot rsaRootTwin"]:
    expect("signerMd5", "", trusted, "signer-Md5 rsaRoot!")
  # also when the way over the other one is shorter,
  expect(
    "signerMd5", "rsaRootCrossed", "rsaRootTwin root", "signer-Md5 rsaRootCrossed root!"
  )
  # and in which one is tried first.
  let signer = Certificates["signer"]
  doAssert signer.find([], named("midTwin mid"), maxTries = 1).doubts == {}
  # One that names no key does not disagree.
  proc withoutKeyId(name: string): string =
    changed(name) do(parts: var CertificateParts):
      parts.extensions = extensions(extension("2.5.29.19", hex"30 03 01 01 ff"))

  let right = [Certificates["midTwin"], withoutKeyId("mid")]
  doAssert signer.find([], right, maxTries = 1).doubts == {}
  let wrong = [Certificates["mid"], withoutKeyId("midTwin")]
  let signerNoKeyId = Certificates["signerNoKeyId"]
  doAssert signerNoKeyId.find([], wrong, maxTries = 1).doubts == {}

# NAMES

block names:
  for signer in ["Printable", "Bmp", "Teletex", "Upper", "Blanks"]:
    expect("signer" & signer, "mid", "root", "signer mid root!")
  expect("signerInnerBlanks", "one", "root", "signer one root!")
  expect("signerOtherName", "mid", "root", "signer NoWay")

# DATES

block dates:
  for (at, doubt) in [
    (Now - 1, "-NotYetValid"), (Now, ""), (Now + 1000, ""), (Now + 1001, "-Expired")
  ]:
    expect("signerShort", "mid", "root", "signer" & doubt & " mid root!", at)
    expect("signer", "midShort", "root", "signer midShort" & doubt & " root!", at)
    expect("signer", "mid", "rootShort", "signer mid rootShort!" & doubt, at)
  expect("signerBackwards", "mid", "root", "signer-Expired-NotYetValid mid root!")
  # The last second belongs to it up to its end.
  let late = fromUnix(Now + 1000) + initDuration(milliseconds = 999)
  let t = findTrust(Certificates["signerShort"], named("mid"), named("root"), late)
  doAssert t.doubts == {}

# RIGHTS

block issuersMustBeCa:
  for mid in ["midNoBasic", "midOldVersion", "midNotCa"]:
    expect("signer", mid, "root", "signer " & mid & "-NotCa root!")
  # A trusted one of version 1 may lack it, one of version 3 may not.
  expect("signer", "mid", "rootOldVersion", "signer mid rootOldVersion!")
  expect("signer", "mid", "rootNoBasic", "signer mid rootNoBasic!-NotCa")

block issuersMaySignCertificates:
  expect("signer", "midNoSign", "root", "signer midNoSign-NoCertSign root!")
  expect("signer", "midNoUsage", "root", "signer midNoUsage root!")

block lengthOfPath:
  expect("signerInnerBlanks", "oneLast", "root", "signer oneLast root!")
  expect("signerTwo", "two oneLast", "root", "signer two oneLast-PathTooLong root!")
  expect("signer", "mid", "rootLast", "signer mid rootLast!-PathTooLong")
  # Those that issued themselves do not count.
  expect("signerOneSelf", "oneSelf oneLast", "root", "signer oneSelf oneLast root!")
  expect(
    "signerUnderSelf", "twoUnderSelf oneSelf oneLast", "root",
    "signer twoUnderSelf oneSelf oneLast-PathTooLong root!",
  )

block signersKey:
  for signer in [
    "NonRepudiation", "DigitalSignature", "NoUsage", "Email", "Iso", "Adobe", "Any",
    "ServerEmail",
  ]:
    expect("signer" & signer, "mid", "root", "signer mid root!")
  for signer in ["KeyEncipherment", "CertSign", "Code", "Server"]:
    expect("signer" & signer, "mid", "root", "signer-NotForDocuments mid root!")

block criticalExtensions:
  expect("signerCritical", "mid", "root", "signer-CriticalExtension mid root!")
  expect("signerUncritical", "mid", "root", "signer mid root!")
  for mid in ["midCritical", "midConstrained"]:
    expect("signer", mid, "root", "signer " & mid & "-CriticalExtension root!")

block damaged:
  # What is not used might have said that the key is not for this.
  for signer in ["signerDamaged", "signerRepeated"]:
    expect(signer, "mid", "root", "signer-Damaged mid root!")
  # The algorithm is written in another way beside the signature, which fits all the same.
  let twoWays = changed("signerSha256") do(parts: var CertificateParts):
    parts.algorithm = algorithm("1.2.840.113549.1.1.11")
  doAssert twoWays.find([], named("rsaRoot")).way[0].doubts == {tdDamaged}
  let oddEnd = changed("rsaRoot") do(parts: var CertificateParts):
    parts.algorithm = algorithm("1.2.840.113549.1.1.11")
  doAssert Certificates["signerSha256"].find([], [oddEnd]).doubts == {}

# WEAK

block hashes:
  for signer in ["Sha256", "Sha384", "Sha512", "Pss"]:
    expect("signer" & signer, "", "rsaRoot", "signer rsaRoot!")
    let odd = flipped("signer" & signer).find([], named("rsaRoot"))
    doAssert odd.doubts == {tdNoWay, tdSignature}, signer
  expect("signerSha1", "", "rsaRoot", "signer-Sha1 rsaRoot!")
  expect("signer", "midSha1", "rsaRoot", "signer midSha1-Sha1 rsaRoot!")
  expect("signerMd5", "", "rsaRoot", "signer-Md5 rsaRoot!")
  expect("signer", "midMd5", "rsaRoot", "signer midMd5-Md5 rsaRoot!")
  # SHA-1 is checked, MD5 is not, and is said not to be.
  let sha1 = flipped("signerSha1").find([], named("rsaRoot"))
  doAssert sha1.doubts == {tdNoWay, tdSignature, tdSha1}
  let md5 = flipped("signerMd5").find([], named("rsaRoot"))
  doAssert md5.doubts == {tdMd5} and "was not checked" in $tdMd5
  # MD5 can also stand in the parameters of RSA-PSS.
  let inside = changed("signerPss") do(parts: var CertificateParts):
    parts.algorithm = algorithm(
      "1.2.840.113549.1.1.10",
      tlv(0x30, tlv(0xa0, algorithm("1.2.840.113549.2.5", Null))),
    )
  doAssert inside.find([], named("rsaRoot")).way[0].doubts == {tdMd5, tdDamaged}

block keys:
  expect("signer2048", "mid", "root", "signer mid root!")
  expect("signer2047", "mid", "root", "signer-WeakKey mid root!")
  expect("signerBy1024", "mid1024", "root", "signer mid1024-WeakKey root!")
  # Whoever lists a certificate vouches for its key.
  expect("signerByRoot1024", "", "root1024", "signer root1024!")
  expect("signer2047", "", "signer2047", "signer2047!")

block unknown:
  expect("signerSha224", "", "rsaRoot", "signer-UnknownAlgorithm rsaRoot!")
  expect("signerEd", "", "edRoot", "signer-UnknownAlgorithm edRoot!-UnknownKey")
  expect("signerKoblitz", "", "koblitzRoot", "signer koblitzRoot!-UnknownKey")
  # A mask with a hash that cannot be checked.
  let mask = changed("signerPss") do(parts: var CertificateParts):
    let sha256 = tlv(0xa0, algorithm("2.16.840.1.101.3.4.2.1", Null))
    let sha224 = algorithm("2.16.840.1.101.3.4.2.4", Null)
    let mgf1 = tlv(0xa1, algorithm("1.2.840.113549.1.1.8", sha224))
    parts.algorithm = algorithm("1.2.840.113549.1.1.10", tlv(0x30, sha256, mgf1))
  doAssert mask.find([], named("rsaRoot")).way[0].doubts ==
    {tdUnknownAlgorithm, tdDamaged}

block signerPublicKey:
  # OpenSSL test certificates. The RSA root signed the Ed25519 signer's certificate.
  let root = decode(
    "MIIDDjCCAfagAwIBAgIBATANBgkqhkiG9w0BAQsFADAYMRYwFAYDVQQDDA1UZXN0IFJTQSBSb290" &
      "MB4XDTI2MTIyNDExNDQwMloXDTM2MTIyMTExNDQwMlowGDEWMBQGA1UEAwwNVGVzdCBSU0EgUm9v" &
      "dDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAMQDPFNSqTnft49cAlR+nYZBxw9oqQKI" &
      "rm00jOuTavEK8xHw8hqsf53b9N+Qh8DTO9NQNMLg+kicWVu3Xe5my5m38sgDfrqClD5OjgocthSv" &
      "rY8KO67yI+cjeznoIAWw2EG9XnEFZ9HwzQ8ivjX6BLd0LWJmHpnbGrmB2boTo0/BcMfmyJLbZwqU" &
      "0UNs+9pAU+FZ+wUDpHuX9tLovjB012n/iIFIYQi3UBrCj26COxTIJkzRFkh/0X3mQbfvfSewYTqs" &
      "yQag56hKgxC8uE49V9w4ycLUYfI0NmIDepyyuK6TLrMD5g4GjdCiv5insx8xjvb4o+rHP0CYLS99" &
      "JIN9+YkCAwEAAaNjMGEwHQYDVR0OBBYEFHvSd4Ubq/gM5SlqTL/mpwzuEmQFMB8GA1UdIwQYMBaA" &
      "FHvSd4Ubq/gM5SlqTL/mpwzuEmQFMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgIEMA0G" &
      "CSqGSIb3DQEBCwUAA4IBAQBEOsh1uP7YEtmo+ikIjEJr1xOjz1XOsQhWN4653A6Jnb4lXxomMCgm" &
      "TKEaDQV/EH4uBxEczhknzqgN3RxZWs2DbKOg5fXIYdso+0h7BHZdHzqXX2Ohx1sGgDVdtV5VRA6m" &
      "Kh+uD3ylAgKXtaW0ONkPvDhTpEV3PuihEJqJHtMqIx9Htah0ONwe28AaTXyxwfraFrpSHBUkEhDV" &
      "ZkXEuKza4ONGtQ5pBL0umH2ytBWAWJ9W3Z9CsEq2wGbOJs9zL7WTsYyklcNYIuhqYdMEgy1re3kd" &
      "4VfkxXrZVnYefy0i3FzEjK2nxEUBBn1lYeQS9jo8zRFBkKV85aZAJt9t+J7q"
  )
  let signer = decode(
    "MIIBrzCBmAIBAjANBgkqhkiG9w0BAQsFADAYMRYwFAYDVQQDDA1UZXN0IFJTQSBSb290MB4XDTI2" &
      "MTIyNDExNDQwMloXDTM2MTIyMTExNDQwMlowHjEcMBoGA1UEAwwTVGVzdCBFZDI1NTE5IFNpZ25l" &
      "cjAqMAUGAytlcAMhAAwDvf9/C6OmsC2DDQRp3eTQS5rzCHLq9b9DHDt38XdfMA0GCSqGSIb3DQEB" &
      "CwUAA4IBAQA5ndrxzfldqCCwUhciQCvXATBsucOvbawhkNcpdqd9uv+mpM2C9sSkghAyyQQhWC7g" &
      "r0qSceUF9feD92ll4G8//mZHPSiFTrDVtyWLcZZjc49ENkpWIQOOeF1QWUZx212SVdBIcqHnr1jC" &
      "CDKopiPkogV8HCKqCGT13lYpgbg4JT0CGLEWy9tlM25xjuZESz7j+Fw/630LXwTV5ufbOzCF+85J" &
      "4w6jrjEMFoZCrt7JaEaP2A8Po99O2GslIsoSmTYrVxmeF7Ab2/YKM7WJI4vntUaqkkZNwppjdKci" &
      "I9xRDBUTei1QwQNonJPya+c6PauWgrnbopbRA6ch154zWQ27"
  )
  let found = signer.find([], [root])
  doAssert found.shown("", "root") == "signer-UnknownKey root!"

  let damaged = changed("signer") do(parts: var CertificateParts):
    parts.key = tlv(0x30, Null)
  let listed = damaged.find([], [damaged])
  doAssert listed.shown("", "signer") == "signer!-UnknownKey"

# What is handed over

block unanswered:
  var answer: Trust
  doAssertRaises PdfSyntaxError:
    answer = "odd".find([], [])
  doAssert answer.doubts == {tdNoWay}, "a failed assignment leaves the default doubt"
  doAssert Trust().doubts == {tdNoWay}
  doAssert default(Trust).doubts == {tdNoWay}
  answer = Certificates["signer"].find(named("mid"), named("root"))
  let previous = answer
  doAssertRaises PdfSyntaxError:
    answer = "odd".find([], [])
  doAssert answer.doubts == previous.doubts and answer.way.len == previous.way.len

block unfilledLink:
  var empty: TrustLink
  doAssert empty.doubts == {tdNoWay}, "an unfilled link has a default doubt"
  doAssert TrustLink().doubts == {tdNoWay}
  doAssert default(TrustLink).doubts == {tdNoWay}
  let t = Certificates["signer"].find(named("mid"), named("root"))
  let link = t.way[0]
  doAssert link.doubts == {}

block unreadable:
  let (mid, root) = (Certificates["mid"], Certificates["root"])
  let t = Certificates["signer"].find(["", mid, mid.substr(1)], ["odd", root])
  doAssert t.doubts == {} and t.way.mapIt(it.place.index) == [0, 1, 1]
  doAssert t.unreadable ==
    @[
      CertificatePlace(origin: coTrusted, index: 0),
      CertificatePlace(origin: coOthers, index: 0),
      CertificatePlace(origin: coOthers, index: 2),
    ]
  doAssertRaises PdfSyntaxError:
    discard find("odd", [mid], [root])
  doAssertRaises PdfLimitError:
    discard findTrust(
      Certificates["signer"], [mid], [root], fromUnix(Now), PdfLimits(maxDepth: 3)
    )
  # A key that cannot be read signed nothing, and is no reason to leave a certificate out.
  let noKey = changed("mid") do(parts: var CertificateParts):
    parts.key = tlv(0x30, Null)
  let other = Certificates["signer"].find([noKey], [root])
  doAssert other.doubts == {tdNoWay, tdSignature} and other.unreadable.len == 0

block facts:
  let t = Certificates["signer"].find(named("mid"), named("root"))
  doAssert t.way.mapIt(it.certificate.subject.text) == ["Signer", "Mid", "Root"]
  var texts: seq[string] = @[]
  for doubt in TrustDoubt:
    doAssert ' ' in $doubt and $doubt notin texts
    texts.add $doubt

block fuzzTwin:
  # The checks of the fuzz target: its seeds, whole, changed and mixed.
  var rng = initRand(31)
  let seeds = chainSeeds()
  for seed in seeds:
    checkChain(seed)
    for _ in 1 .. 8:
      var odd = seed & rng.sample(seeds).substr(2)
      for _ in 0 .. rng.rand(3):
        odd[rng.rand(odd.high)] = rng.rand(char)
      checkChain(odd)
  checkChain("")
