## Tells where a value stands in the bytes of an open file.

import std/[options, strutils]
import ../[lexer, limits, objects, parser, reader, streamdata, xref]

type Part = object ## A value as it stands in the file.
  place: Slice[int]
  value: PdfObject ## As stored, so the strings of a protected file are encrypted.

proc readPart(data: string, pos: var int, limits: PdfLimits): Part =
  ## Reads the value at or after `pos` and leaves `pos` behind it.
  let start = afterTrivia(data, pos, data.len)
  let value = parseObject(data.bytes, pos, limits)
  result = Part(place: start ..< pos, value: value)

proc objectPart(r: var PdfReader, at: PdfRef): Option[Part] =
  ## The value of the object `at`, or of the one it leads to when it is a reference.
  # `lookUp` has a wrong entry corrected first, so that the entry leads to what `load` reads.
  let found = r.lookUp(toPdf(at))
  let entry = r.entryOf(found.id)
  result = none(Part)
  # A null can stand for an object that is absent or damaged, and the parser reads only
  # the dictionary of a stream.
  if entry.isPlaced and found.value.kind notin {pkNull, pkStream}:
    let base = max(0, headerPosition(r.bytes))
    var pos = filePosition(r.bytes, base, entry.offset)
    discard readObjectHeader(r.bytes, pos, r.limits)
    result = some(readPart(r.bytes, pos, r.limits))

func arrayIndex(step: string): int =
  ## The number that `step` spells in decimal digits, or -1.
  const MaxDigits = 9 # Always fits, and no array is that long.
  result = -1
  if step.len in 1 .. MaxDigits and step.allCharsInSet(Digits):
    result = parseInt(step)

proc findPart(
    data: string, whole: Part, step: string, limits: PdfLimits, stop: PdfStop
): Option[Part] =
  ## The part of an array or a dictionary that `step` names, itself not followed when it is
  ## a reference. `whole` was parsed, so what is read here again is sound.
  result = none(Part)
  var pos = whole.place.a
  case whole.value.kind
  of pkArray:
    let index = arrayIndex(step)
    if index in 0 ..< whole.value.arrayVal.len:
      pos += "[".len
      for i in 0 .. index:
        result = some(readPart(data, pos, limits))
        checkStop(stop, i)
  of pkDict:
    pos += "<<".len
    var count = 0
    var key = nextToken(data.bytes, pos, limits)
    while key.kind != tkDictEnd:
      let part = readPart(data, pos, limits)
      if key.text == step:
        # Not the end of the search: a repeated key counts with its last value.
        result = some(part)
      checkStop(stop, count)
      inc count
      key = nextToken(data.bytes, pos, limits)
  else:
    discard

proc valuePlace*(
    r: var PdfReader, at: PdfRef, path: openArray[string], stop: PdfStop = nil
): Option[Slice[int]] =
  ## Returns where a value stands in `bytes`: exactly its own, so a string with its `<` and
  ## `>` or its brackets, and no blank or comment around it. `parseObject` reads from there
  ## the value that `load` gives, but in a protected file still encrypted.
  ##
  ## `path` leads from the object `at` to the value. Each step is a key without its slash,
  ## or in an array an index from 0 in decimal digits: `["Kids", "0", "V", "Contents"]`.
  ## Without a step it is the value of the object itself. References are followed on the way
  ## and at its end, so a `/Contents 8 0 R` gives the place of the string in object 8. As in
  ## `load`, a repeated key counts with its last value, and an object that an update
  ## replaced with its newest.
  ##
  ## Returns none when `path` leads to nothing, and when the way passes an object without a
  ## place of its own that the parser reads whole: one in an object stream, a stream, or
  ## one that is null, free, absent or damaged. A file whose table was corrected by a scan
  ## gives the place of the object that `load` returns. That this is the object meant is
  ## then no more certain than for `load`; `fileEnd.rebuilt` tells of it.
  ##
  ## Adds the notes and raises the errors of `lookUp`. Raises `PdfStoppedError` when `stop`,
  ## asked between the entries of a dictionary or array, returns true. Reading one object
  ## is not broken off.
  var part = r.objectPart(at)
  for step in path:
    if part.isSome:
      part = findPart(r.bytes, part.get, step, r.limits, stop)
      if part.isSome:
        if part.get.value.kind == pkRef:
          part = r.objectPart(part.get.value.refVal)
  result =
    if part.isSome:
      some(part.get.place)
    else:
      none(Slice[int])
