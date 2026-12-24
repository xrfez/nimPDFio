## Turns colours measured by the CIE into the sRGB of screens, for the colour spaces that give
## a white point: CalGray, CalRGB and Lab.

import std/math

type
  Vector3* = array[3, float64]
    ## A column of three numbers: X, Y and Z, or red, green and blue in linear light.
  Matrix3* = array[3, Vector3] ## Three rows.

const
  ScreenWhite*: Vector3 = [0.95047, 1.0, 1.08883] ## XYZ of the white of sRGB (D65).
  Identity3*: Matrix3 = [[1.0, 0, 0], [0.0, 1, 0], [0.0, 0, 1]]
    ## The matrix that changes nothing.
  ScreenFromXyz: Matrix3 = [
    [3.2404542, -1.5371385, -0.4985314],
    [-0.9692660, 1.8760108, 0.0415560],
    [0.0556434, -0.2040259, 1.0572252],
  ]
  # The Bradford adaptation: the three receptors of the eye, each scaled by itself.
  ReceptorsFromXyz: Matrix3 =
    [[0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]]
  XyzFromReceptors: Matrix3 = [
    [0.9869929, -0.1470543, 0.1599627],
    [0.4323053, 0.5183603, 0.0492912],
    [-0.0085287, 0.0400428, 0.9684867],
  ]

func `*`*(m: Matrix3, v: Vector3): Vector3 {.inline.} =
  ## Applies `m` to the column `v`.
  result = default(Vector3)
  for row in 0 .. 2:
    result[row] = m[row][0] * v[0] + m[row][1] * v[1] + m[row][2] * v[2]

func `*`*(a, b: Matrix3): Matrix3 =
  ## Returns the matrix that applies `b`, then `a`.
  result = default(Matrix3)
  for row in 0 .. 2:
    for column in 0 .. 2:
      for i in 0 .. 2:
        result[row][column] += a[row][i] * b[i][column]

func diagonal*(v: Vector3): Matrix3 =
  ## Returns the matrix that scales by `v`.
  [[v[0], 0.0, 0.0], [0.0, v[1], 0.0], [0.0, 0.0, v[2]]]

func isWhite*(xyz: Vector3): bool =
  ## Returns whether `xyz`, whose Y is 1, can be a white point: a light that all three
  ## receptors of the eye see.
  result = true
  for value in xyz:
    # Written so that NaN is refused, too.
    if not (value > 0):
      return false
  # Infinity fails here: it makes one of the receptors negative or no number.
  for value in ReceptorsFromXyz * xyz:
    if not (value > 0):
      return false

func screenFromXyz*(white: Vector3): Matrix3 =
  ## Returns the matrix from XYZ to linear sRGB that shows `white` as the white of the screen.
  ## `isWhite` must hold for it.
  let source = ReceptorsFromXyz * white
  let target = ReceptorsFromXyz * ScreenWhite
  let scale = [target[0] / source[0], target[1] / source[1], target[2] / source[2]]
  result = ScreenFromXyz * (XyzFromReceptors * (diagonal(scale) * ReceptorsFromXyz))

func screenEncoded*(linear: float64): float64 =
  ## Returns the sRGB value of 0 to 1 for a linear one, which is first clipped to 0 to 1.
  if not (linear > 0): # NaN becomes 0.
    0.0
  elif linear <= 0.0031308:
    linear * 12.92
  elif linear < 1:
    1.055 * pow(linear, 1 / 2.4) - 0.055
  else:
    1.0

func xyzFromLab*(l, a, b: float64): Vector3 =
  ## Returns the XYZ of a Lab colour as shares of the white point.
  func share(x: float64): float64 =
    if x >= 6 / 29:
      x * x * x
    else:
      (x - 4 / 29) * (108 / 841)

  let middle = (l + 16) / 116
  result = [share(middle + a / 500), share(middle), share(middle - b / 200)]
