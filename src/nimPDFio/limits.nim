## Resource limits and errors shared by PDF readers and decoders.

include ./buildmode

import ./objects

const MaxPdfDepth* = 64 ## Maximum supported container nesting.

type
  PdfLimits* = object
    ## Bounds for reading PDF data. Sizes are in bytes. Each comment names the chief thing
    ## that its field counts; a like thing elsewhere in a file may be held to the same
    ## field, and `PdfLimitError.limit` then names that field.
    maxDepth*: int = MaxPdfDepth
      ## Nesting of arrays and dictionaries, where a value above `MaxPdfDepth` counts as
      ## `MaxPdfDepth`, of the values in the data of a signature, and of the levels in the
      ## name of a form field.
    maxNameBytes*: int = 1024 ## Decoded bytes in one name.
    maxStringBytes*: int = 16 * 1024 * 1024 ## Decoded bytes in one string.
    maxNumberBytes*: int = 512 ## Bytes in one number token.
    maxDictEntries*: int = 1_000_000
      ## Input pairs in one dictionary, including repeated keys.
    maxObjects*: int = 8_388_607 ## Highest object number.
    maxPrevHops*: int = 256
      ## Steps from the newest cross-reference table to older ones, by `/Prev`.
    maxReferenceHops*: int = 32
      ## References followed one after another to reach one value.
    maxFilters*: int = 8 ## Entries in the `/Filter` array of one stream.
    maxDecodedStreamBytes*: int = 256 * 1024 * 1024
      ## Bytes that undoing one filter of a stream may give.
    maxPredictorRowBytes*: int = 16 * 1024 * 1024
      ## Bytes in one row that a predictor undoes, by the stream's parameters.
    maxObjectStreamObjects*: int = 1_000_000 ## Objects that one object stream lists.
    maxPages*: int = 1_000_000 ## Pages in the page tree.
    maxPageTreeDepth*: int = 64 ## Nesting of the nodes of the page tree.
    maxMapBytes*: int = 64 * 1024 * 1024
      ## Approximate memory of the objects looked up for the map positions of one page.
    maxContentBytes*: int = 256 * 1024 * 1024
      ## Unpacked content of one page: all its streams, and its forms each time that they
      ## are drawn.
    maxForms*: int = 1_000_000
      ## Form XObjects drawn on one page. One counts each time that it is drawn.
    maxFormDepth*: int = 64 ## Nesting of the form XObjects that a page draws.
    maxStateDepth*: int = 4096 ## Graphics states that a page's content saves at a time.
    maxResourceValues*: int = 10_000_000
      ## Values read to look up the names in a page's content, and to load its fonts. An
      ## object counts each time it is read, with all it holds.
    maxColourBytes*: int = 64 * 1024 * 1024
      ## Memory for the colour spaces of one page, above all for the functions of its spot
      ## colours.
    maxTintEvaluations*: int = 200_000_000
      ## Calls of the functions of spot colours for one page: for a colour of its content,
      ## for each entry of a palette and, for its images together, for each pixel of a mix
      ## of inks that differs from the one before. A long function counts as one more for
      ## each 32 steps. The images count apart from the content.
      # An image in two inks that keeps to `maxDecodedStreamBytes` has 134 million pixels
      # at most, and a photograph of 20 million in eight inks counts about 160 million.
    maxImageBytes*: int64 = 4 * 1024 * 1024 * 1024
      ## Unpacked data of all images of one page, each counted once, and a byte for every 8
      ## pixels that JBIG2 data had decoded.
    maxPoolLen*: int = 20_000_000
      ## Entries in one list of a page's drawing, such as its points.
    maxLayers*: int = 100_000 ## Layers of one file.
    maxLayerDepth*: int = 64
      ## Nesting of the layer panel and of visibility expressions. The search for layers
      ## that no list names goes no deeper either: it leaves the note `nkLayerSearchCut`
      ## and raises no error.
    maxLayerTextBytes*: int = 16 * 1024 * 1024
      ## The names and labels of all layers together, as stored in the file.
    maxLayerSearch*: int = 10_000_000
      ## Things looked at in the search for layers that no list names. The search ends
      ## there with the note `nkLayerSearchCut` and raises no error.
    maxTargetBytes*: int = 512 * 1024 * 1024
      ## Approximate memory of the objects looked up for the named places of a file and
      ## for all targets read with them. An object counts each time it is looked up.
      ## `annotations` counts the targets of each page anew, but not the places.
      ## Counted apart, it also bounds the list of bookmarks together with the titles,
      ## colours and other entries looked up for it, the labels of all pages together
      ## with what is looked up for them, also when `selectPages` reads them, and the
      ## annotations of one page in the same way,
      ## whether `annotations` lists them or `drawList` paints them.
    maxPageLabelBytes*: int = 1024
      ## UTF-8 bytes in the label of one page. A longer label raises no error: the page
      ## has its plain number instead, with the note `nkPageLabelLong`.
    maxGlyphs*: int = 65_535 ## Glyphs in one font program.
    maxFontEntries*: int = 1_000_000 ## Entries read from the lists of one font.
    maxCmapEntries*: int = 262_144
      ## Mappings and code space ranges in one character map.
    maxCmapTextBytes*: int = 16 * 1024 * 1024
      ## UTF-8 bytes of all texts in one character map.
    maxTextBytes*: int = 16 * 1024 * 1024
      ## UTF-8 bytes in the text of one page, with what stands between its words. The
      ## letters of words left out count too, second prints and unseen words alike.
    maxSigners*: int = 100 ## Signers in the data of one signature.
    maxCertificates*: int = 100 ## Certificates in the data of one signature.
    maxAttributes*: int = 1000
      ## Attributes of all signers in the data of one signature together.
    maxCachedBytes*: int = 64 * 1024 * 1024
      ## Approximate memory for the parsed objects that a reader keeps. A colour space
      ## written in place is kept with the resources it stands in, not here: those can
      ## take up to as much again for each resource dictionary. Exceeding it raises no
      ## error: what is not kept is read again. The object stream unpacked last is held
      ## beyond it, whatever its size, until another one is read.

  PdfSyntaxError* = object of PdfError ## Invalid PDF syntax or input offset.
    offset*: int ## Zero-based byte offset into the input.

  PdfLimitError* = object of PdfError ## A reader resource limit was exceeded.
    limit*: string
      ## Name of the limit: a field of `PdfLimits`, a parameter of the call, or a ceiling
      ## built into the library.

  PdfUnsupportedError* = object of PdfError ## A PDF feature is unsupported.
    feature*: string ## Name of the feature.

  PdfPasswordError* = object of PdfError
    ## Neither the password given nor the empty one opens a protected file.

  PdfStoppedError* = object of PdfError
    ## The caller stopped drawing, loading images, painting a page or taking its text.

  PdfStop* = proc(): bool {.closure, gcsafe, raises: [].}
    ## Return true to stop the current call. Runs on the caller's thread.

proc stopped() {.noinline, noreturn.} =
  raise newException(PdfStoppedError, "PDF operation stopped")

template checkStop*(stop: PdfStop) =
  ## Raises `PdfStoppedError` when the caller asks to stop.
  if not stop.isNil:
    if stop():
      stopped()

template checkStop*(stop: PdfStop, index: SomeInteger) =
  ## Check at the end of each batch of 256 units of work, indexed from zero.
  if (index and 255) == 255:
    checkStop(stop)

proc syntaxError*(offset: int, message: string): ref PdfSyntaxError =
  ## Creates a syntax error at the given byte offset.
  result = newException(PdfSyntaxError, message & " at byte " & $offset)
  result.offset = offset

func isField(limit: string): bool =
  result = false
  for name, _ in PdfLimits().fieldPairs:
    if name == limit:
      return true

func remedy(limit: string): string =
  ## Says whether the caller can raise the limit, and where.
  case limit
  of "maxDepth":
    "PdfLimits.maxDepth can be raised; arrays and dictionaries stop at " & $MaxPdfDepth
  of "maxPoolLen":
    "PdfLimits.maxPoolLen, or the parameter of initDrawBuilder, can be raised"
  of "maxClipDepth":
    "a parameter of initDrawBuilder, which can be raised"
  of "maxPixels", "maxEntries":
    "a parameter of the call, which can be raised"
  elif limit.isField:
    "PdfLimits." & limit & " can be raised"
  else:
    "fixed by the library"

proc limitError*(limit: string): ref PdfLimitError =
  ## Creates an error naming the exceeded limit, and saying whether it can be raised.
  result = newException(
    PdfLimitError, "PDF limit exceeded: " & limit & " (" & remedy(limit) & ")"
  )
  result.limit = limit
