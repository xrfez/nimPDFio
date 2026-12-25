## Joins what the two places of a file say about it, its `/Info` dictionary and its XMP
## packet: tells which texts and dates mean the same, and which standards the file claims.

import std/[options, parseutils, sequtils, strutils]
from std/times import Month, getDayOfYear
import ../textstring
import ./xmp

type
  InfoPlace* = enum
    ## Where a file says something about itself.
    ipNowhere = "nowhere"
    ipInfo = "/Info"
    ipPacket = "the XMP packet"

  Standard* = enum
    ## A standard that narrows what a PDF file may hold.
    stPdfA = "PDF/A" ## For archives.
    stPdfUa = "PDF/UA" ## For readers of any ability.
    stPdfX = "PDF/X" ## For print shops.

  StandardClaim* = object
    ## A standard that a file says it follows. Nothing has checked whether it does.
    standard*: Standard
    name*: string
      ## What is claimed, such as `PDF/A-2b`, `PDF/UA-1` or `PDF/X-4`. Put together from
      ## `part` and `level` for the packet's PDF/A and PDF/UA, else as the file writes it.
    part*: string
      ## The part of PDF/A or PDF/UA, such as `2`. Empty for PDF/X, and for a name in
      ## `/Info` that is not of the form `PDF/A-1b:2005`.
    level*: string ## The level of PDF/A in capitals, such as `B`. Part 4 may have none.
    places*: set[InfoPlace] ## Both when `/Info` and the packet claim the same.

const Blanks = Whitespace + {'\0'}

func isBlank*(text: string): bool =
  ## True for a text of nothing but blanks, and for an empty one.
  text.allCharsInSet(Blanks)

func sameText*(a, b: string): bool =
  ## True when two texts differ at most in blanks: those at the ends do not count, and any
  ## others between two words are as good as one, since XML itself changes line ends.
  var i = a.skipWhile(Blanks)
  var j = b.skipWhile(Blanks)
  result = true
  while result and i < a.len and j < b.len:
    if a[i] in Blanks and b[j] in Blanks:
      i += a.skipWhile(Blanks, i)
      j += b.skipWhile(Blanks, j)
    else:
      result = a[i] == b[j]
      inc i
      inc j
  result =
    result and i + a.skipWhile(Blanks, i) == a.len and
    j + b.skipWhile(Blanks, j) == b.len

func listed*(authors: openArray[string], separator: string): string =
  ## Writes the authors of a packet as one text, each without the blanks at its ends.
  authors.mapIt(it.strip(chars = Blanks)).filterIt(it.len > 0).join(separator)

func seconds(date: PdfDate): int64 =
  ## Counts from the start of the year 1, as if the date were in UTC.
  let before = date.year - 1
  let days =
    365 * before + before div 4 - before div 100 + before div 400 +
    getDayOfYear(date.day, Month(date.month), date.year)
  result = ((days * 24 + date.hour) * 60 + date.minute) * 60 + date.second

func sameMoment*(a, b: PdfDate): bool =
  ## True when two dates name the same second. Unless both tell their zone, nobody can say
  ## how far apart they are, so their fields are compared as they stand.
  var apart = a.seconds - b.seconds
  if a.offsetMinutes.isSome and b.offsetMinutes.isSome:
    apart -= 60 * (a.offsetMinutes.get - b.offsetMinutes.get)
  result = apart == 0

func packetClaims*(fields: XmpFields): seq[StandardClaim] =
  ## Lists the claims of a packet, at most one of each standard. A level of PDF/A without
  ## a part claims nothing.
  result = @[]
  for (standard, part, level) in [
    (stPdfA, fields.pdfaPart.strip, fields.pdfaLevel.strip),
    (stPdfUa, fields.pdfuaPart.strip, ""),
  ]:
    if part.len > 0:
      result.add StandardClaim(
        standard: standard,
        name: $standard & "-" & part & level.toLowerAscii,
        part: part,
        level: level.toUpperAscii,
        places: {ipPacket},
      )
  let version = fields.pdfxVersion.strip
  if version.len > 0:
    result.add StandardClaim(standard: stPdfX, name: version, places: {ipPacket})

func infoClaim*(standard: Standard, text: string): StandardClaim =
  ## Reads what an entry of `/Info` claims, such as `PDF/A-1b:2005` or `PDF/X-4`.
  result = StandardClaim(
    standard: standard, name: text.strip(chars = Blanks), places: {ipInfo}
  )
  const Start = $stPdfA & "-"
  if standard == stPdfA and result.name.startsWith(Start):
    let levelStart = Start.len + result.name.skipWhile(Digits, Start.len)
    let finish = levelStart + result.name.skipWhile(Letters, levelStart)
    if levelStart > Start.len and
        (finish == result.name.len or result.name[finish] == ':'):
      result.part = result.name.substr(Start.len, levelStart - 1)
      result.level = result.name.substr(levelStart, finish - 1).toUpperAscii

func isSame(a, b: StandardClaim): bool =
  ## The year in a name says when that part of PDF/A came out, and only `/Info` has it.
  a.part == b.part and a.level == b.level and (a.part.len > 0 or a.name == b.name)

func join*(claims: var seq[StandardClaim], claim: sink StandardClaim): bool =
  ## Adds a claim of `/Info` to those of the packet, or its place to the one that is the
  ## same. False when the packet claims another part, level or version of the standard.
  result = true
  var isListed = false
  for known in claims.mitems:
    if known.standard == claim.standard:
      isListed = isSame(known, claim)
      result = isListed
      if isListed:
        known.places.incl ipInfo
  if not isListed:
    claims.add claim
