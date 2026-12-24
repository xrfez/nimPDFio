## Certificates that openssl made, as text, and the parts of one that a caller can change one by
## one. All names in them are invented, and the keys were thrown away.

import std/[base64, strutils]
import nimPDFio/crypto/der
import ./makecms

export hex, tlv, endless, oid, algorithm, Null

type CertificateParts* = object
  ## The whole values that a certificate is made of. An empty one is left out.
  version*, serial*, inside*, issuer*, dates*, subject*, key*: string
  uniqueIds*, extensions*, algorithm*, signature*: string

const
  Root* = decode(
    "MIIBsjCCAVigAwIBAgIBATAKBggqhkjOPQQDAjA/MQswCQYDVQQGEwJaWjEcMBoGA1UECgwTSW52ZW50" &
      "ZWQgVGVzdCBXb3JrczESMBAGA1UEAwwJVGVzdCBSb290MB4XDTI2MTIyNDA3NDMyMFoXDTQ2MTIxOTA3" &
      "NDMyMFowPzELMAkGA1UEBhMCWloxHDAaBgNVBAoME0ludmVudGVkIFRlc3QgV29ya3MxEjAQBgNVBAMM" &
      "CVRlc3QgUm9vdDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABDk4z2WYWbVFpLslk/V583ymuPYr4Y9O" &
      "qUX5PJ/Dza7qAvkd6z2BVEvf05B5kZtPdj0BI7j9f9zUpOZCox27ZkijRTBDMBIGA1UdEwEB/wQIMAYB" &
      "Af8CAQEwDgYDVR0PAQH/BAQDAgEGMB0GA1UdDgQWBBSKrDjQlYiwpOFdlVKKw9j2KCRPrzAKBggqhkjO" &
      "PQQDAgNIADBFAiBPaMez/rOvMr1F63v/H3iZaqEs2LHRpJfC1rEkbGr0RQIhAPTweE8ATWTrK49VROPl" &
      "LFliFe43JqZyNcz+Zy77DtWB"
  ) ## Version 3, P-256, signed by itself. A CA that allows one further CA below it.
  Mid* = decode(
    "MIICRTCCAeqgAwIBAgIQAPHi08S1ppeId2ZVRDMiETAKBggqhkjOPQQDAjA/MQswCQYDVQQGEwJaWjEc" &
      "MBoGA1UECgwTSW52ZW50ZWQgVGVzdCBXb3JrczESMBAGA1UEAwwJVGVzdCBSb290MB4XDTI2MTIyNDA3" &
      "NDMyMFoXDTQ2MDIyMjA3NDMyMFowPjELMAkGA1UEBhMCWloxHDAaBgNVBAoME0ludmVudGVkIFRlc3Qg" &
      "V29ya3MxETAPBgNVBAMMCFRlc3QgTWlkMIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQC8YhfZyCtZ" &
      "vvweb1EGCvT2xsDadXikMfTs7m4+TXswpjtcLuLRftXZv1VM6FAGBXXgzr5QNBJB3HzF5NALgE3+F+A/" &
      "cAvMx81eC8Wgb44z8JGEt1QyqIPMyt6Y2dEjuUwYgcvoux8c5QuLGcqbeGkkh4lnmzN7Enl5DtjoZoqL" &
      "5QIDAQABo4GBMH8wEgYDVR0TAQH/BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFNdO" &
      "jCbdJLjf/++rU7tWMzCycHnFMB8GA1UdIwQYMBaAFIqsONCViLCk4V2VUorD2PYoJE+vMBkGA1UdIAEB" &
      "/wQPMA0wCwYJKwYBBAGGjR8HMAoGCCqGSM49BAMCA0kAMEYCIQCIN96kHQkgLKQkzTc9alJZGRbmILxc" &
      "avKrOEIRnu4w5AIhAKLhx2idgERKYeQpBhiVsnU0XKfAtT0sWgoOM+42ZZ6y"
  )
    ## Signed by `Root`: a CA with an RSA key, a serial number of 16 bytes and critical policies.
  Signer* = decode(
    "MIICUTCCAbqgAwIBAgICEmcwDQYJKoZIhvcNAQELBQAwPjELMAkGA1UEBhMCWloxHDAaBgNVBAoME0lu" &
      "dmVudGVkIFRlc3QgV29ya3MxETAPBgNVBAMMCFRlc3QgTWlkMB4XDTI2MTIyNDA3NDMyMFoXDTQzMDUy" &
      "OTA3NDMyMFowcjELMAkGA1UEBhMCWloxJjANBgNVBAsMBlfDvHJrczAVBgNVBAoMDkludmVudGVkLCBU" &
      "ZXN0MRYwFAYDVQQDDA1ab8OrIEJlaXNwaWVsMSMwIQYJKoZIhvcNAQkBFhR6b2VAaW52ZW50ZWQuaW52" &
      "YWxpZDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABKhDXVO/LVZXRSuPPdSTw9kZLnwFWdLdLY/ygRYV" &
      "IzKNwMU1riSn5EOpTQJXIxcr1Rm6SLFfcCpGt6+HaOmy27mjcTBvMA4GA1UdDwEB/wQEAwIGwDAdBgNV" &
      "HSUEFjAUBggrBgEFBQcDBAYIKwYBBQUHAyQwHQYDVR0OBBYEFDB8PxCcit9+/WpW+ttJgWxn+pLgMB8G" &
      "A1UdIwQYMBaAFNdOjCbdJLjf/++rU7tWMzCycHnFMA0GCSqGSIb3DQEBCwUAA4GBAHjnYrZzlFHi3AB4" &
      "BzeSu3QUnhHRqfXJgB+v7RxsUlWtXl6JjEnMRdwFjZN5KTKf7H5nc6fGRRyjGg4Ccob2J0mUJRk8hn3o" &
      "CWyBZfvR988hX4axsv13p6ORHixvZmI/3L6cpCtX+t2VnPW2niUMhaI4hfIYkzm0Dl5IcH4bmYzd"
  )
    ## Signed by `Mid`: for signatures and e-mail. The subject has letters past ASCII, a comma
    ## and two parts in one step.
  Pss* = decode(
    "MIICfDCCAbagAwIBAgIBBzA8BgkqhkiG9w0BAQowL6APMA0GCWCGSAFlAwQCAgUAoRwwGgYJKoZIhvcN" &
      "AQEIMA0GCWCGSAFlAwQCAgUAMDcxHDAaBgNVBAoME0ludmVudGVkIFRlc3QgV29ya3MxFzAVBgNVBAsM" &
      "Dk5vIENvbW1vbiBOYW1lMB4XDTI2MTIyNDA3NDMyMFoXDTQ2MTIxOTA3NDMyMFowNzEcMBoGA1UECgwT" &
      "SW52ZW50ZWQgVGVzdCBXb3JrczEXMBUGA1UECwwOTm8gQ29tbW9uIE5hbWUwgZ8wDQYJKoZIhvcNAQEB" &
      "BQADgY0AMIGJAoGBAMPq2pyPF5a5lyHmB+AyEoJEGPeO98EUm0D8h6IrlSDm/7ORJHSvK+ZMx8JNzRmR" &
      "zWz487NSSXR3wwfQdSzZgotAVs4144V1d56XIa0pmr4gOUPiTRYqx+yLK9aMEGzmptLpgR4ZRqdVQ+XV" &
      "icYEochX8CMXj7gmJKWMBMvh3PANAgMBAAGjOjA4MAkGA1UdEwQCMAAwDAYDVR0PBAUDAwcJgDAdBgNV" &
      "HQ4EFgQUG8ZYf/bIs6u17GV038QHNHNflqAwPAYJKoZIhvcNAQEKMC+gDzANBglghkgBZQMEAgIFAKEc" &
      "MBoGCSqGSIb3DQEBCDANBglghkgBZQMEAgIFAAOBgQBTYC6a1LA0MRSySMKjgmQ6GpgreBAZOqy5hq6Y" &
      "ZrOhvmvzpmUJ4DNVBQnmlyjlYnHBj5TCAWwUSFLdZ75uGypG7D5GzUo9uuZe2ualyc1jrvuITllFU2/n" &
      "Ii1loPompC/gDQjDF9oXUr6hCay8oRo9/CAKgipPv2FwCzfDM72+XQ=="
  ) ## Signed by itself with RSA-PSS, SHA-384 and 20 bytes of salt. No common name.
  Old* = decode(
    "MIIBSTCBzwIBCTAKBggqhkjOPQQDAzASMRAwDgYDVQQDDAdPbGQgV2F5MB4XDTI2MTIyNDA3NDMyMFoX" &
      "DTQ2MTIxOTA3NDMyMFowEjEQMA4GA1UEAwwHT2xkIFdheTB2MBAGByqGSM49AgEGBSuBBAAiA2IABBxp" &
      "GrRdhy5dkFVDxvW5N+AZsWbIOo5TEgvL2gmaIl0UdiaGHDp3Ro4gjZHzhUUJZbTIUirZYekQvNu0ITzN" &
      "h7cCtGUJezGozVm9bfhC0tk0iVnx7XQmPeqWeSM7WqqkNjAKBggqhkjOPQQDAwNpADBmAjEAnIxqm7J8" &
      "ymV06bAe0JzFxrKE+Z0HVAWFor63w8arf4ZnSh9jjTk4FUWvab99O4lZAjEAlnjxmMDfSXVhuoj+1XfH" &
      "AdWoT8BJWa4nkSj1hSDNJjaLB/+vII98NpVgThZpqkt2"
  ) ## Version 1, P-384, signed by itself.
  Late* = decode(
    "MIIB0zCCAXmgAwIBAgIB+zAKBggqhkjOPQQDAjA/MQswCQYDVQQGEwJaWjEcMBoGA1UECgwTSW52ZW50" &
      "ZWQgVGVzdCBXb3JrczESMBAGA1UEAwwJVGVzdCBSb290MCAXDTI2MTIyNDA3NDMyMFoYDzIwODEwOTI2" &
      "MDc0MzIwWjAAMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEmb2q9U1rZ6fVtWQtRf0HCgtt9mTGOLK7" &
      "bVN4uOEmNLn8o1hWSvXLEiquANSKGby7WM3kiJ9ZQURsfY13yR0yVqOBojCBnzAlBgNVHREBAf8EGzAZ" &
      "gRdzaWduZXJAaW52ZW50ZWQuaW52YWxpZDAiBgNVHR4BAf8EGDAWoBQwEoEQaW52ZW50ZWQuaW52YWxp" &
      "ZDASBgkrBgEEAYaNHwEBAf8EAgUAMB0GA1UdDgQWBBR2wzF8HctoKmunfx6t8bGhIz10KDAfBgNVHSME" &
      "GDAWgBSKrDjQlYiwpOFdlVKKw9j2KCRPrzAKBggqhkjOPQQDAgNIADBFAiEAqZTyymPWf9ogNopJMemc" &
      "aIlGocOqJc++8FY4Ma2gTiICIGPuY/Xf298J2GJPJcLK5ZElBUrkjzLUg9Geq3qopYWt"
  )
    ## Signed by `Root`: valid until 2081, serial number -5, no subject, and critical extensions
    ## that nobody or not everybody knows.

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc splitCertificate*(certificate: string): CertificateParts =
  ## Takes a sound certificate apart.
  result = CertificateParts()
  var outer = initDerCursor(certificate.bytes)
  var whole = outer.next(certificate.bytes).enter

  proc take(c: var DerCursor): string =
    let place = c.next(certificate.bytes).whole
    result = certificate.substr(place.a, place.b)

  var signed = whole.next(certificate.bytes).enter
  result.version = signed.take
  if result.version[0] == '\x02': # Version 1 is not written.
    swap(result.serial, result.version)
  else:
    result.serial = signed.take
  result.inside = signed.take
  result.issuer = signed.take
  result.dates = signed.take
  result.subject = signed.take
  result.key = signed.take
  if signed.hasMore:
    result.extensions = signed.take
  result.algorithm = whole.take
  result.signature = whole.take

func written*(p: CertificateParts): string =
  let signed = tlv(
    0x30, p.version, p.serial, p.inside, p.issuer, p.dates, p.subject, p.key,
    p.uniqueIds, p.extensions,
  )
  result = tlv(0x30, signed, p.algorithm, p.signature)

func extension*(number, value: string, critical = false): string =
  tlv(0x30, oid(number), (if critical: hex"01 01 ff" else: ""), tlv(0x04, value))

func extensions*(list: varargs[string]): string =
  tlv(0xa3, tlv(0x30, list))

func namePart*(number: string, lead: int, value: string): string =
  ## One attribute of a name, with the tag `lead` on its value.
  tlv(0x30, oid(number), tlv(lead, value))

func name*(parts: varargs[string]): string =
  ## A name with one attribute in each step.
  var steps = ""
  for part in parts:
    steps.add tlv(0x31, part)
  result = tlv(0x30, steps)
