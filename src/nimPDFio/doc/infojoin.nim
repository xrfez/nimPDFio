## Joins what the two places of a file say about it, its `/Info` dictionary and its XMP
## packet: tells which texts and dates mean the same, and which standards the file claims.

import std/[options, parseutils, sequtils, strutils]
from std/times import Month, getDayOfYear, getDaysInMonth, getDaysInYear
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

func afterText(text: string, start: int, word: string): int =
  ## Returns where `text` goes on after `word`, or -1 when `word` does not stand at
  ## `start`. Blanks count as in `sameText`: any run in one is as good as any in the other.
  var i = start
  var j = 0
  var isThere = true
  while isThere and j < word.len:
    if i >= text.len:
      isThere = false
    elif text[i] in Blanks and word[j] in Blanks:
      i += text.skipWhile(Blanks, i)
      j += word.skipWhile(Blanks, j)
    else:
      isThere = text[i] == word[j]
      inc i
      inc j
  result = if isThere: i else: -1

func afterName(text: string, start: int, name: string): int =
  ## Returns where `text` goes on after `name` at `start`, or -1 when it does not stand
  ## there. Acrobat puts a name that has a comma of its own in double quotes.
  result = text.afterText(start, name)
  if result < 0 and text.continuesWith("\"", start):
    let closing = text.afterText(start + 1, name)
    if closing >= 0:
      if text.continuesWith("\"", closing):
        result = closing + 1

func afterJoin(text: string, start: int): int =
  ## Returns where `text` goes on after what joins two names at `start`: a comma or a
  ## semicolon, `&` or the word `and`, or the mark and then the word, with any blanks
  ## around. Returns `start` when none of them stands there: blanks alone join nothing.
  var pos = start + text.skipWhile(Blanks, start)
  let hasBlank = pos > start
  let mark = max(text.skip(",", pos), text.skip(";", pos))
  pos += mark
  pos += text.skipWhile(Blanks, pos)
  var word = text.skip("&", pos)
  if word == 0 and (hasBlank or mark > 0):
    # `and` joins as a word of its own, not as the end of one name or the start of the
    # next: Sandy Poe, andy roe.
    let finish = pos + text.skip("and", pos)
    if finish > pos:
      if text.skipWhile(Blanks, finish) > 0:
        word = finish - pos
  result =
    if mark + word > 0:
      pos + word + text.skipWhile(Blanks, pos + word)
    else:
      start

func sameAuthors*(ofInfo: string, authors: openArray[string]): bool =
  ## True when the text of `/Info` is the packet's authors in their order, however it
  ## joins them: with a comma, a semicolon, `&` or `and`, with or without blanks. Each
  ## name is looked for as a whole, plain or in double quotes, and the text is never cut
  ## into names at a guess: `Lee, Ann` as one author of the packet does not become two.
  ## Authors of blanks alone are left out.
  var pos = ofInfo.skipWhile(Blanks)
  var isFirst = true
  result = true
  for author in authors:
    let name = author.strip(chars = Blanks)
    if result and name.len > 0:
      if not isFirst:
        let joined = ofInfo.afterJoin(pos)
        result = joined > pos
        pos = joined
      isFirst = false
      if result:
        pos = ofInfo.afterName(pos, name)
        result = pos >= 0
  result = result and pos + ofInfo.skipWhile(Blanks, pos) == ofInfo.len

func span(date: PdfDate): Slice[int64] =
  ## The seconds that a date names, counted from the start of the year 1 as if it were in
  ## UTC: one when it is written to the second, those of a whole day when it ends with
  ## the day.
  let before = date.year - 1
  let days =
    365 * before + before div 4 - before div 100 + before div 400 +
    getDayOfYear(date.day, Month(date.month), date.year)
  let start = ((int64(days) * 24 + date.hour) * 60 + date.minute) * 60 + date.second
  let length =
    case date.precision
    of dpYear:
      86400 * getDaysInYear(date.year)
    of dpMonth:
      86400 * getDaysInMonth(Month(date.month), date.year)
    of dpDay:
      86400
    of dpHour:
      3600
    of dpMinute:
      60
    of dpSecond:
      1
  result = start .. start + length - 1

func sameMoment*(a, b: PdfDate): bool =
  ## True when two dates are the same as far as both are written: one that ends with its
  ## minute or its day names all of it, and is the same as any moment in it. Unless both
  ## tell their zone, nobody can say how far apart they are, so their fields are compared
  ## as they stand.
  let first = a.span
  var second = b.span
  if a.offsetMinutes.isSome and b.offsetMinutes.isSome:
    # What the clock of `a` shows at the moments of `b`.
    let apart = 60 * (a.offsetMinutes.get - b.offsetMinutes.get)
    second = second.a + apart .. second.b + apart
  result =
    (first.a <= second.a and second.b <= first.b) or
    (second.a <= first.a and first.b <= second.b)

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
