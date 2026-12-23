## Byte encodings for simple PDF fonts, before applying Differences.

import std/[options, strutils]

type
  SimpleEncoding* {.pure.} = enum
    ## The four named encodings and the built-in encodings of the two symbolic fonts.
    StandardEncoding
    WinAnsiEncoding
    MacRomanEncoding
    MacExpertEncoding
    Symbol
    ZapfDingbats

  EncodingTable = array[byte, Option[string]]

# Each row starts at a hexadecimal byte boundary. A dash leaves a hole.
proc put(table: var EncodingTable, start: int, row: string) {.compileTime.} =
  var code = start
  for name in row.splitWhitespace:
    if name != "-":
      table[byte(code)] = some(name)
    inc code

proc latin(): EncodingTable {.compileTime.} =
  result.put(
    0x20, "space exclam quotedbl numbersign dollar percent ampersand quotesingle"
  )
  result.put(0x28, "parenleft parenright asterisk plus comma hyphen period slash")
  result.put(0x30, "zero one two three four five six seven eight nine colon semicolon")
  result.put(0x3C, "less equal greater question at")
  result.put(0x41, "A B C D E F G H I J K L M N O P Q R S T U V W X Y Z")
  result.put(0x5B, "bracketleft backslash bracketright asciicircum underscore grave")
  result.put(0x61, "a b c d e f g h i j k l m n o p q r s t u v w x y z")
  result.put(0x7B, "braceleft bar braceright asciitilde")

proc standard(): EncodingTable {.compileTime.} =
  result = latin()
  result.put(0x27, "quoteright")
  result.put(0x60, "quoteleft")
  result.put(0xA1, "exclamdown cent sterling fraction yen florin section")
  result.put(
    0xA8,
    "currency quotesingle quotedblleft guillemotleft guilsinglleft guilsinglright fi fl",
  )
  result.put(0xB1, "endash dagger daggerdbl periodcentered - paragraph bullet")
  result.put(
    0xB8,
    "quotesinglbase quotedblbase quotedblright guillemotright ellipsis perthousand",
  )
  result.put(0xBF, "questiondown - grave acute circumflex tilde macron breve dotaccent")
  result.put(0xC8, "dieresis - ring cedilla - hungarumlaut ogonek caron emdash")
  result.put(0xE1, "AE - ordfeminine - - - - Lslash Oslash OE ordmasculine")
  result.put(0xF1, "ae - - - dotlessi - - lslash oslash oe germandbls")

proc winAnsi(): EncodingTable {.compileTime.} =
  result = latin()
  # Unassigned codes above octal 40 display a bullet.
  result.put(
    0x7F,
    "bullet Euro bullet quotesinglbase florin quotedblbase ellipsis dagger daggerdbl",
  )
  result.put(
    0x88, "circumflex perthousand Scaron guilsinglleft OE bullet Zcaron bullet"
  )
  result.put(
    0x90, "bullet quoteleft quoteright quotedblleft quotedblright bullet endash emdash"
  )
  result.put(0x98, "tilde trademark scaron guilsinglright oe bullet zcaron Ydieresis")
  result.put(0xA0, "space exclamdown cent sterling currency yen brokenbar section")
  result.put(
    0xA8,
    "dieresis copyright ordfeminine guillemotleft logicalnot hyphen registered macron",
  )
  result.put(
    0xB0, "degree plusminus twosuperior threesuperior acute mu paragraph periodcentered"
  )
  result.put(0xB8, "cedilla onesuperior ordmasculine guillemotright onequarter onehalf")
  result.put(0xBE, "threequarters questiondown")
  result.put(0xC0, "Agrave Aacute Acircumflex Atilde Adieresis Aring AE Ccedilla")
  result.put(
    0xC8, "Egrave Eacute Ecircumflex Edieresis Igrave Iacute Icircumflex Idieresis"
  )
  result.put(0xD0, "Eth Ntilde Ograve Oacute Ocircumflex Otilde Odieresis multiply")
  result.put(0xD8, "Oslash Ugrave Uacute Ucircumflex Udieresis Yacute Thorn germandbls")
  result.put(0xE0, "agrave aacute acircumflex atilde adieresis aring ae ccedilla")
  result.put(
    0xE8, "egrave eacute ecircumflex edieresis igrave iacute icircumflex idieresis"
  )
  result.put(0xF0, "eth ntilde ograve oacute ocircumflex otilde odieresis divide")
  result.put(0xF8, "oslash ugrave uacute ucircumflex udieresis yacute thorn ydieresis")

proc macRoman(): EncodingTable {.compileTime.} =
  result = latin()
  result.put(0x80, "Adieresis Aring Ccedilla Eacute Ntilde Odieresis Udieresis aacute")
  result.put(0x88, "agrave acircumflex adieresis atilde aring ccedilla eacute egrave")
  result.put(
    0x90, "ecircumflex edieresis iacute igrave icircumflex idieresis ntilde oacute"
  )
  result.put(
    0x98, "ograve ocircumflex odieresis otilde uacute ugrave ucircumflex udieresis"
  )
  result.put(0xA0, "dagger degree cent sterling section bullet paragraph germandbls")
  result.put(0xA8, "registered copyright trademark acute dieresis - AE Oslash")
  result.put(
    0xB0, "- plusminus - - yen mu - - - - - ordfeminine ordmasculine - ae oslash"
  )
  result.put(0xC0, "questiondown exclamdown logicalnot - florin - - guillemotleft")
  result.put(0xC8, "guillemotright ellipsis space Agrave Atilde Otilde OE oe")
  result.put(
    0xD0, "endash emdash quotedblleft quotedblright quoteleft quoteright divide -"
  )
  result.put(
    0xD8, "ydieresis Ydieresis fraction currency guilsinglleft guilsinglright fi fl"
  )
  result.put(0xE0, "daggerdbl periodcentered quotesinglbase quotedblbase perthousand")
  result.put(0xE5, "Acircumflex Ecircumflex Aacute Edieresis Egrave Iacute Icircumflex")
  result.put(0xEC, "Idieresis Igrave Oacute Ocircumflex - Ograve Uacute Ucircumflex")
  result.put(0xF4, "Ugrave dotlessi circumflex tilde macron breve dotaccent ring")
  result.put(0xFC, "cedilla hungarumlaut ogonek caron")

proc macExpert(): EncodingTable {.compileTime.} =
  result.put(
    0x20,
    "space exclamsmall Hungarumlautsmall centoldstyle dollaroldstyle dollarsuperior",
  )
  result.put(0x26, "ampersandsmall Acutesmall parenleftsuperior parenrightsuperior")
  result.put(0x2A, "twodotenleader onedotenleader comma hyphen period fraction")
  result.put(0x30, "zerooldstyle oneoldstyle twooldstyle threeoldstyle fouroldstyle")
  result.put(0x35, "fiveoldstyle sixoldstyle sevenoldstyle eightoldstyle nineoldstyle")
  result.put(0x3A, "colon semicolon - threequartersemdash - questionsmall")
  result.put(
    0x44, "Ethsmall - - onequarter onehalf threequarters oneeighth threeeighths"
  )
  result.put(0x4C, "fiveeighths seveneighths onethird twothirds")
  result.put(
    0x56, "ff fi fl ffi ffl parenleftinferior - parenrightinferior Circumflexsmall"
  )
  result.put(0x5F, "hypheninferior Gravesmall")
  result.put(
    0x61, "Asmall Bsmall Csmall Dsmall Esmall Fsmall Gsmall Hsmall Ismall Jsmall"
  )
  result.put(
    0x6B, "Ksmall Lsmall Msmall Nsmall Osmall Psmall Qsmall Rsmall Ssmall Tsmall"
  )
  result.put(0x75, "Usmall Vsmall Wsmall Xsmall Ysmall Zsmall colonmonetary onefitted")
  result.put(0x7D, "rupiah Tildesmall")
  result.put(
    0x81, "asuperior centsuperior - - - - Aacutesmall Agravesmall Acircumflexsmall"
  )
  result.put(
    0x8A, "Adieresissmall Atildesmall Aringsmall Ccedillasmall Eacutesmall Egravesmall"
  )
  result.put(
    0x90, "Ecircumflexsmall Edieresissmall Iacutesmall Igravesmall Icircumflexsmall"
  )
  result.put(
    0x95, "Idieresissmall Ntildesmall Oacutesmall Ogravesmall Ocircumflexsmall"
  )
  result.put(
    0x9A, "Odieresissmall Otildesmall Uacutesmall Ugravesmall Ucircumflexsmall"
  )
  result.put(
    0x9F, "Udieresissmall - eightsuperior fourinferior threeinferior sixinferior"
  )
  result.put(0xA5, "eightinferior seveninferior Scaronsmall - centinferior twoinferior")
  result.put(
    0xAB, "- Dieresissmall - Caronsmall osuperior fiveinferior - commainferior"
  )
  result.put(0xB3, "periodinferior Yacutesmall - dollarinferior - - Thornsmall")
  result.put(0xBB, "nineinferior zeroinferior Zcaronsmall AEsmall Oslashsmall")
  result.put(0xC0, "questiondownsmall oneinferior Lslashsmall - - - - - - Cedillasmall")
  result.put(0xCF, "OEsmall figuredash hyphensuperior - - - - exclamdownsmall")
  result.put(
    0xD8, "Ydieresissmall - onesuperior twosuperior threesuperior foursuperior"
  )
  result.put(0xDE, "fivesuperior sixsuperior sevensuperior ninesuperior zerosuperior")
  result.put(0xE4, "esuperior rsuperior tsuperior - - isuperior ssuperior dsuperior")
  result.put(
    0xF1, "lsuperior Ogoneksmall Brevesmall Macronsmall bsuperior nsuperior msuperior"
  )
  result.put(0xF8, "commasuperior periodsuperior Dotaccentsmall Ringsmall")

proc symbolTable(): EncodingTable {.compileTime.} =
  result.put(
    0x20, "space exclam universal numbersign existential percent ampersand suchthat"
  )
  result.put(0x28, "parenleft parenright asteriskmath plus comma minus period slash")
  result.put(0x30, "zero one two three four five six seven eight nine colon semicolon")
  result.put(0x3C, "less equal greater question congruent")
  result.put(
    0x41, "Alpha Beta Chi Delta Epsilon Phi Gamma Eta Iota theta1 Kappa Lambda Mu"
  )
  result.put(0x4E, "Nu Omicron Pi Theta Rho Sigma Tau Upsilon sigma1 Omega Xi Psi Zeta")
  result.put(
    0x5B, "bracketleft therefore bracketright perpendicular underscore radicalex"
  )
  result.put(
    0x61, "alpha beta chi delta epsilon phi gamma eta iota phi1 kappa lambda mu"
  )
  result.put(0x6E, "nu omicron pi theta rho sigma tau upsilon omega1 omega xi psi zeta")
  result.put(0x7B, "braceleft bar braceright similar")
  result.put(0xA0, "Euro Upsilon1 minute lessequal fraction infinity florin club")
  result.put(
    0xA8, "diamond heart spade arrowboth arrowleft arrowup arrowright arrowdown"
  )
  result.put(
    0xB0,
    "degree plusminus second greaterequal multiply proportional partialdiff bullet",
  )
  result.put(
    0xB8, "divide notequal equivalence approxequal ellipsis arrowvertex arrowhorizex"
  )
  result.put(
    0xBF, "carriagereturn aleph Ifraktur Rfraktur weierstrass circlemultiply circleplus"
  )
  result.put(
    0xC6, "emptyset intersection union propersuperset reflexsuperset notsubset"
  )
  result.put(0xCC, "propersubset reflexsubset element notelement angle gradient")
  result.put(
    0xD2, "registerserif copyrightserif trademarkserif product radical dotmath"
  )
  result.put(
    0xD8, "logicalnot logicaland logicalor arrowdblboth arrowdblleft arrowdblup"
  )
  result.put(
    0xDE, "arrowdblright arrowdbldown lozenge angleleft registersans copyrightsans"
  )
  result.put(
    0xE4, "trademarksans summation parenlefttp parenleftex parenleftbt bracketlefttp"
  )
  result.put(
    0xEA, "bracketleftex bracketleftbt bracelefttp braceleftmid braceleftbt braceex"
  )
  result.put(0xF1, "angleright integral integraltp integralex integralbt parenrighttp")
  result.put(
    0xF7, "parenrightex parenrightbt bracketrighttp bracketrightex bracketrightbt"
  )
  result.put(0xFC, "bracerighttp bracerightmid bracerightbt")

proc dingbats(): EncodingTable {.compileTime.} =
  result.put(0x20, "space a1 a2 a202 a3 a4 a5 a119 a118 a117 a11 a12 a13 a14 a15 a16")
  result.put(0x30, "a105 a17 a18 a19 a20 a21 a22 a23 a24 a25 a26 a27 a28 a6 a7 a8")
  result.put(0x40, "a9 a10 a29 a30 a31 a32 a33 a34 a35 a36 a37 a38 a39 a40 a41 a42")
  result.put(0x50, "a43 a44 a45 a46 a47 a48 a49 a50 a51 a52 a53 a54 a55 a56 a57 a58")
  result.put(0x60, "a59 a60 a61 a62 a63 a64 a65 a66 a67 a68 a69 a70 a71 a72 a73 a74")
  result.put(0x70, "a203 a75 a204 a76 a77 a78 a79 a81 a82 a83 a84 a97 a98 a99 a100")
  result.put(0x80, "a89 a90 a93 a94 a91 a92 a205 a85 a206 a86 a87 a88 a95 a96")
  result.put(
    0xA1, "a101 a102 a103 a104 a106 a107 a108 a112 a111 a110 a109 a120 a121 a122 a123"
  )
  result.put(
    0xB0,
    "a124 a125 a126 a127 a128 a129 a130 a131 a132 a133 a134 a135 a136 a137 a138 a139",
  )
  result.put(
    0xC0,
    "a140 a141 a142 a143 a144 a145 a146 a147 a148 a149 a150 a151 a152 a153 a154 a155",
  )
  result.put(
    0xD0,
    "a156 a157 a158 a159 a160 a161 a163 a164 a196 a165 a192 a166 a167 a168 a169 a170",
  )
  result.put(
    0xE0,
    "a171 a172 a173 a162 a174 a175 a176 a177 a178 a179 a193 a180 a199 a181 a200 a182",
  )
  result.put(
    0xF1, "a201 a183 a184 a197 a185 a194 a198 a186 a195 a187 a188 a189 a190 a191"
  )

const Tables =
  [standard(), winAnsi(), macRoman(), macExpert(), symbolTable(), dingbats()]

func glyphName*(encoding: SimpleEncoding, code: byte): Option[string] {.inline.} =
  ## Returns none for an unassigned byte. WinAnsi maps unused codes above 32
  ## to bullet, 0xA0 to space and 0xAD to hyphen.
  Tables[ord(encoding)][code]
