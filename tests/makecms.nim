## Writes signature data (CMS SignedData) in parts that a caller can change one by one, so that
## tests get every odd kind without a tool or a key. Nothing in it is a real signature.

import std/strutils
import ./fuzz/fsignder

export hex, tlv, endless

type
  SignerParts* = object
    ## The whole values that a signer is made of. An empty one is left out.
    version*, id*, digest*, signed*, algorithm*, signature*, unsigned*: string

  SignatureParts* = object ## The same for signature data.
    version*, digests*, content*, certificates*, revocations*, signers*: string

const
  DataOid* = "1.2.840.113549.1.7.1"
  Sha1Oid* = "1.3.14.3.2.26"
  Sha256Oid* = "2.16.840.1.101.3.4.2.1"
  Sha384Oid* = "2.16.840.1.101.3.4.2.2"
  Sha512Oid* = "2.16.840.1.101.3.4.2.3"
  RsaOid* = "1.2.840.113549.1.1.1"
  PssOid* = "1.2.840.113549.1.1.10"
  Mgf1Oid* = "1.2.840.113549.1.1.8"
  ContentTypeOid* = "1.2.840.113549.1.9.3"
  MessageDigestOid* = "1.2.840.113549.1.9.4"
  SigningTimeOid* = "1.2.840.113549.1.9.5"
  SigningCertificateOid* = "1.2.840.113549.1.9.16.2.12"
  SigningCertificateV2Oid* = "1.2.840.113549.1.9.16.2.47"
  TimestampOid* = "1.2.840.113549.1.9.16.2.14"
  Null* = "\x05\x00"
  Issuer* = tlv(0x30, tlv(0x31, tlv(0x30, hex"06 03 55 04 03", tlv(0x0c, "Issuer"))))
  Digest* = 'd'.repeat(32) ## The digest that `goodAttributes` state.

func oid*(text: string): string =
  ## An OBJECT IDENTIFIER from its text.
  var numbers: seq[int] = @[]
  for number in text.split('.'):
    numbers.add parseInt(number)
  numbers[1] += numbers[0] * 40
  var content = ""
  for number in numbers[1 ..^ 1]:
    for shift in countdown(56, 7, 7):
      if number shr shift > 0:
        content.add char(0x80 or (number shr shift and 0x7f))
    content.add char(number and 0x7f)
  result = tlv(0x06, content)

func algorithm*(number: string, parameters = ""): string =
  tlv(0x30, oid(number), parameters)

func attribute*(number: string, values: varargs[string]): string =
  tlv(0x30, oid(number), tlv(0x31, values))

func goodAttributes*(): seq[string] =
  ## Content type, signing time and message digest, in DER's order.
  @[
    attribute(ContentTypeOid, oid(DataOid)),
    attribute(SigningTimeOid, tlv(0x17, "261224101112Z")),
    attribute(MessageDigestOid, tlv(0x04, Digest)),
  ]

func initSignerParts*(): SignerParts =
  ## A signer without a fault: SHA-256 and RSA, with signed attributes.
  SignerParts(
    version: hex"02 01 01",
    id: tlv(0x30, Issuer, hex"02 02 00 99"),
    digest: algorithm(Sha256Oid, Null),
    signed: tlv(0xa0, goodAttributes()),
    algorithm: algorithm(RsaOid, Null),
    signature: tlv(0x04, "signature"),
  )

func written*(p: SignerParts): string =
  tlv(0x30, p.version, p.id, p.digest, p.signed, p.algorithm, p.signature, p.unsigned)

func initSignatureParts*(signers: varargs[string]): SignatureParts =
  ## Detached signature data that list SHA-256 and hold one certificate, which is none.
  SignatureParts(
    version: hex"02 01 01",
    digests: tlv(0x31, algorithm(Sha256Oid, Null)),
    content: tlv(0x30, oid(DataOid)),
    certificates: tlv(0xa0, tlv(0x30, "certificate")),
    signers: tlv(0x31, signers),
  )

func written*(p: SignatureParts): string =
  let signed =
    tlv(0x30, p.version, p.digests, p.content, p.certificates, p.revocations, p.signers)
  result = tlv(0x30, oid("1.2.840.113549.1.7.2"), tlv(0xa0, signed))

func pssParameters*(hash, maskHash: string, saltLen: int): string =
  tlv(
    0x30,
    tlv(0xa0, algorithm(hash, Null)),
    tlv(0xa1, algorithm(Mgf1Oid, algorithm(maskHash, Null))),
    tlv(0xa2, tlv(0x02, $char(saltLen))),
  )

func ownCertificate*(hashAlgorithm, hash: string): string =
  ## The value of a signing-certificate attribute. The first version has no `hashAlgorithm`.
  tlv(0x30, tlv(0x30, tlv(0x30, hashAlgorithm, tlv(0x04, hash))))
