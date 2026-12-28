## Gives the shapes of letters from a font that the caller hands over, for text in a font that
## the PDF does not carry.
##
## The letter is found by the text of a code alone, never by the code or a glyph number: those
## count for the missing font only. The PDF's width of the code moves the pen, so that a letter
## wider than that is narrowed to it, and any other keeps its shape.

import std/[options, strutils, unicode]
import ../[geometry, limits]
from ../objects import PdfError
import ../fonts/[glyf, sfnt, sfntcmap, std14]
from ./fontprogram import hasUnicode

export GlyphOutline

type
  FaceStyle* = enum ## What sets a font apart from an upright, regular sans serif.
    fsBold
    fsItalic
    fsSerif
    fsFixed ## All letters have the same width.

  StandIn* = object
    ## A font that was handed over. It does not change once it is read. The default value has
    ## no letters.
    font: SfntFont
    styles: set[FaceStyle]

  FontWish* = object ## A font that a page lacks, as the PDF describes it.
    name*: string
      ## The /BaseFont without the mark of a subset, `Arial,Bold` for example, and empty
      ## when there is none. It is whatever the file says, so do not build a path from it:
      ## compare it with the names of the files that you have.
    standard*: Option[Std14Font] ## The standard font that the name stands for.
    styles*: set[FaceStyle] ## What the name, or else the descriptor, says of its look.

  StandIns* = object
    ## What stands in for the fonts that a PDF does not carry: fonts in several styles, one,
    ## or none, which is the default. Construct with `standIns`. Do not change it while a
    ## page is drawn with it. Threads may draw pages with it at once, but see `ask`.
    faces: seq[StandIn]
    ask*: proc(wish: FontWish): Option[StandIn] {.closure, gcsafe, raises: [PdfError].}
      ## Finds the font for a missing one. None leaves it to those of `standIns`, if any.
      ##
      ## It is called when a page first shows a code that a font has no shape for, once for
      ## each such font of the page, its forms included, and again for the next page. The
      ## fonts it gives are kept until the page is drawn, equal ones once.
      ##
      ## What it raises ends `drawList`, and the reader can be used on. Turn any other error
      ## into a `PdfError`, or into none.
      ##
      ## It may use the same reader to draw a page with other fonts. A thread can have
      ## up to eight active calls to `ask`. Another raises `PdfError` before the callback
      ## runs.
      ##
      ## It runs on the thread that draws. Threads that share it can be in it at once, so
      ## what it uses must not change, nor hold a `ref`. A copy of it counts its owners
      ## without regard to other threads: make one on each thread, or share the address.
      ## A closure made in it that uses what it captured counts that in the same way: make
      ## it in a proc that is given the values.

const
  NoName = "unnamed font"
  MaxGlyphs = int(high(uint16)) ## As many as a TrueType font can number.
  ReplacementCharacter = Rune(0xFFFD)

proc initStandIn*(program: sink string, styles: set[FaceStyle] = {}): StandIn =
  ## Reads a TrueType font file and keeps its bytes. `styles` is what the caller says of the
  ## font, and is not compared with it.
  ##
  ## Raises `PdfUnsupportedError` for a font collection, a WOFF file, a font without TrueType
  ## outlines, as OpenType fonts with CFF outlines are, and one without a Unicode table that
  ## can be read.
  ## Raises `PdfSyntaxError` for an empty file, bytes that are no font, and the damage that
  ## `parseSfnt` raises for. A file that ends within its outlines is read: the letters that
  ## it cuts are `incomplete`, or have an empty path.
  if program.len == 0:
    raise syntaxError(0, "an empty font file")
  if program.startsWith("ttcf"):
    raise unsupported("a font collection as a stand-in")
  let font = parseSfnt(program, MaxGlyphs)
  for tag in ["glyf", "loca"]:
    if font.presentPart(tag).table.len == 0:
      # Raises when the file has the table, but ends before its first byte.
      discard font.tableRange(tag)
      raise unsupported("a stand-in font without TrueType outlines")
  if not font.hasUnicode:
    raise unsupported("a stand-in font without a readable Unicode table")
  # Raises when the table is in a format not read here, whatever the character.
  discard font.glyphOf(Rune(0x20))
  result = StandIn(font: font, styles: styles)

func styles*(face: StandIn): set[FaceStyle] {.inline.} =
  ## The styles that the font was handed over with.
  face.styles

func name*(face: StandIn): string =
  ## The PostScript name in the font file, else the name of its family. `unnamed font` when
  ## it has neither.
  result = face.font.postScriptName
  if result.len == 0:
    result = face.font.familyName
  if result.len == 0:
    result = NoName

func standIns*(faces: varargs[StandIn]): StandIns =
  ## Lets these fonts stand in for those that are missing. Each missing font gets the one
  ## with most of the styles that it wishes for, then with fewest others, then the one
  ## named first here. One font alone stands in for all, whatever their style.
  StandIns(faces: @faces)

func len*(fonts: StandIns): int {.inline.} =
  ## How many fonts were handed over, without those that `ask` can give.
  fonts.faces.len

func `[]`*(fonts: StandIns, index: int): lent StandIn {.inline.} =
  ## One of the fonts, in the order they were handed over.
  fonts.faces[index]

func isPrivateUse(r: Rune): bool =
  ## Whether each font may give the character a meaning of its own.
  int(r) in 0xE000 .. 0xF8FF or int(r) in 0xF0000 .. 0x10FFFF

func meantCharacter(text: string): Option[Rune] =
  ## The character that a text consists of, none when it says of no single one what it is.
  if text.len > 0:
    let r = text.runeAt(0)
    # Written out again, it differs from a longer text and from bytes that are not UTF-8.
    if $r == text and r != ReplacementCharacter and not r.isPrivateUse:
      result = some(r)

func hasLetter*(face: StandIn, text: string): bool =
  ## Whether the font has a letter for a code whose text is `text`: what `outline` needs to
  ## give a shape.
  let character = text.meantCharacter
  result = character.isSome and face.font.glyphOf(character.get) > 0

func narrow(shape: var GlyphOutline, advance: float32) =
  ## Narrows the shape about its origin, so that it moves the pen by `advance`.
  let ratio = float64(advance) / float64(shape.advance)
  for p in shape.path.points.mitems:
    p.x = float32(float64(p.x) * ratio)
  shape.advance = advance

func outline*(
    face: StandIn, text: string, width: float64, vertical = false
): Option[GlyphOutline] =
  ## Returns the shape for a code whose text is `text` and whose width in the PDF is `width`,
  ## in thousandths of the font size. The shape is in em, as every `GlyphOutline` is.
  ##
  ## None when the text is not exactly one character, when that is U+FFFD or for private use,
  ## and when the font lacks it. A blank has an empty path. A damaged letter has the part that
  ## can be read, and is `incomplete`.
  ##
  ## A letter whose own advance is wider than `width` is narrowed to it about its origin, and
  ## its `advance` is then that width. Parts that reach past the advance, as in slanted
  ## letters, still do. Nothing is narrowed for a `width` that is 0, negative, infinite or not
  ## a number, nor in `vertical` writing, where `width` is not what moves the pen.
  ##
  ## The shape is read from the font at each call, and nothing is kept: who draws a letter
  ## often keeps its shape.
  let character = text.meantCharacter
  if character.isSome:
    let glyph = face.font.glyphOf(character.get)
    if glyph > 0:
      var shape = face.font.outline(glyph)
      let given = float32(width / 1000)
      if not vertical and width > 0 and given < shape.advance:
        shape.narrow(given)
      result = some(shape)
