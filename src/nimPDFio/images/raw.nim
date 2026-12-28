## A decoded picture as the data of a PDF image stream: what every image decoder returns.

from ../codecs/decoded import DecodeStatus

export DecodeStatus

type RawImage* = object
  ## Samples as a PDF image stream holds them. `dsWhole`: the whole picture was
  ## decoded. `dsCut`: the data ends before the picture is complete.
  ## `dsDamaged`: the data is invalid part of the way through.
  width*, height*, components*, bitsPerComponent*: int
  samples*: string
    ## top row first, the components of a pixel together, each row padded to a
    ## whole byte; always `height` rows, whatever `status` says
  status*: DecodeStatus
  decodedRows*: int
    ## rows from the top that hold picture data; what stands from this row on is not
    ## to be shown: zero samples, or guesses in a `dsDamaged` JPEG picture. `height`
    ## when every row has some, which a picture that is not `dsWhole` can also have (a
    ## progressive one is then only coarser). Rows above it can hold zero samples or
    ## guesses in a `dsDamaged` JPEG picture, whose decoding goes on below the damage
    ## where it can.
