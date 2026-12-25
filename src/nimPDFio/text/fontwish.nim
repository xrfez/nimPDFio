## Which style a font that the file does not carry wishes for, and which of the fonts handed
## over stands in for it.

import std/[options, strutils]
import ../fonts/[cmap, std14]
import ./[font, standin]

const
  # The bits of a descriptor's /Flags that say something of the style.
  FixedPitchFlag = 1
  SerifFlag = 1 shl 1
  ItalicFlag = 1 shl 6
  ForceBoldFlag = 1 shl 18
  BoldWeight = 700.0
  StyleWords = {"bold": fsBold, "italic": fsItalic, "oblique": fsItalic}

func standardStyles(font: Std14Font): set[FaceStyle] =
  case font
  of Courier:
    {fsFixed}
  of CourierBold:
    {fsFixed, fsBold}
  of CourierOblique:
    {fsFixed, fsItalic}
  of CourierBoldOblique:
    {fsFixed, fsBold, fsItalic}
  of Helvetica, Symbol, ZapfDingbats:
    {}
  of HelveticaBold:
    {fsBold}
  of HelveticaOblique:
    {fsItalic}
  of HelveticaBoldOblique:
    {fsBold, fsItalic}
  of TimesRoman:
    {fsSerif}
  of TimesBold:
    {fsSerif, fsBold}
  of TimesItalic:
    {fsSerif, fsItalic}
  of TimesBoldItalic:
    {fsSerif, fsBold, fsItalic}

func withoutMark(name: string): string =
  ## The name without the mark of a subset, six capitals and '+'.
  result = name
  if name.len > 6 and name[6] == '+' and name[0 ..< 6].allCharsInSet({'A' .. 'Z'}):
    result = name[7 .. ^1]

iterator words(name: string): string =
  ## The words of a name, in small letters. A word is a run of letters; a capital after a
  ## small letter starts the next one, as the last of several capitals does before a small
  ## letter.
  var word = ""
  for i, c in name:
    let starts =
      c in {'A' .. 'Z'} and i > 0 and (
        name[i - 1] in {'a' .. 'z'} or
        (name[i - 1] in {'A' .. 'Z'} and i < name.high and name[i + 1] in {'a' .. 'z'})
      )
    if (starts or c notin Letters) and word.len > 0:
      yield word
      word.setLen(0)
    if c in Letters:
      word.add c.toLowerAscii
  if word.len > 0:
    yield word

func wordStyles(word: string): set[FaceStyle] =
  ## The styles of a word that is made up of style words alone, as `bolditalic` is.
  var at = 0
  var found: set[FaceStyle] = {}
  var matched = true
  while matched and at < word.len:
    matched = false
    for (styleWord, style) in StyleWords:
      if not matched and word.continuesWith(styleWord, at):
        found.incl style
        at += styleWord.len
        matched = true
  if at == word.len:
    result = found

func wishedStyles*(name: string, flags: int, weight: float64): set[FaceStyle] =
  ## The styles of a font by its /BaseFont `name`, and its descriptor's /Flags and
  ## /FontWeight, each 0 when there is none.
  ##
  ## A name that `findStd14Font` knows says it all. For any other, the words Bold, Italic
  ## and Oblique of the name count, in capitals or small letters, and so do the flags
  ## FixedPitch, Serif, Italic and ForceBold and a weight of 700 or more. A word inside a
  ## longer word does not count: `Boldini` and `Kobold` are not bold, while `SemiBold`,
  ## `BoldMT` and `bolditalic` are.
  let standard = findStd14Font(name)
  if standard.isSome:
    result = standard.get.standardStyles
  else:
    for word in name.withoutMark.words:
      result = result + word.wordStyles
    for (flag, style) in {
      FixedPitchFlag: fsFixed,
      SerifFlag: fsSerif,
      ItalicFlag: fsItalic,
      ForceBoldFlag: fsBold,
    }:
      if (flags and flag) != 0:
        result.incl style
    if weight >= BoldWeight:
      result.incl fsBold

func wish*(font: PdfFont): FontWish =
  ## Describes a font that is missing, for `ask` of `StandIns`.
  FontWish(
    name: font.name.withoutMark,
    standard: findStd14Font(font.name),
    styles: wishedStyles(font.name, font.flags, font.fontWeight),
  )

func lettersFor(face: StandIn, font: PdfFont): int =
  ## For how many of the one-byte codes of a font the face has a letter.
  for value in 0'u32 .. 255'u32:
    if face.hasLetter(font.text(CmapCode(value: value, size: 1, valid: true)).text):
      inc result

func faceFor*(fonts: StandIns, font: PdfFont): int =
  ## The index of the font in `fonts` that stands in for `font`: the one with most of the
  ## wished styles, then with fewest others, then the one handed over first. For Symbol and
  ## ZapfDingbats, whose characters not every font has, one with more of their letters comes
  ## before all that. `fonts` must hold at least one.
  let
    wish = font.wish
    isPictorial = wish.standard in [some(Symbol), some(ZapfDingbats)]
  var best = (letters: -1, wished: 0, others: 0)
  for i in 0 ..< fonts.len:
    let
      styles = fonts[i].styles
      rank = (
        letters:
          if isPictorial:
            fonts[i].lettersFor(font)
          else:
            0,
        wished: card(styles * wish.styles),
        others: -card(styles - wish.styles),
      )
    if rank > best:
      best = rank
      result = i
