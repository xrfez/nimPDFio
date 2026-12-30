# Write text in a TrueType font

The standard fonts of `Content.text` write Western European letters, and the signs of
`sfSymbol` and `sfZapfDingbats`. For Greek words and Cyrillic, use the bundled
Liberation fonts. For other scripts or a different typeface, use a TrueType file that
covers the characters you need.

## Use a bundled font

Import `nimPDFio/liberation` and keep the face to use across documents or threads.

```nim
import nimPDFio
import nimPDFio/liberation

let font = liberationFace(lfSans)
var c: Content
c.text(72, 700, font, 14, "Größe in µm, Ωμέγα, Русский текст")
var doc = initPdfDocument()
doc.addPage(PageLetter, c)
doc.finish()
let pdf = doc.take()
doAssert pdf.len > 0
```

The families are `lfSans`, `lfSerif` and `lfMono`. The styles are `lsRegular`, `lsBold`,
`lsItalic` and `lsBoldItalic`. `liberationFace()` gives regular Sans. The family and style
are constants, so a choice made at run time needs a `case` that calls `liberationFace` once
for each choice.

For reports, `liberationTheme(lfSerif)` supplies a theme with regular, bold and italic
faces, including the table headings and page numbers. For a bold italic run, use
`textRun("Текст", liberationFace(lfSerif, lsBoldItalic), 11)` and keep the face if other
runs use it.

The [SIL Open Font License 1.1](../../src/nimPDFio/standins/LICENSE) permits embedding
Liberation fonts in PDFs and requires no notices or other action when you share those PDFs.
A program that has these fonts in its binary passes on their notices and licence:
`liberationLicense` of `nimPDFio/standins` holds them.

## Use a font file

This program reads a font file of yours, so the tests compile it and do not run it:

```nim fragment
import nimPDFio

let font = newFontFace(readFile("DejaVuSans.ttf"))
var c: Content
c.text(72, 700, font, 14, "Größe in µm, Ωμέγα, Русский текст")

let total = "1 234 µm"
c.text(540 - font.textWidth(14, total), 660, font, 14, total) # Ends at x = 540.

var doc = initPdfDocument()
doc.addPage(PageLetter, c)
doc.finish()
writeFile("sizes.pdf", doc.take())
```

## What the file holds

Each font is in the file once, however many pages use it, and only with the letters that
the pages show. Viewers need no font of their own for it, and the text can be searched
and copied. `finish` writes the fonts, since only then all letters are known: the bytes
that `take` returns before hold the pages without them.

The letters that a `saved` block drew before a `PdfValueError` discarded it are not in the
file. Neither is a font that nothing else used.

Some fonts draw two characters with one glyph, such as the space and the no-break space,
or the micro sign and the Greek mu. Each is still copied from the PDF as itself.

## Reading the font

`newFontFace` takes the bytes of a `.ttf` file, or of a `.ttc` collection with the number
of the font in it. OpenType fonts with CFF outlines, most `.otf` files, raise
`PdfUnsupportedError`, and so do WOFF files.

Read a font file once and keep the `FontFace`. Copies are the same font and cost no
memory. Any number of pages, documents and threads can use it. A file that is read twice
is two fonts, and a document that uses both holds both.

Font makers can restrict how a font is put into documents. The library passes on what the
font file says and acts on none of it:

```nim fragment
import nimPDFio

let rights = newFontFace(readFile("DejaVuSans.ttf")).embedding
if rights.level == elRestricted or rights.wholeFontOnly:
  echo "ask the maker of the font"
```

## Text that is refused

Each letter stands for itself, from left to right, without kerning or ligatures. An error
leaves the page as it was:

- A character that the font lacks raises `PdfEncodingError`. A line end is one too: `text`
  draws a single line. `firstUnencodable` finds such a character beforehand. For example,
  for U+4E2D in Liberation Sans, provide a TrueType font that covers it.
- Hebrew, Arabic and other scripts written from right to left, and those whose letters
  join or change places, such as Devanagari, raise `PdfUnsupportedError` of
  `nimPDFio/limits`.
- Malformed UTF-8, a size below 0.000001 points and numbers that are not finite raise
  `PdfValueError`.

An empty text draws nothing.
