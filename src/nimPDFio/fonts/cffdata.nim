## The strings, charsets and encodings that every CFF font can use without holding them.
##
## An SID is the number of a string: up to 390 one of `StandardStrings`, above that one of the
## font's own.

import std/[options, strutils]
import ./encodings

type EncodingSids* = array[256, uint16]
  ## The SID of the glyph name of each code, 0 (".notdef") where the encoding has none.

const StandardStrings* = splitWhitespace(
  """
  .notdef space exclam quotedbl numbersign dollar percent ampersand quoteright parenleft
  parenright asterisk plus comma hyphen period slash zero one two three four five six seven
  eight nine colon semicolon less equal greater question at A B C D E F G H I J K L M N O P
  Q R S T U V W X Y Z bracketleft backslash bracketright asciicircum underscore quoteleft a
  b c d e f g h i j k l m n o p q r s t u v w x y z braceleft bar braceright asciitilde
  exclamdown cent sterling fraction yen florin section currency quotesingle quotedblleft
  guillemotleft guilsinglleft guilsinglright fi fl endash dagger daggerdbl periodcentered
  paragraph bullet quotesinglbase quotedblbase quotedblright guillemotright ellipsis
  perthousand questiondown grave acute circumflex tilde macron breve dotaccent dieresis ring
  cedilla hungarumlaut ogonek caron emdash AE ordfeminine Lslash Oslash OE ordmasculine ae
  dotlessi lslash oslash oe germandbls onesuperior logicalnot mu trademark Eth onehalf
  plusminus Thorn onequarter divide brokenbar degree thorn threequarters twosuperior
  registered minus eth multiply threesuperior copyright Aacute Acircumflex Adieresis Agrave
  Aring Atilde Ccedilla Eacute Ecircumflex Edieresis Egrave Iacute Icircumflex Idieresis
  Igrave Ntilde Oacute Ocircumflex Odieresis Ograve Otilde Scaron Uacute Ucircumflex
  Udieresis Ugrave Yacute Ydieresis Zcaron aacute acircumflex adieresis agrave aring atilde
  ccedilla eacute ecircumflex edieresis egrave iacute icircumflex idieresis igrave ntilde
  oacute ocircumflex odieresis ograve otilde scaron uacute ucircumflex udieresis ugrave
  yacute ydieresis zcaron exclamsmall Hungarumlautsmall dollaroldstyle dollarsuperior
  ampersandsmall Acutesmall parenleftsuperior parenrightsuperior twodotenleader
  onedotenleader zerooldstyle oneoldstyle twooldstyle threeoldstyle fouroldstyle
  fiveoldstyle sixoldstyle sevenoldstyle eightoldstyle nineoldstyle commasuperior
  threequartersemdash periodsuperior questionsmall asuperior bsuperior centsuperior
  dsuperior esuperior isuperior lsuperior msuperior nsuperior osuperior rsuperior ssuperior
  tsuperior ff ffi ffl parenleftinferior parenrightinferior Circumflexsmall hyphensuperior
  Gravesmall Asmall Bsmall Csmall Dsmall Esmall Fsmall Gsmall Hsmall Ismall Jsmall Ksmall
  Lsmall Msmall Nsmall Osmall Psmall Qsmall Rsmall Ssmall Tsmall Usmall Vsmall Wsmall Xsmall
  Ysmall Zsmall colonmonetary onefitted rupiah Tildesmall exclamdownsmall centoldstyle
  Lslashsmall Scaronsmall Zcaronsmall Dieresissmall Brevesmall Caronsmall Dotaccentsmall
  Macronsmall figuredash hypheninferior Ogoneksmall Ringsmall Cedillasmall questiondownsmall
  oneeighth threeeighths fiveeighths seveneighths onethird twothirds zerosuperior
  foursuperior fivesuperior sixsuperior sevensuperior eightsuperior ninesuperior
  zeroinferior oneinferior twoinferior threeinferior fourinferior fiveinferior sixinferior
  seveninferior eightinferior nineinferior centinferior dollarinferior periodinferior
  commainferior Agravesmall Aacutesmall Acircumflexsmall Atildesmall Adieresissmall
  Aringsmall AEsmall Ccedillasmall Egravesmall Eacutesmall Ecircumflexsmall Edieresissmall
  Igravesmall Iacutesmall Icircumflexsmall Idieresissmall Ethsmall Ntildesmall Ogravesmall
  Oacutesmall Ocircumflexsmall Otildesmall Odieresissmall OEsmall Oslashsmall Ugravesmall
  Uacutesmall Ucircumflexsmall Udieresissmall Yacutesmall Thornsmall Ydieresissmall 001.000
  001.001 001.002 001.003 Black Bold Book Light Medium Regular Roman Semibold
  """
) ## The strings with the SIDs 0 to 390.

func joined(runs: openArray[Slice[int]]): seq[uint16] =
  for run in runs:
    for sid in run:
      result.add uint16(sid)

const PredefinedCharsets* = [
  joined([0 .. 228]),
  joined(
    [
      0 .. 1,
      229 .. 238,
      13 .. 15,
      99 .. 99,
      239 .. 248,
      27 .. 28,
      249 .. 266,
      109 .. 110,
      267 .. 318,
      158 .. 158,
      155 .. 155,
      163 .. 163,
      319 .. 326,
      150 .. 150,
      164 .. 164,
      169 .. 169,
      327 .. 378,
    ]
  ),
  joined(
    [
      0 .. 1,
      231 .. 232,
      235 .. 238,
      13 .. 15,
      99 .. 99,
      239 .. 248,
      27 .. 28,
      249 .. 251,
      253 .. 266,
      109 .. 110,
      267 .. 270,
      272 .. 272,
      300 .. 302,
      305 .. 305,
      314 .. 315,
      158 .. 158,
      155 .. 155,
      163 .. 163,
      320 .. 326,
      150 .. 150,
      164 .. 164,
      169 .. 169,
      327 .. 346,
    ]
  ),
]
  ## The SIDs of the glyphs in the charsets 0 (ISOAdobe), 1 (Expert) and 2 (ExpertSubset).

func standardSids(): EncodingSids =
  for code in 0 .. 255:
    let name = StandardEncoding.glyphName(byte(code))
    if name.isSome:
      result[code] = uint16(StandardStrings.find(name.get))

func expertSids(): EncodingSids =
  ## Not PDF's MacExpertEncoding, which has other codes for much the same glyphs.
  const Runs = [
    (32, 1 .. 1),
    (33, 229 .. 230),
    (36, 231 .. 238),
    (44, 13 .. 15),
    (47, 99 .. 99),
    (48, 239 .. 248),
    (58, 27 .. 28),
    (60, 249 .. 252),
    (65, 253 .. 257),
    (73, 258 .. 258),
    (76, 259 .. 262),
    (82, 263 .. 265),
    (86, 266 .. 266),
    (87, 109 .. 110),
    (89, 267 .. 269),
    (93, 270 .. 303),
    (161, 304 .. 306),
    (166, 307 .. 311),
    (172, 312 .. 312),
    (175, 313 .. 313),
    (178, 314 .. 315),
    (182, 316 .. 318),
    (188, 158 .. 158),
    (189, 155 .. 155),
    (190, 163 .. 163),
    (191, 319 .. 325),
    (200, 326 .. 326),
    (201, 150 .. 150),
    (202, 164 .. 164),
    (203, 169 .. 169),
    (204, 327 .. 378),
  ] # The first code of each run, and its SIDs.
  for (first, sids) in Runs:
    for sid in sids:
      result[first + sid - sids.a] = uint16(sid)

const PredefinedEncodings* = [standardSids(), expertSids()]
  ## The encodings 0 (Standard) and 1 (Expert).

static:
  doAssert StandardStrings.len == 391
  doAssert PredefinedCharsets[1].len == 166
  doAssert PredefinedCharsets[2].len == 87
