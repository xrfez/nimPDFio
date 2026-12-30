## Tells which characters a font cannot write as text: line ends and other controls, and the
## letters of scripts that run from right to left or whose letters join. The standard fonts and
## `FontFace` refuse the last two.

from std/unicode import Rune

const
  # The two lists come from the Unicode Character Database, version 14.0, by whole blocks,
  # since a new character of a script stands in a block of the script.
  #
  # Left out are scripts whose letters stand as they are typed (Thai, Lao, Tai Viet, New Tai
  # Lue), where only the marks may sit less well than a shaping program puts them; the joiner
  # U+200D, as in emoji made of several; shorthands and hieroglyphs; what came after 14.0.
  RightToLeft = [
    # Bidi_Class R or AL, and the controls RLM, RLE, RLO and RLI.
    0x0590 .. 0x08FF, # Hebrew, Arabic, Syriac, Thaana, N'Ko, Samaritan, Mandaic
    0x200F .. 0x200F,
    0x202B .. 0x202B,
    0x202E .. 0x202E,
    0x2067 .. 0x2067,
    0xFB1D .. 0xFDFF, # Hebrew and Arabic presentation forms
    0xFE70 .. 0xFEFE, # Arabic presentation forms
    0x10800 .. 0x10FFF, # Cypriot to Elymaic
    0x1E800 .. 0x1EFFF, # Mende Kikakui, Adlam, Arabic mathematical letters
  ]
  Joining = [
    # Joining_Type D, R or L, Hangul_Syllable_Type L, V or T, Indic_Positional_Category
    # Left, or Indic_Syllabic_Category Virama, Invisible_Stacker or Consonant_Subjoined.
    0x0900 .. 0x0DFF, # Devanagari to Sinhala
    0x0F00 .. 0x109F, # Tibetan, Myanmar
    0x1100 .. 0x11FF, # Hangul Jamo. The syllables from U+AC00 on are whole.
    0x1780 .. 0x18AF, # Khmer, Mongolian
    0x1900 .. 0x194F, # Limbu
    0x1A00 .. 0x1AAF, # Buginese, Tai Tham
    0x1B00 .. 0x1C4F, # Balinese, Sundanese, Batak, Lepcha
    0xA800 .. 0xA82F, # Syloti Nagri
    0xA840 .. 0xA8FF, # Phags-pa, Saurashtra, more of Devanagari
    0xA960 .. 0xAA7F, # More Hangul Jamo, Javanese, Cham, more of Myanmar
    0xAAE0 .. 0xAAFF, # More of Meetei Mayek
    0xABC0 .. 0xABFF, # Meetei Mayek
    0xD7B0 .. 0xD7FF, # More Hangul Jamo
    0x11000 .. 0x110CF, # Brahmi, Kaithi
    0x11100 .. 0x1184F, # Chakma to Dogra
    0x11900 .. 0x11AAF, # Dives Akuru, Nandinagari, Zanabazar Square, Soyombo
    0x11C00 .. 0x11EFF, # Bhaiksuki to Makasar
  ]

func isIn(r: Rune, ranges: openArray[Slice[int]]): bool =
  result = false
  for range in ranges:
    if int(r) in range:
      return true

func isControl*(r: Rune): bool =
  ## Fonts give line ends and the like a blank glyph, which would hide them in the text.
  ## U+2028 and U+2029 are line ends as well.
  let code = int(r)
  result = code in 0 .. 0x1F or code in 0x7F .. 0x9F or code == 0x2028 or code == 0x2029

func isRightToLeft*(r: Rune): bool =
  ## Whether `r` is a letter of a script that runs from right to left, which `FontFace` refuses.
  r.isIn(RightToLeft)

func isJoining*(r: Rune): bool =
  ## Whether `r` is a letter of a script whose letters join or change places: `FontFace` refuses it.
  r.isIn(Joining)
