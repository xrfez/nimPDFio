## Opens a file protected by a password with what its /Encrypt dictionary says, and gives the
## clear bytes of its strings and streams.
##
## Give the dictionaries with their references resolved: one that is left counts as a value of
## the wrong kind. What a file never encrypts is up to the caller, who does not ask for it: the
## strings of the /Encrypt dictionary and of /ID, everything inside an object stream, and
## /Contents of a signature.

import std/[math, options, tables]
import ../[limits, objects]
import ../codecs/decoded
import ../crypto/standard

type
  CryptNote* = enum
    ## What was mended or found wrong, in the dictionary or in some data.
    cnNoFilter
      ## /StmF or /StrF is missing: the streams or the strings count as not encrypted.
    cnFilter
      ## A crypt filter is not in /CF or has no usable /CFM. The usual method stands in: RC4 for
      ## /V 1 and 2, AES-128 for /V 4, AES-256 for /V 5.
    cnMethod ## /CFM names AES with the wrong length of key. The right one was used.
    cnRevision
      ## /R is missing, or does not belong to /V. What opened the file is /R as it stands or
      ## a usual one for /V.
    cnKeyLength
      ## /Length is missing, impossible, or not what opened the file: 128 or 40 bits did,
      ## with /V 4 a key other than 128, or with /V 1 the /Length that counts for nothing
      ## there.
    cnNumber
      ## /V, /R, /Length or /P is a whole number as a real, or /P is written without its sign.
    cnMetadata ## /EncryptMetadata is no boolean and counts as true.
    cnPermissions ## /P is missing or damaged: nothing is allowed.
    cnPerms ## /Perms is missing, damaged, or differs from /P or /EncryptMetadata.
    cnShortEntry
      ## /O, /OE or /UE is too short, so that only one of the two passwords opens the file.
    cnDataCut ## The data does not end with a whole block. Its whole blocks are given.
    cnDataDamaged ## The data does not end with padding. All of it is given.

  FileCipher* = object ## What it takes to read a protected file, from `initFileCipher`.
    key*: FileKey
      ## Its `password` tells whether the user's or the owner's password fitted.
    usedEmpty*: bool ## The empty password opened the file, as the given one did not.
    strings*: CryptMethod ## How strings are encrypted.
    streams*: CryptMethod
      ## How streams are, unless `decryptStream` finds a reason otherwise.
    encryptMetadata*: bool ## False when streams of /Type /Metadata are not encrypted.
    permissions*: set[Permission]
      ## What /P allows those who open the file with the user's password. Nothing enforces it.
    notes*: set[CryptNote] ## What was mended in the dictionary.
    version: int ## /V.
    revision: int ## The /R that opened the file.
    filters: Table[string, string]
      ## The /CFM of each crypt filter in /CF, "" for one that names no method.
    attachments: PdfObject
      ## /EFF, the name of the filter of embedded files. Null without one.

  ClearData* = object ## A string or the data of a stream, decrypted.
    data*: string
      ## What could be decrypted. The filters of a stream are still to be undone.
    notes*: set[CryptNote]

  Choice = tuple[cipher: CryptMethod, notes: set[CryptNote]]

  Attempt = object ## One reading of /R and /Length to try a password with.
    revision: int
    keyBits: int ## 0 where the revision alone says it.

const
  UsualKeyBits = 128
  OldKeyBits = 40 ## The only length for /V 1.
  Unencrypted: Choice = (cmIdentity, {})

func unsupported(feature: string): ref PdfUnsupportedError =
  result = newException(PdfUnsupportedError, "unsupported PDF encryption: " & feature)
  result.feature = feature

func damaged(what: string): ref PdfSyntaxError =
  newException(PdfSyntaxError, "damaged PDF encryption: " & what)

func isName(value: PdfObject, name: string): bool =
  value.kind == pkName and string(value.nameVal) == name

# The entries of the dictionary.

func wholeNumber(
    encrypt: PdfDict, key: string, notes: var set[CryptNote]
): Option[int64] =
  ## The number of an entry, or none when it is missing or no whole number.
  const Largest = float64(1'i64 shl 53) # Every whole number up to here is exact.
  let value = encrypt.getOrDefault(key)
  result = none(int64)
  if value.kind == pkInt:
    result = some(value.intVal)
  elif value.kind == pkReal:
    if abs(value.realVal) <= Largest and trunc(value.realVal) == value.realVal:
      notes.incl cnNumber
      result = some(int64(value.realVal))

func checkHandler(encrypt: PdfDict) =
  ## Refuses files that are not protected by a password, such as those for certificates.
  let handler = encrypt.getOrDefault("Filter")
  if handler.kind != pkName:
    raise unsupported("no name in /Filter")
  elif not handler.isName("Standard"):
    raise unsupported("/Filter /" & string(handler.nameVal))

func versionOf(encrypt: PdfDict, notes: var set[CryptNote]): int =
  let written = encrypt.wholeNumber("V", notes)
  if written.isNone:
    raise unsupported("no number in /V")
  elif written.get notin [1'i64, 2, 4, 5]:
    raise unsupported("/V " & $written.get)
  result = int(written.get)

func revisionsOf(encrypt: PdfDict, version: int, notes: var set[CryptNote]): seq[int] =
  ## The revisions to try: /R, and the usual ones when /R is missing or belongs to another /V.
  let (usual, known) =
    case version
    of 1:
      (@[2], {2, 3})
    of 2:
      (@[3], {3})
    of 4:
      (@[4], {4})
    else:
      (@[6, 5], {5, 6})
  let written = encrypt.wholeNumber("R", notes)
  if written.isNone:
    notes.incl cnRevision
    result = usual
  elif written.get notin 2'i64 .. 6'i64:
    raise unsupported("/R " & $written.get)
  elif int(written.get) in known:
    result = @[int(written.get)]
  else:
    notes.incl cnRevision
    result = @[int(written.get)] & usual

func attemptsOf(
    version: int, revisions: openArray[int], length: Option[int64]
): seq[Attempt] =
  ## What to try a password with, in this order. More than one reading is safe: /U tells which
  ## is right.
  let possible =
    length.isSome and length.get in 40'i64 .. 128'i64 and length.get mod 8 == 0
  var sizes: seq[int] = @[]
  case version
  of 1:
    sizes.add OldKeyBits
    if possible:
      sizes.add int(length.get)
  of 2:
    if possible:
      sizes.add int(length.get)
    else:
      sizes.add [UsualKeyBits, OldKeyBits]
  else:
    sizes.add UsualKeyBits
    if possible and length.get != UsualKeyBits:
      sizes.add int(length.get)
  result = @[]
  for revision in revisions:
    if revision in 3 .. 4:
      for size in sizes:
        result.add Attempt(revision: revision, keyBits: size)
    else:
      result.add Attempt(revision: revision)

func passwordEntry(encrypt: PdfDict, key: string): string =
  ## /O or /U. A missing one is empty, which the password check judges like a short one.
  let value = encrypt.getOrDefault(key)
  case value.kind
  of pkString:
    result = value.strVal
  of pkNull:
    result = ""
  else:
    raise damaged("/" & key & " is not a string")

func stringEntry(encrypt: PdfDict, key: string): string =
  ## An entry the file may open without. Empty when it is missing or no string.
  let value = encrypt.getOrDefault(key)
  if value.kind == pkString:
    result = value.strVal
  else:
    result = ""

func permissionBits(encrypt: PdfDict, revision: int, notes: var set[CryptNote]): int32 =
  ## /P, whose bits go into the key up to revision 4: there it cannot be done without.
  let written = encrypt.wholeNumber("P", notes)
  if written.isSome and written.get in int64(low(int32)) .. int64(high(uint32)):
    if written.get > int64(high(int32)):
      notes.incl cnNumber
    result = cast[int32](uint32(written.get and 0xffff_ffff))
  elif revision <= 4:
    raise damaged("/P is not a number of 32 bits")
  else:
    notes.incl cnPermissions
    result = 0

func metadataFlag(encrypt: PdfDict, version: int, notes: var set[CryptNote]): bool =
  ## /EncryptMetadata, which means nothing below /V 4.
  result = true
  if version >= 4:
    let value = encrypt.getOrDefault("EncryptMetadata")
    if value.kind == pkBool:
      result = value.boolVal
    elif value.kind != pkNull:
      notes.incl cnMetadata

func filtersOf(encrypt: PdfDict): Table[string, string] =
  ## The name in /CFM of each crypt filter, "" for one without a name there and for /None.
  result = initTable[string, string]()
  let filters = encrypt.getOrDefault("CF")
  if filters.kind == pkDict:
    for name, filter in filters.dictVal.pairs:
      var written = ""
      if filter.kind == pkDict:
        let cfm = filter.dictVal.getOrDefault("CFM")
        if cfm.kind == pkName and not cfm.isName("None"):
          written = string(cfm.nameVal)
      result[name] = written

# Which method goes with which data.

func usualMethod(c: FileCipher): CryptMethod =
  ## The method that fits the key of the file. From revision 5 on it has 256 bits, whatever /V.
  if c.revision >= 5:
    cmAesV3
  elif c.version < 4:
    cmRc4
  else:
    cmAesV2

func methodNamed(c: FileCipher, cfm: string): Choice =
  ## The method of a crypt filter with this /CFM. Raises `PdfUnsupportedError` for an unknown
  ## one, and for RC4 where the key is made for AES-256.
  let usual = c.usualMethod
  case cfm
  of "":
    result = (usual, {cnFilter})
  of "AESV2", "AESV3":
    result = (usual, {})
    if (cfm == "AESV3") != (usual == cmAesV3):
      result.notes.incl cnMethod
  of "V2":
    if usual == cmAesV3:
      raise unsupported("/CFM /V2 with /V " & $c.version & " and /R " & $c.revision)
    result = (cmRc4, {})
  else:
    raise unsupported("/CFM /" & cfm)

func choose(c: FileCipher, filter: PdfObject, missing: Choice): Choice =
  ## The method of the crypt filter that `filter` names, or `missing` when it is null.
  if filter.kind == pkNull:
    result = missing
  elif filter.isName("Identity"):
    result = Unencrypted
  elif c.version >= 4 and filter.kind == pkName and string(filter.nameVal) in c.filters:
    result = c.methodNamed(c.filters.getOrDefault(string(filter.nameVal)))
  else:
    result = (c.usualMethod, {cnFilter})

func chooseDefaults(c: FileCipher, encrypt: PdfDict): tuple[strings, streams: Choice] =
  ## The methods of /StrF and /StmF, which mean nothing below /V 4.
  if c.version < 4:
    result = ((c.usualMethod, {}), (c.usualMethod, {}))
  else:
    let missing: Choice = (cmIdentity, {cnNoFilter})
    result.strings = c.choose(encrypt.getOrDefault("StrF"), missing)
    result.streams = c.choose(encrypt.getOrDefault("StmF"), missing)

func cryptIndex(filter: PdfObject): int =
  ## Where /Crypt stands in the /Filter of a stream, or -1.
  result = -1
  if filter.isName("Crypt"):
    result = 0
  elif filter.kind == pkArray:
    for i, item in filter.arrayVal:
      if item.isName("Crypt"):
        return i

func chooseOwn(c: FileCipher, stream: PdfDict): Option[Choice] =
  ## The method that the stream's own /Crypt filter names, or none without such a filter.
  let index = cryptIndex(stream.getOrDefault("Filter"))
  result = none(Choice)
  if index >= 0:
    var parms =
      stream.getOrDefault(if "DecodeParms" in stream: "DecodeParms" else: "DP")
    if parms.kind == pkArray:
      parms =
        if index < parms.arrayVal.len:
          parms.arrayVal[index]
        else:
          toPdf()
    case parms.kind
    of pkNull:
      result = some(Unencrypted)
    of pkDict:
      result = some(c.choose(parms.dictVal.getOrDefault("Name"), Unencrypted))
    else:
      result = some((c.usualMethod, {cnFilter}))

func chooseFor(c: FileCipher, stream: PdfDict): Choice =
  let kind = stream.getOrDefault("Type")
  if kind.isName("XRef"):
    result = Unencrypted
  else:
    let own = c.chooseOwn(stream)
    let isClear = kind.isName("Metadata") and not c.encryptMetadata
    # The usual method, in place of a filter that is not usable, would garble clear metadata.
    if own.isSome and not (isClear and cnFilter in own.get.notes):
      result = own.get
    elif isClear:
      result = Unencrypted
    elif kind.isName("EmbeddedFile"):
      result = c.choose(c.attachments, (c.streams, {}))
    else:
      result = (c.streams, {})

# Opening the file.

proc unlock(
    c: var FileCipher,
    params: EncryptParams,
    attempts: openArray[Attempt],
    password: string,
): Attempt =
  ## Finds the key with `password` or the empty one, and tells which attempt did it.
  var passwords = @[password]
  if password.len > 0:
    passwords.add ""
  var tried = false # An attempt with entries long enough to tell that no password fits.
  var reason = ""
  for i, candidate in passwords:
    for attempt in attempts:
      var reading = params
      reading.r = attempt.revision
      reading.keyBits = attempt.keyBits
      try:
        let key = fileKey(reading, candidate)
        if key.isSome:
          c.key = key.get
          c.usedEmpty = i > 0
          return attempt
        tried = true
      except PdfError as error: # An entry is too short; the rest was checked before.
        reason = error.msg
  if tried:
    raise newException(
      PdfPasswordError,
      if password.len > 0:
        "the password does not open the PDF file"
      else:
        "the PDF file needs a password",
    )
  else:
    raise newException(PdfSyntaxError, reason)

func keyNotes(
    c: FileCipher, params: EncryptParams, used: Attempt, length: Option[int64]
): set[CryptNote] =
  ## What the attempt that opened the file says about the entries behind it.
  const
    EntryLen = 48
    WrappedKeyLen = 32
  result = {}
  if used.keyBits > 0:
    let expected =
      if c.version == 1:
        some(int64(OldKeyBits))
      elif c.version < 4:
        length
      else:
        some(int64(UsualKeyBits))
    if expected != some(int64(used.keyBits)):
      result.incl cnKeyLength
  if used.revision >= 5:
    if not c.key.permsAgree:
      result.incl cnPerms
    if params.o.len < EntryLen or min(params.oe.len, params.ue.len) < WrappedKeyLen:
      result.incl cnShortEntry

proc initFileCipher*(encrypt: PdfDict, id0, password: string): FileCipher =
  ## Opens the file with this /Encrypt dictionary. `id0` is the first string of /ID in the
  ## trailer, empty without one. The empty password is tried after `password`, which `fileKey`
  ## says how to spell. Strings and streams use the method the revision that opened the file
  ## allows.
  ##
  ## Raises `PdfPasswordError` when neither password fits, `PdfUnsupportedError` for another
  ## /Filter than /Standard, for an unknown /V or /R and for an unknown method of all strings or
  ## all streams, and `PdfSyntaxError` when an entry is too damaged to try a password.
  encrypt.checkHandler()
  var notes: set[CryptNote] = {}
  let version = encrypt.versionOf(notes)
  let revisions = encrypt.revisionsOf(version, notes)
  let length = encrypt.wholeNumber("Length", notes)
  result = FileCipher(
    version: version,
    revision: min(revisions),
    encryptMetadata: encrypt.metadataFlag(version, notes),
    filters: encrypt.filtersOf,
  )
  if version >= 4:
    result.attachments = encrypt.getOrDefault("EFF")
  # Refuses a method that no revision to try allows, before anybody is asked for a password.
  # The lowest revision refuses least: only a key of 256 bits, from revision 5 on, rules /V2 out.
  discard result.chooseDefaults(encrypt)

  let params = EncryptParams(
    v: 2, # With this one `keyBits` counts, which each attempt sets.
    p: encrypt.permissionBits(revisions[0], notes),
    o: encrypt.passwordEntry("O"),
    u: encrypt.passwordEntry("U"),
    oe: encrypt.stringEntry("OE"),
    ue: encrypt.stringEntry("UE"),
    perms: encrypt.stringEntry("Perms"),
    id0: id0,
    encryptMetadata: result.encryptMetadata,
  )
  let used = result.unlock(params, attemptsOf(version, revisions, length), password)
  result.revision = used.revision
  result.permissions = params.permissions
  let (strings, streams) = result.chooseDefaults(encrypt)
  result.strings = strings.cipher
  result.streams = streams.cipher
  result.notes =
    notes + strings.notes + streams.notes + result.keyNotes(params, used, length)

# Strings and streams.

proc decrypted(
    c: FileCipher, id: PdfRef, choice: Choice, data: sink string
): ClearData =
  result = ClearData(notes: choice.notes)
  if choice.cipher == cmIdentity:
    result.data = data
  else:
    var output = decryptChecked(
      c.key, choice.cipher, id.num, id.gen, data.toOpenArrayByte(0, data.high)
    )
    result.data = move(output.data)
    case output.status
    of dsWhole:
      discard
    of dsCut:
      result.notes.incl cnDataCut
    of dsDamaged:
      result.notes.incl cnDataDamaged

proc decryptString*(c: FileCipher, id: PdfRef, data: sink string): ClearData =
  ## The clear bytes of a string in object `id`. Raises `PdfUnsupportedError` when the key of
  ## the file is too short for the method.
  result = c.decrypted(id, (c.strings, {}), data)

proc decryptStream*(
    c: FileCipher, id: PdfRef, dict: PdfDict, data: sink string
): ClearData =
  ## The clear bytes of the data of stream `id`, whose dictionary is `dict`. These come as they
  ## are: a cross-reference stream, a stream whose own /Crypt filter names Identity or nothing,
  ## and one of /Type /Metadata when `encryptMetadata` is false. The stream's own /Crypt filter
  ## counts wherever it stands in /Filter, and before all but the first of these; one that is
  ## not usable (`cnFilter`) does not count for such metadata. Data that is not encrypted is
  ## moved, not copied.
  ##
  ## Raises `PdfUnsupportedError` when the crypt filter that `dict` or /EFF names has an unknown
  ## method, or when the key of the file is too short for the method.
  result = c.decrypted(id, c.chooseFor(dict), data)
