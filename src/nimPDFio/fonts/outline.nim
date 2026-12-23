## The shape of one glyph, the same for every kind of font.

import ../geometry

type GlyphOutline* = object ## What it takes to draw a glyph.
  path*: Path
    ## In em units, 1.0 being the font size, with y up. The origin is the pen position; the
    ## glyph's left edge stands at its left side bearing. Text is filled with the nonzero rule.
  advance*: float32 ## How far the origin moves to the next glyph, in em units.
  incomplete*: bool
    ## Whether a part of the shape was left out, or may be wrong, because the font is damaged
    ## or the glyph passes a limit. The path then holds what could be read.
