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

proc findByType(r: var PdfReader): PdfFound =
  ## Finds a catalog among all objects, or returns a null. One whose pages can be found
  ## is preferred, then the highest number, as an update adds its objects at the end.
  result = PdfFound()
  let refs = r.refs
  for i in countdown(refs.high, 0):
    let found = PdfFound(id: refs[i], value: r.lookUpAny(toPdf(refs[i])))
    if found.value.kind == pkDict and r.hasType(found.value.dictVal, "Catalog"):
      if r.hasPages(found.value.dictVal):
        return found
      elif result.value.kind == pkNull:
        result = found

proc catalog*(r: var PdfReader): PdfCatalog =
  ## Returns the catalog that the trailer's `/Root` leads to. One without
  ## `/Type /Catalog` is taken when it has pages, with a note. When `/Root` leads to
  ## no catalog, every object is searched for one by its `/Type`, at each call, and
  ## the one found is noted.
  ## Raises `PdfSyntaxError` when the file has no catalog, and `PdfLimitError` when
  ## the one `/Root` names exceeds a limit.
  var found = r.lookUp(r.trailer.getOrDefault("Root"))
  let isDict = found.value.kind == pkDict
  if not (isDict and r.hasType(found.value.dictVal, "Catalog")):
    if isDict and r.hasPages(found.value.dictVal):
      r.addNote(nkCatalogType, found.id.num)
    else:
      found = r.findByType()
      if found.value.kind == pkNull:
        raise syntaxError(0, "the PDF file has no document catalog")
      r.addNote(nkRootWrong, found.id.num)
  result = PdfCatalog(id: found.id, dict: move(found.value.dictVal))
