## A decoded picture as the data of a PDF image stream: what every image decoder returns.

type
  RawStatus* = enum
    rsWhole ## the whole picture was decoded
    rsCut ## the data ends before the picture is complete
    rsDamaged ## the data is invalid part of the way through

  RawImage* = object ## Samples as a PDF image stream holds them.
    width*, height*, components*, bitsPerComponent*: int
    samples*: string
      ## top row first, the components of a pixel together, each row padded to a
      ## whole byte; always `height` rows, whatever `status` says
    status*: RawStatus
    decodedRows*: int
      ## rows from the top that hold picture data; nothing was decoded from this
      ## row on. `height` when every row has some, which a picture that is not
      ## `rsWhole` can also have (a progressive one is then only coarser).
