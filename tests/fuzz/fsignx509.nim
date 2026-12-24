## Checks that any bytes, read as a certificate, give a `PdfError` or a plain value: its parts
## stand in the data, its texts are UTF-8, its names have one form however they are written, and
## bytes behind it change nothing but the fault that names them.
##
## Build and run it with `nim fuzz fsignx509`.

import std/[assertions, options, strutils, unicode]
import nimPDFio/crypto/[cms, der, x509]
import nimPDFio/objects
import ../makecms except name
import ../makex509

func certificateSeeds*(): seq[string] =
  ## The certificates of openssl, and one with what they lack.
  result = @[Root, Mid, Signer, Pss, Old, Late]
  var parts = CertificateParts(
    version: hex"a0 03 02 01 02",
    serial: hex"02 01 00",
    inside: algorithm(RsaOid, Null),
    issuer: name(
      namePart("2.5.4.3", 0x1e, "\0Z\0o\0\xeb"),
      namePart("2.5.4.10", 0x14, " Zo\xeb  B ") & namePart("2.5.4.5", 0x02, "1"),
    ),
    dates: tlv(0x30, tlv(0x17, "3401010000Z"), tlv(0x18, "20340101000000.5+01")),
    subject: name(namePart("2.5.4.3", 0x0c, "\xeb"), namePart("1.2.3", 0x13, "x")),
    key: tlv(0x30, algorithm(RsaOid, Null), tlv(0x03, "\0key")),
    uniqueIds: tlv(0x81, "\0a") & tlv(0x82, "\0b"),
    algorithm: algorithm(PssOid),
    signature: hex"03 02 01 02",
  )
  parts.extensions = extensions(
    extension("2.5.29.15", hex"03 02 07 80", critical = true),
    extension("2.5.29.15", hex"03 02 06 40"),
    extension("2.5.29.19", hex"30 03 02 01 ff", critical = true),
    extension("2.5.29.35", tlv(0x30, tlv(0xa1, tlv(0xa4, Issuer)), tlv(0x82, "1"))),
    extension("2.5.29.37", tlv(0x30)),
  )
  result.add parts.written & "behind"
  result.add endless(0x30, parts.written.substr(4))

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc checkOneValue(data: string) =
  var c = initDerCursor(data.bytes)
  discard c.expect(data.bytes, DerSequence)
  c.expectEnd()

proc checkName(name: CertificateName, signed: string) =
  doAssert name.der in signed
  checkOneValue(name.der)
  doAssert validateUtf8(name.text) == -1, "a text that is no UTF-8"
  if name.der.len == 2:
    doAssert name.form == "" and name.text == ""

proc checkCertificate*(data: string) {.raises: [].} =
  try:
    let c = data.bytes.parseCertificate
    doAssert c.signed.a > 0 and c.signed.b < data.high
    let signed = data.substr(c.signed.a, c.signed.b)
    checkOneValue(signed)
    checkOneValue(c.publicKey)
    doAssert c.publicKey in signed
    doAssert c.serial.len > 0 and c.serial in signed
    c.issuer.checkName(signed)
    c.subject.checkName(signed)
    if c.issuer.der == c.subject.der:
      doAssert c.issuer == c.subject
    doAssert c.version in 0 .. 3
    doAssert c.version > 0 or xfVersion in c.faults
    if c.basicConstraints.isSome:
      doAssert c.basicConstraints.get.maxPath.get(0) >= 0
    if c.faults * {xfUnknownAlgorithm, xfParameters} == {}:
      doAssert c.algorithm.scheme != csUnknown and c.algorithm.digest.hash != chUnknown
    doAssert xfSignature notin c.faults or c.signature == ""

    var longer = parseCertificate(bytes(data & "\0"))
    doAssert xfTrailing in longer.faults
    if xfTrailing notin c.faults:
      longer.faults.excl xfTrailing
    doAssert $longer == $c, "bytes behind the end change something"
  except PdfError:
    discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in certificateSeeds():
      writeFile(corpus / ("x509-" & $i), seed)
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
      checkCertificate(input)
      result = 0
