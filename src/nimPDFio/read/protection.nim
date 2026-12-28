## Decrypts what the reader takes from a protected file, and leaves alone what such a file
## never encrypts.
##
## `reader` needs this and so cannot be imported here. The procs that look something up in
## the file are generic for that reason: `R` is `PdfReader`, with its `lookUp`,
## `readAnyGeneration`, `limits` and `addNote`.

import std/[options, sequtils, sets]
import ../[lexer, limits, objects, streamdata, xref]
import ./decrypt

type
  Protection* = object ## What it takes to read a protected file, from `openProtection`.
    cipher: FileCipher
    clear: HashSet[int32]
      ## The objects that /Encrypt and /ID lead to, whose strings are never encrypted.

  CryptFaults* = set[PdfNoteKind] ## What was wrong with the protection of one object.

  FoundLock = object ## What `findLock` found.
    id: PdfRef ## The last reference followed. Its number is 0 for a direct value.
    value: PdfObject ## Never a reference.
    isOtherGeneration: bool ## A reference on the way names another one than it leads to.

const CipherEntries = [
  "Filter", "V", "R", "Length", "P", "O", "U", "OE", "UE", "Perms", "EncryptMetadata",
  "StmF", "StrF", "EFF", "CF",
] ## What `initFileCipher` reads. Only these are followed, as others can lead anywhere.

func faultsOf(notes: set[CryptNote]): CryptFaults =
  result = {}
  for note in notes:
    result.incl(
      case note
      of cnDataCut: nkCryptCut
      of cnDataDamaged: nkCryptDamaged
      else: nkCryptEntry
    )

# Opening the file.

proc follow[R](r: var R, clear: var HashSet[int32], value: PdfObject): PdfObject =
  ## What `value` is or leads to. The object it leads to is noted down as clear.
  let found = r.lookUp(value)
  if found.id.num > 0:
    clear.incl found.id.num
  result = found.value

proc cryptFilters[R](r: var R, clear: var HashSet[int32], listed: PdfDict): PdfDict =
  ## /CF with nothing but the /CFM of each filter.
  # Many references to one large object would take long.
  if listed.len > r.limits.maxFilters:
    raise limitError("maxFilters")
  result = PdfDict()
  for name, entry in listed:
    var filter = r.follow(clear, entry)
    if filter.kind == pkDict:
      let cfm = r.follow(clear, filter.dictVal.getOrDefault("CFM"))
      filter = toPdf(initPdfDict(@[("CFM", cfm)]))
    result[name] = filter

proc cipherDict[R](r: var R, clear: var HashSet[int32], encrypt: PdfDict): PdfDict =
  ## The /Encrypt dictionary without a reference in it.
  result = PdfDict()
  for key in CipherEntries:
    var value = r.follow(clear, encrypt.getOrDefault(key))
    if key == "CF" and value.kind == pkDict:
      value = toPdf(r.cryptFilters(clear, value.dictVal))
    result[key] = value

proc firstId[R](r: var R, clear: var HashSet[int32], id: PdfObject): string =
  ## The first half of /ID, or "" when there is none.
  result = ""
  let halves = r.follow(clear, id)
  if halves.kind == pkArray:
    for i in 0 ..< min(2, halves.arrayVal.len):
      let half = r.follow(clear, halves.arrayVal[i])
      if i == 0 and half.kind == pkString:
        result = half.strVal

func lostStart(): ref PdfSyntaxError =
  newException(
    PdfSyntaxError, "damaged PDF encryption: the /Encrypt dictionary has lost its start"
  )

func isRestOfLock(data: openArray[byte], body: int, limits: PdfLimits): bool =
  ## Whether the object from `body` on is what is left of an /Encrypt dictionary without its
  ## `<<`: it has a `>>` too many, or an entry of such a dictionary with a value behind it.
  ## Read by tokens, so that words in a string or a comment do not count.
  const Values = {tkInteger, tkReal, tkName, tkString, tkArrayStart, tkDictStart}
  result = false
  var
    pos = body
    depth = 0
    isBehindEntry = false
    isOpen = true
  while isOpen and not result:
    var token = PdfToken(kind: tkKeyword)
    try:
      token = nextToken(data, pos, limits)
    except PdfSyntaxError as error:
      # The end of a string that has lost its start too, for example.
      pos = min(max(pos, error.offset) + 1, data.len)
    except PdfLimitError:
      isOpen = false
    result =
      depth == 0 and
      (token.kind == tkDictEnd or (isBehindEntry and token.kind in Values))
    isBehindEntry = token.kind == tkName and token.text in CipherEntries
    case token.kind
    of tkArrayStart, tkDictStart:
      inc depth
    of tkArrayEnd, tkDictEnd:
      depth = max(0, depth - 1)
    of tkEof:
      isOpen = false
    of tkKeyword:
      isOpen = isOpen and not token.isKeyword(ObjectEnd)
    of tkInteger, tkReal, tkName, tkString:
      discard

func checkNoLock*(data: string, body: int, table: XrefTable, limits: PdfLimits) =
  ## Raises `PdfSyntaxError` when the object from `body` on, which /Encrypt leads to and which
  ## was read as no dictionary, is one that has lost its start.
  # Damage can reach into the next object, which has names of its own, and hide its header.
  # So it ends where the table places the next one, whatever stands there.
  var stop = data.len
  for entry in table.entries:
    if entry.isPlaced and entry.offset > body - table.base and
        entry.offset < stop - table.base:
      stop = table.base + int(entry.offset)
  if isRestOfLock(data.toOpenArrayByte(0, stop - 1), body, limits):
    raise lostStart()

func hasLockEntries(trailer: PdfDict): bool =
  ## Whether the entries of a dictionary that stood in the trailer itself and has lost its
  ## `<<` are now among those of the trailer.
  # A cross-reference stream has a /Filter and a /Length of its own.
  CipherEntries.anyIt(it notin ["Filter", "Length"] and it in trailer)

proc findLock[R](r: var R, encrypt: PdfObject): FoundLock =
  ## Follows the trailer's /Encrypt to a value that is no reference. Unlike `lookUp`, it
  ## takes nothing for null that the file does not say is null: a protected file whose
  ## /Encrypt was not found would be read as unprotected, its texts as they are stored.
  ## Raises like `readAnyGeneration`, and `PdfSyntaxError` after `maxReferenceHops`
  ## references, which also ends a circle of them, and for a dictionary in the trailer that
  ## has lost its start.
  mixin limits, readAnyGeneration, trailer
  result = FoundLock(value: encrypt)
  var hops = 0
  while result.value.kind == pkRef:
    result.id = result.value.refVal
    if hops >= r.limits.maxReferenceHops:
      raise newException(
        PdfSyntaxError,
        "damaged PDF encryption: /Encrypt leads through too many references or a circle",
      )
    inc hops
    result.value = r.readAnyGeneration(result.id, result.isOtherGeneration)
  if result.value.kind != pkDict and r.trailer.hasLockEntries:
    raise lostStart()

proc openProtection*[R](
    r: var R, encrypt, id: PdfObject, password: string
): Option[Protection] =
  ## Opens a file whose trailer has these values for /Encrypt and /ID. Notes what was mended,
  ## with the number of the /Encrypt dictionary, that this one was found under another
  ## generation, and a password that was not needed. When `encrypt` leads to a value that is
  ## no dictionary, notes that and returns none: the file is read as unprotected.
  ## Raises like `initFileCipher` and `findLock`.
  mixin addNote, limits, lookUp
  let found = r.findLock(encrypt)
  if found.value.kind == pkDict:
    var protection = Protection()
    if found.id.num > 0:
      protection.clear.incl found.id.num
    let dict = r.cipherDict(protection.clear, found.value.dictVal)
    protection.cipher = initFileCipher(dict, r.firstId(protection.clear, id), password)
    if found.isOtherGeneration:
      r.addNote(nkCryptEntry, found.id.num)
    for what in protection.cipher.notes.faultsOf:
      r.addNote(what, found.id.num)
    if protection.cipher.usedEmpty:
      r.addNote(nkPasswordUnneeded)
    result = some(protection)
  else:
    r.addNote(nkCryptAbsent, found.id.num)
    result = none(Protection)

func isClear*(p: Protection, num: int32): bool =
  ## Whether object `num` belongs to /Encrypt or /ID, which are never encrypted.
  num in p.clear

# Strings and streams.

proc decryptStrings*(
    p: Protection, id: PdfRef, value: var PdfObject, faults: var CryptFaults
) =
  ## Decrypts every string in `value`, which is object `id` or a part of it.
  ## The /Contents of a signature stays: it is what the /ByteRange beside it leaves out.
  template decryptEntries(dict: var PdfDict) =
    let isSigned = dict.getOrDefault("ByteRange").kind != pkNull
    for key, entry in dict.mpairs:
      if not (isSigned and key == "Contents"):
        p.decryptStrings(id, entry, faults)

  case value.kind
  of pkString:
    var clear = p.cipher.decryptString(id, move(value.strVal))
    value.strVal = move(clear.data)
    faults.incl clear.notes.faultsOf
  of pkArray:
    for item in value.arrayVal.mitems:
      p.decryptStrings(id, item, faults)
  of pkDict:
    decryptEntries(value.dictVal)
  of pkStream:
    decryptEntries(value.streamDict)
  of pkNull, pkBool, pkInt, pkReal, pkName, pkRef:
    discard

func isCrypt(filter: PdfObject): bool =
  filter.kind == pkName and string(filter.nameVal) == "Crypt"

proc followItems[R](r: var R, value: PdfObject): PdfObject =
  ## What `value` is or leads to, and the same for the items of an array.
  result = r.lookUp(value).value
  if result.kind == pkArray:
    # `decoded` refuses a stream with more filters.
    for i in 0 ..< min(result.arrayVal.len, r.limits.maxFilters):
      result.arrayVal[i] = r.lookUp(result.arrayVal[i]).value

proc cryptEntries*[R](r: var R, stream: PdfDict): PdfDict =
  ## What the dictionary of a stream says of its encryption, without a reference in it: its
  ## /Type, its /Filter, and the parameters if one of the filters is /Crypt.
  mixin limits, lookUp
  result = PdfDict()
  result["Type"] = r.lookUp(stream.getOrDefault("Type")).value
  let filter = r.followItems(stream.getOrDefault("Filter"))
  if filter.isCrypt or (filter.kind == pkArray and filter.arrayVal.anyIt(it.isCrypt)):
    template followName(parms: var PdfObject) =
      if parms.kind == pkDict:
        let name = r.lookUp(parms.dictVal.getOrDefault("Name")).value
        parms = toPdf(initPdfDict(@[("Name", name)]))

    let key = if "DecodeParms" in stream: "DecodeParms" else: "DP"
    var parms = r.followItems(stream.getOrDefault(key))
    if parms.kind == pkArray:
      for item in parms.arrayVal.mitems:
        followName(item)
    else:
      followName(parms)
    result[key] = parms
  result["Filter"] = filter

proc decryptData*(
    p: Protection,
    id: PdfRef,
    entries: PdfDict,
    data: sink string,
    faults: var CryptFaults,
): string =
  ## Decrypts the data of stream `id`, whose dictionary gave `entries` to `cryptEntries`.
  ## Raises like `decryptStream`.
  var clear = p.cipher.decryptStream(id, entries, data)
  faults.incl clear.notes.faultsOf
  result = move(clear.data)
