## What a standard font prints for characters that it lacks and that come along with text
## copied from Word, a web page or a Mac: nothing for the two invisible signs that forbid a
## line break, a hyphen for the no-break hyphen, U+00A0 for U+2007 and U+202F, and one
## letter for a letter and its accent.

from std/unicode import Rune, `==`, add, fastRuneAt, runeAt, runeLenAt

const
  LeastSubstituted* = 0x0300 ## No character below this one is ever substituted.
  Accented = [
    # The accent, the letters that take it, and the letters that these make with it: all in
    # WinAnsiEncoding that Unicode splits in two.
    (0x0300, "AEIOUaeiou", "ÀÈÌÒÙàèìòù"),
    (0x0301, "AEIOUYaeiouy", "ÁÉÍÓÚÝáéíóúý"),
    (0x0302, "AEIOUaeiou", "ÂÊÎÔÛâêîôû"),
    (0x0303, "ANOano", "ÃÑÕãñõ"),
    (0x0308, "AEIOUYaeiouy", "ÄËÏÖÜŸäëïöüÿ"),
    (0x030A, "Aa", "Åå"),
    (0x030C, "SZsz", "ŠŽšž"),
    (0x0327, "Cc", "Çç"),
  ]

func isInvisible*(r: Rune): bool {.inline.} =
  ## Whether the character shows nothing and only forbids a line break: the word joiner
  ## (U+2060), and U+FEFF, which stands for the same in older text.
  int(r) in [0x2060, 0xFEFF]

func isNoBreakHyphen*(r: Rune): bool {.inline.} =
  ## Whether the character is U+2011, a hyphen at which no line ends.
  int(r) == 0x2011

func visibleSubstitute*(r: Rune): Rune {.inline.} =
  ## The single glyph for a no-break hyphen or space the standard fonts lack. Other
  ## characters are returned as given.
  if r.isNoBreakHyphen:
    result = Rune('-')
  elif int(r) in [0x2007, 0x202F]:
    result = Rune(0x00A0)
  else:
    result = r

func isSubstituted*(r: Rune): bool =
  ## Whether `substituted` may print something else for the character. An accent counts,
  ## whatever stands before it.
  result = r.isInvisible or r.visibleSubstitute != r
  for (accent, _, _) in Accented:
    if int(r) == accent:
      result = true

func precomposed*(base, accent: Rune): Rune =
  ## The one letter of WinAnsiEncoding that stands for a letter and the accent behind it, 0
  ## when there is none.
  result = Rune(0)
  for (sign, bases, letters) in Accented:
    if int(accent) == sign:
      var at = 0
      for letter in bases:
        if Rune(letter) == base:
          result = letters.runeAt(at)
        at += letters.runeLenAt(at)

func substituted*(text: string): string =
  ## The text, which must be sound UTF-8, as a standard font prints it. A character that has
  ## no substitute stays, so an accent on a letter that has no such form is still refused
  ## where the text is measured.
  result = newStringOfCap(text.len)
  var
    before = Rune(0)
    i = 0
  while i < text.len:
    var r: Rune
    fastRuneAt(text, i, r)
    let letter = precomposed(before, r)
    if letter != Rune(0):
      result.setLen(result.len - 1) # The letter before, which is ASCII.
      result.add letter
    elif not r.isInvisible:
      result.add r.visibleSubstitute
    before = r
