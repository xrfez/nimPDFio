## Shows the four printing inks on a screen.
##
## A dot of paper carries one of sixteen overprints of cyan, magenta, yellow and black. The
## colour seen is their mean, each weighted by the area it covers (Neugebauer's equations).
## Without a profile a file does not say what its inks look like. The colours below are those of
## common web offset inks (SWOP), as measured in the pictures that Poppler makes.

const
  # The first ink changes fastest: paper, C, M, CM, Y, CY, MY, CMY, then the same with K.
  Overprints: array[16, array[3, int]] = [
    [0xff, 0xff, 0xff],
    [0x00, 0xad, 0xef],
    [0xec, 0x00, 0x8c],
    [0x2e, 0x31, 0x92],
    [0xff, 0xf2, 0x00],
    [0x00, 0xa6, 0x50],
    [0xed, 0x1c, 0x24],
    [0x36, 0x36, 0x39],
    [0x23, 0x1f, 0x20],
    [0x00, 0x0f, 0x24],
    [0x24, 0x00, 0x00],
    [0x00, 0x00, 0x02],
    [0x1c, 0x1a, 0x00],
    [0x00, 0x13, 0x00],
    [0x22, 0x00, 0x00],
    [0x00, 0x00, 0x00],
  ]
  BlockPixels = 128 # Fits the first cache many times over.

type Mixture = array[16, float32]
  # One channel as a sum of products of inks: entry 5 is the factor of cyan times yellow.

func mixtures(): array[3, Mixture] =
  # Multiplying out the weights: each ink takes the entries without it from those with it.
  result = default(array[3, Mixture])
  for channel, mixture in result.mpairs:
    for i, factor in mixture.mpairs:
      factor = float32(Overprints[i][channel])
    for ink in [1, 2, 4, 8]:
      for i in 0 .. 15:
        if (i and ink) != 0:
          mixture[i] -= mixture[i - ink]

const Mixtures = mixtures()

template mixed[T](mixture: Mixture, c, m, y, k: T): T =
  # Inks of 0 to 1 to a channel of 0 to 255.
  template pair(i: int): T =
    T(mixture[i]) + T(mixture[i + 1]) * c

  template four(i: int): T =
    pair(i) + pair(i + 2) * m

  four(0) + four(4) * y + (four(8) + four(12) * y) * k

func screenFromInks*(c, m, y, k: float64): array[3, float64] =
  ## Returns the red, green and blue, 0 to 1, of inks of 0 to 1.
  result = default(array[3, float64])
  for channel, value in result.mpairs:
    value = clamp(mixed(Mixtures[channel], c, m, y, k) / 255, 0.0, 1.0)

# Every index from here on is under a length checked before, and a mean of bytes is a byte.
{.push checks: off.}

func mixChannel(
    mixture: static Mixture,
    c, m, y, k: array[BlockPixels, float32],
    values: var array[BlockPixels, int32],
) {.inline.} =
  for i in 0 ..< BlockPixels:
    values[i] = int32(mixed(mixture, c[i], m[i], y[i], k[i]) + 0.5'f32)

func convertInks*(inks: openArray[byte], pixels: var openArray[byte]) =
  ## Converts 4 bytes of inks a pixel to 3 bytes of red, green and blue. 255 is full ink.
  let count = inks.len div 4
  doAssert inks.len == count * 4 and pixels.len == count * 3
  var c, m, y, k: array[BlockPixels, float32]
  var red, green, blue: array[BlockPixels, int32]
  var first = 0
  while first < count:
    let size = min(BlockPixels, count - first)
    for i in 0 ..< size:
      let at = (first + i) * 4
      c[i] = float32(inks[at]) * (1 / 255)
      m[i] = float32(inks[at + 1]) * (1 / 255)
      y[i] = float32(inks[at + 2]) * (1 / 255)
      k[i] = float32(inks[at + 3]) * (1 / 255)
    mixChannel(Mixtures[0], c, m, y, k, red)
    mixChannel(Mixtures[1], c, m, y, k, green)
    mixChannel(Mixtures[2], c, m, y, k, blue)
    for i in 0 ..< size:
      let at = (first + i) * 3
      pixels[at] = byte(red[i])
      pixels[at + 1] = byte(green[i])
      pixels[at + 2] = byte(blue[i])
    first += size

{.pop.}
