## Resource limits and errors shared by PDF readers and decoders.

import ./objects

const MaxPdfDepth* = 64 ## Maximum supported container nesting.

type
  PdfLimits* = object ## Bounds for reading PDF data. Sizes are in bytes.
    maxDepth*: int = MaxPdfDepth ## Nesting of arrays, dictionaries and tagged values.
    maxNameBytes*: int = 1024 ## Decoded bytes in one name.
    maxStringBytes*: int = 16 * 1024 * 1024 ## Decoded bytes in one string.
    maxNumberBytes*: int = 512
      ## Bytes in one number token. The writer uses up to 327 for a real.
    maxDictEntries*: int = 1_000_000
      ## Input pairs in one dictionary, including repeated keys.
    maxObjects*: int = 8_388_607
    maxPrevHops*: int = 256
    maxReferenceHops*: int = 32
    maxFilters*: int = 8
    maxDecodedStreamBytes*: int = 256 * 1024 * 1024
    maxPredictorRowBytes*: int = 16 * 1024 * 1024
    maxObjectStreamObjects*: int = 1_000_000 ## Objects that one object stream lists.
    maxPages*: int = 1_000_000
    maxPageTreeDepth*: int = 64
    maxMapBytes*: int = 64 * 1024 * 1024
      ## Approximate memory of the objects looked up for the map positions of one page.
      ## An object counts each time it is looked up.
    maxContentBytes*: int = 256 * 1024 * 1024
      ## Unpacked content of one page: all its streams, and its forms each time that they
      ## are drawn.
    maxForms*: int = 1_000_000
      ## Form XObjects drawn on one page. One counts each time that it is drawn.
    maxFormDepth*: int = 64 ## Nesting of the form XObjects that a page draws.
    maxStateDepth*: int = 4096 ## Graphics states that a page's content saves at a time.
    maxResourceValues*: int = 10_000_000
      ## Values read to look up the names in a page's content, and for its forms and
      ## layer rules. An object counts each time it is read, with all it holds. A colour
      ## space that was kept counts once, when it is read, not when it is found.
    maxColourBytes*: int = 64 * 1024 * 1024
      ## Memory for the colour spaces of one page: the streams of their functions, each
      ## as long as it is packed or unpacked, whichever is more, and what the spaces that
      ## are kept hold beside a fixed size, such as names and functions. A space counts
      ## when it is read, not when it is found.
    maxPoolLen*: int = 20_000_000
      ## Entries in each list of a page's drawing: its items, points, styles and so on.
    maxLayers*: int = 100_000
    maxLayerDepth*: int = 64
      ## Nesting of the layer panel, of visibility expressions and of form XObjects
      ## searched for layers. The search leaves out what lies deeper and raises no error.
    maxLayerTextBytes*: int = 16 * 1024 * 1024
      ## The names and labels of all layers together, as stored in the file.
    maxLayerSearch*: int = 10_000_000
      ## Resources looked at in the search for unlisted layers. The search ends there and
      ## raises no error.
    maxTargetBytes*: int = 512 * 1024 * 1024
      ## Approximate memory of the objects looked up for the named places of a file and
      ## for all targets read with them. An object counts each time it is looked up.
    maxGlyphs*: int = 65_535 ## Glyphs in one font program.
    maxFontEntries*: int = 1_000_000
      ## Work on the lists of one font: an element of `/Differences`, `/W` or `/W2`, and
      ## each character number that a range in `/W` or `/W2` covers, count as one.
    maxCmapEntries*: int = 262_144
      ## Mappings and code space ranges in one character map.
    maxCmapTextBytes*: int = 16 * 1024 * 1024
      ## UTF-8 bytes of all texts in one character map.
    maxSigners*: int = 100 ## Signers in the data of one signature.
    maxCertificates*: int = 100 ## Certificates in the data of one signature.
    maxAttributes*: int = 1000
      ## Attributes of all signers in the data of one signature together, signed or not.
    maxCachedBytes*: int = 64 * 1024 * 1024
      ## Approximate memory for parsed objects, unpacked object streams and colour spaces
      ## that a reference leads to, which a reader keeps together. A colour space written
      ## in place is kept with the resources it stands in, not here: those can take up to
      ## as much again for each resource dictionary. Exceeding it raises no error: they
      ## are read again. 0 keeps none.

  PdfSyntaxError* = object of PdfError ## Invalid PDF syntax or input offset.
    offset*: int ## Zero-based byte offset into the input.

  PdfLimitError* = object of PdfError ## A reader resource limit was exceeded.
    limit*: string ## Name of the corresponding PdfLimits field.

  PdfUnsupportedError* = object of PdfError ## A PDF feature is unsupported.
    feature*: string ## Name of the feature.

  PdfPasswordError* = object of PdfError
    ## Neither the password given nor the empty one opens a protected file.

proc syntaxError*(offset: int, message: string): ref PdfSyntaxError =
  ## Creates a syntax error at the given byte offset.
  result = newException(PdfSyntaxError, message & " at byte " & $offset)
  result.offset = offset

proc limitError*(limit: string): ref PdfLimitError =
  ## Creates an error naming the exceeded limit.
  result = newException(PdfLimitError, "PDF limit exceeded: " & limit)
  result.limit = limit
