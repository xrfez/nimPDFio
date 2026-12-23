## What the stream decoders of this folder return.

type
  DecodeStatus* = enum
    dsWhole ## The data is complete.
    dsCut ## The input ends too soon: inside a unit, or before the end mark.
    dsDamaged
      ## The input holds something that cannot be decoded, which ended the output.

  Decoded* = object
    ## The bytes a decoder could read, and what kept it from reading more.
    data*: string ## The bytes decoded, up to the fault if there was one.
    status*: DecodeStatus
    offset*: int
      ## Where in the input the fault showed: its length when it is cut. 0 in whole data.
