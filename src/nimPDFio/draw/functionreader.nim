## Reads the functions of a file: the tint of a spot colour, the colours of a shading.

import ../[filters, limits, objects, reader]
import ../paint/functions
from ./resources import ValueBudget, find, takeColour

proc readFunction*(
    r: var PdfReader, budget: ValueBudget, obj: sink PdfObject
): PdfFunction =
  ## Reads one function of type 0, 2, 3 or 4 with all its parts. `obj` is its dictionary or
  ## a reference. A function that is a stream has to be given by its reference, as only
  ## that leads to its data: the stream itself raises `PdfValueError`.
  ##
  ## Every object read counts in `budget`, each time that a reference leads to it. A
  ## damaged or missing one counts as null and is noted, and so are faults of a stream,
  ## which is used as far as it can be unpacked.
  ##
  ## Raises like `parseFunction` and, for its streams, like `decoded`. Raises
  ## `PdfLimitError` past `maxResourceValues` and `maxReferenceHops`, and when the streams
  ## of all parts take more than `maxDecodedStreamBytes` together, packed or unpacked. One
  ## that is a part several times counts each time. Each counts towards `maxColourBytes`,
  ## too, as long as it is packed or unpacked, whichever is more.
  if obj.kind == pkStream:
    raise
      newException(PdfValueError, "expected a reference to the stream of a function")
  # A closure cannot hold a `var` parameter. This one ends with the call: a function
  # keeps no callback.
  let
    file = addr r
    most = r.limits.maxDecodedStreamBytes
  var packedBytes = 0
  proc part(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
    let found = budget.find(file[], toPdf(target))
    result = found.value
    if result.kind == pkStream:
      # Unpacking takes time even where nothing comes out.
      let packed = file[].streamPlace(found.id).len
      packedBytes += packed
      if packedBytes > most:
        raise limitError("maxDecodedStreamBytes")
      budget.takeColour(file[], packed)
      let data = file[].decoded(found.id)
      budget.takeColour(file[], max(0, data.len - packed))
      result.streamData = substr(data.toOpenArrayChar(0, data.high))

  result = parseFunction(obj, part, r.limits)
