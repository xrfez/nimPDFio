## Finds the document catalog, from which the pages, bookmarks and layers of a file hang.

import ../[limits, objects, reader]

type PdfCatalog* = object ## The document catalog.
  id*: PdfRef ## Its number is 0 when the catalog stands in the trailer itself.
  dict*: PdfDict

proc lookUpAny(r: var PdfReader, value: PdfObject): PdfObject =
  ## Looks up a value that may turn out not to be needed, so an object beyond a limit
  ## is noted and counts as null.
  try:
    result = r.lookUp(value).value
  except PdfLimitError:
    r.addNote(nkObjectUnreadable, value.refVal.num)
    result = toPdf()

proc hasType(r: var PdfReader, dict: PdfDict, name: string): bool =
  let kind = r.lookUpAny(dict.getOrDefault("Type"))
  result = kind.kind == pkName and string(kind.nameVal) == name

proc hasPages(r: var PdfReader, dict: PdfDict): bool =
  r.lookUpAny(dict.getOrDefault("Pages")).kind == pkDict

proc findAtRoot(r: var PdfReader): PdfFound =
  ## Returns the catalog that the trailer's `/Root` leads to, or a null.
  result = r.lookUp(r.trailer.getOrDefault("Root"))
  if result.value.kind != pkDict:
    result = PdfFound()
  elif not r.hasType(result.value.dictVal, "Catalog"):
    if r.hasPages(result.value.dictVal):
      r.addNote(nkCatalogType, result.id.num)
    else:
      result = PdfFound()

proc findByType(r: var PdfReader, refs: openArray[PdfRef]): PdfFound =
  ## Finds a catalog among the given objects, or returns a null. One whose pages can be
  ## found is preferred, then the highest number, as an update adds its objects at the
  ## end.
  result = PdfFound()
  for i in countdown(refs.high, 0):
    let found = PdfFound(id: refs[i], value: r.lookUpAny(toPdf(refs[i])))
    if found.value.kind == pkDict and r.hasType(found.value.dictVal, "Catalog"):
      if r.hasPages(found.value.dictVal):
        # Not `return found`: Nim 2.4.2 would never free the catalog that `result` holds.
        result = found
        break
      elif result.value.kind == pkNull:
        result = found

proc catalog*(r: var PdfReader): PdfCatalog =
  ## Returns the catalog that the trailer's `/Root` leads to. One without
  ## `/Type /Catalog` is taken when it has pages, with a note. When `/Root` leads to
  ## no catalog, every object is searched for one by its `/Type`, at each call, and
  ## the one found is noted. If the search meets a wrong entry, which has the file
  ## scanned, `/Root` is followed again, as the object it names may have been hidden.
  ## Raises `PdfSyntaxError` when the file has no catalog, and `PdfLimitError` when
  ## the one `/Root` names exceeds a limit.
  var found = r.findAtRoot()
  var searched: seq[PdfRef] = @[]
  # The file is scanned at most once, so the objects in use change at most once.
  while found.value.kind == pkNull and searched != r.refs:
    searched = r.refs
    found = r.findByType(searched)
    if searched != r.refs:
      found = r.findAtRoot()
    elif found.value.kind != pkNull:
      r.addNote(nkRootWrong, found.id.num)
  if found.value.kind == pkNull:
    raise (ref PdfSyntaxError)(
      msg:
        "the PDF file has no document catalog, from which its pages are found: " &
        "it is damaged or incomplete",
      offset: -1,
    )
  result = PdfCatalog(id: found.id, dict: move(found.value.dictVal))
