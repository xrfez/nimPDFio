## Works out where the look of an annotation lies on its page.

import std/options
import ../geometry
from ../doc/pages import PdfBox

func placement*(matrix: Matrix, box, place: PdfBox): Option[Matrix] =
  ## The matrix that brings a look into its `place` on the page, to be applied after the
  ## look's own `matrix`. It moves and scales, so that the upright box around `box`, as
  ## `matrix` leaves it, covers `place`. None when the look has no area to scale, or when
  ## the numbers are beyond what can be reckoned with.
  let
    # The least and the greatest place that a corner of `box` comes to.
    left =
      min(matrix[0] * box.left, matrix[0] * box.right) +
      min(matrix[2] * box.bottom, matrix[2] * box.top) + matrix[4]
    right =
      max(matrix[0] * box.left, matrix[0] * box.right) +
      max(matrix[2] * box.bottom, matrix[2] * box.top) + matrix[4]
    bottom =
      min(matrix[1] * box.left, matrix[1] * box.right) +
      min(matrix[3] * box.bottom, matrix[3] * box.top) + matrix[5]
    top =
      max(matrix[1] * box.left, matrix[1] * box.right) +
      max(matrix[3] * box.bottom, matrix[3] * box.top) + matrix[5]
    across = (place.right - place.left) / (right - left)
    up = (place.top - place.bottom) / (top - bottom)
    placed: Matrix =
      [across, 0, 0, up, place.left - across * left, place.bottom - up * bottom]
  # A matrix that is flat or not finite has no inverse.
  if matrix.inverse.isSome and (placed * matrix).inverse.isSome:
    result = some(placed)
  else:
    result = none(Matrix)
