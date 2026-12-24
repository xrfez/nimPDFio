## Reads decimal numbers with exponents of any length.
##
## Before the module existed, importing it failed. With `parseFloat` in the place of
## `parseDecimal`, an exponent of 2^64 counts as 0 on a machine of 64 bits: `longExponents`
## fails. Each condition of the module was removed alone, and the named block failed: something
## before the exponent, a digit first in it, the letter "e", and characters that are all of one
## number: `noLongExponent`; the end of the text: `noLongExponent` too, with an index error; an
## exponent that stops growing: `longExponents`, with an overflow; the digits that work against
## the exponent: `exponentAgainstDigits`; zero times any power, and the sign: `longExponents`.

import std/[assertions, math, parseutils, random, strutils]
import nimPDFio/decimal

const
  Wrapped = "18446744073709551616" ## 2^64, which is 0 in 64 bits.
  Nines = "9".repeat(30)
  Zeros = "0".repeat(20)

proc expect(text: string, count: int, value: float64) =
  ## `count` is 0 for no number.
  var got = -7.0
  let size = parseDecimal(text, got)
  let shown = text.substr(0, 60) & ": " & $size & " characters, " & $got
  doAssert size == count, shown
  doAssert got == (if count == 0: -7.0 else: value), shown

proc expect(text: string, value: float64) =
  expect(text, text.len, value)

block longExponents:
  for power in [Wrapped, Nines, "1000", "9_9_9_9", Zeros & Nines, "9".repeat(5000)]:
    for e in ["e", "E", "e+"]:
      expect "1" & e & power, Inf
      expect "-2.5" & e & power, -Inf
      expect "+.001" & e & power, Inf
      expect "0" & e & power, 0
      expect "-0.00" & e & power, 0
    expect "1e-" & power, 0
    expect "-250E-" & power, 0
    expect "0e-" & power, 0
  # The digits before are 2^64, which is 0 in 64 bits.
  expect Wrapped & "e" & Nines, Inf
  expect Wrapped & "e1000", Inf

block zerosBeforeTheExponent:
  expect "1e" & Zeros & "2", 100
  expect "1e+" & Zeros & "2", 100
  expect "-1.5E-" & Zeros & "1", -0.15
  expect "1_0e" & Zeros & "_2_", 1000
  expect "7e" & Zeros, 7
  expect "1e" & Zeros & "308", 1e308
  expect "1e" & Zeros & "309", Inf
  expect "5e-" & Zeros & "324", 5e-324

block exponentAgainstDigits:
  expect "0." & "0".repeat(449) & "1e0450", 1
  expect "1" & "0".repeat(450) & "e-0450", 1

block noLongExponent:
  expect "", 0, 0
  expect "e" & Nines, 0, 0
  expect "+e" & Nines, 0, 0
  expect "1e", 1, 1
  expect "1e+", 0, 0
  expect "1e_" & Nines, 0, 0
  expect "1x" & Nines, 1, 1
  expect "1.5.2e" & Nines, 3, 1.5
  expect "1-2e" & Nines, 1, 1
  expect "infe" & Nines, 0, 0
  expect "-inf", -Inf

block textAfterTheNumber:
  expect "1e" & Nines & " 2", 32, Inf
  expect "1e" & Zeros & "2e5", 23, 100
  expect "1e-" & Nines & ".5", 33, 0

proc isSame(a, b: float64): bool =
  a == b or (a.isNaN and b.isNaN)

block sameAsParseFloat:
  # No exponent here is long enough to overflow.
  var rng = initRand(11)
  var numbers = 0
  for round in 0 ..< 20_000:
    var text = ""
    for _ in 0 .. rng.rand(11):
      text.add rng.sample("0123456789012345678900+-.._eEeinfa ")
    var ours, theirs = -7.0
    let size = parseDecimal(text, ours)
    doAssert size == parseFloat(text, theirs), text
    doAssert ours.isSame(theirs), text & ": " & $ours & ", not " & $theirs
    numbers += ord(size == text.len)
  doAssert numbers > 2000, $numbers

block zerosChangeNothing:
  var rng = initRand(12)
  for round in 0 ..< 5_000:
    let start =
      rng.sample(["", "-", "+"]) & $rng.rand(99_999) & "." & $rng.rand(999_999_999) & "e" &
      rng.sample(["", "-", "+"])
    let power = $rng.rand(340)
    var short, long = -7.0
    doAssert parseFloat(start & power, short) == start.len + power.len
    expect start & Zeros & power, short
    discard parseDecimal(start & power, long)
    doAssert long == short, start & power
