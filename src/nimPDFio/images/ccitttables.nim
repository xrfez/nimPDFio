## The code words of ITU-T T.4 and T.6 fax coding, and the tables that find the code at the
## head of a run of bits. The words are written from memory of the two standards.

import std/bitops

const
  RunBits* = 13 ## Bits of the longest code of a run.
  ModeBits* = 7 ## Bits of the longest code of a mode.

  WhiteEnds* = [
    "00110101", "000111", "0111", "1000", "1011", "1100", "1110", "1111", "10011",
    "10100", "00111", "01000", "001000", "000011", "110100", "110101", "101010",
    "101011", "0100111", "0001100", "0001000", "0010111", "0000011", "0000100",
    "0101000", "0101011", "0010011", "0100100", "0011000", "00000010", "00000011",
    "00011010", "00011011", "00010010", "00010011", "00010100", "00010101", "00010110",
    "00010111", "00101000", "00101001", "00101010", "00101011", "00101100", "00101101",
    "00000100", "00000101", "00001010", "00001011", "01010010", "01010011", "01010100",
    "01010101", "00100100", "00100101", "01011000", "01011001", "01011010", "01011011",
    "01001010", "01001011", "00110010", "00110011", "00110100",
  ] ## White runs of 0 to 63 pixels: the code that ends the run.
  BlackEnds* = [
    "0000110111", "010", "11", "10", "011", "0011", "0010", "00011", "000101", "000100",
    "0000100", "0000101", "0000111", "00000100", "00000111", "000011000", "0000010111",
    "0000011000", "0000001000", "00001100111", "00001101000", "00001101100",
    "00000110111", "00000101000", "00000010111", "00000011000", "000011001010",
    "000011001011", "000011001100", "000011001101", "000001101000", "000001101001",
    "000001101010", "000001101011", "000011010010", "000011010011", "000011010100",
    "000011010101", "000011010110", "000011010111", "000001101100", "000001101101",
    "000011011010", "000011011011", "000001010100", "000001010101", "000001010110",
    "000001010111", "000001100100", "000001100101", "000001010010", "000001010011",
    "000000100100", "000000110111", "000000111000", "000000100111", "000000101000",
    "000001011000", "000001011001", "000000101011", "000000101100", "000001011010",
    "000001100110", "000001100111",
  ] ## Black runs of 0 to 63 pixels: the code that ends the run.
  WhiteParts* = [
    "11011", "10010", "010111", "0110111", "00110110", "00110111", "01100100",
    "01100101", "01101000", "01100111", "011001100", "011001101", "011010010",
    "011010011", "011010100", "011010101", "011010110", "011010111", "011011000",
    "011011001", "011011010", "011011011", "010011000", "010011001", "010011010",
    "011000", "010011011",
  ] ## White runs of 64 to 1728 pixels. Another code follows for the rest.
  BlackParts* = [
    "0000001111", "000011001000", "000011001001", "000001011011", "000000110011",
    "000000110100", "000000110101", "0000001101100", "0000001101101", "0000001001010",
    "0000001001011", "0000001001100", "0000001001101", "0000001110010", "0000001110011",
    "0000001110100", "0000001110101", "0000001110110", "0000001110111", "0000001010010",
    "0000001010011", "0000001010100", "0000001010101", "0000001011010", "0000001011011",
    "0000001100100", "0000001100101",
  ] ## Black runs of 64 to 1728 pixels. Another code follows for the rest.
  LongParts* = [
    "00000001000", "00000001100", "00000001101", "000000010010", "000000010011",
    "000000010100", "000000010101", "000000010110", "000000010111", "000000011100",
    "000000011101", "000000011110", "000000011111",
  ] ## Runs of 1792 to 2560 pixels, in either colour. Another code follows.

type
  RunCode* = object
    ## A code for a run of one colour, found from the next `RunBits` bits.
    bits*: int8 ## Length of the code; 0 when the bits begin no code.
    run*: int16 ## Pixels. From 64 on, another code follows for the rest of the run.

  Mode* = enum ## How a row coded against the row above goes on.
    mNone ## no code, or one of an extension such as uncompressed mode
    mPass ## the colour goes on past the next two changes above
    mHorizontal ## the lengths of two runs follow
    mVertical ## the colour changes near a change above

  ModeCode* = object ## A code for how a row coded against the row above goes on.
    mode*: Mode ## Which way, or `mNone` when the bits begin no such code.
    bits*: int8 ## Length of the code; 0 for `mNone`.
    shift*: int8 ## Of `mVertical`: pixels right of the change above, -3 to 3.

const ModeCodes* = {
  "0001": ModeCode(mode: mPass),
  "001": ModeCode(mode: mHorizontal),
  "1": ModeCode(mode: mVertical),
  "011": ModeCode(mode: mVertical, shift: 1),
  "000011": ModeCode(mode: mVertical, shift: 2),
  "0000011": ModeCode(mode: mVertical, shift: 3),
  "010": ModeCode(mode: mVertical, shift: -1),
  "000010": ModeCode(mode: mVertical, shift: -2),
  "0000010": ModeCode(mode: mVertical, shift: -3),
} ## How a row coded against the row above goes on, by its code word.

func enter[N, T](table: var array[N, T], word: string, code: T) =
  ## Gives every entry whose index begins with the bits of `word` the code.
  let free = fastLog2(table.len) - word.len
  var first = 0
  for bit in word:
    first = first * 2 + ord(bit == '1')
  for i in first shl free ..< (first + 1) shl free:
    doAssert table[i].bits == 0, "two codes begin alike: " & word
    table[i] = code
    table[i].bits = int8(word.len)

func runTable(ends, parts: openArray[string]): array[1 shl RunBits, RunCode] =
  result = default(array[1 shl RunBits, RunCode])
  for i, word in ends:
    result.enter(word, RunCode(run: int16(i)))
  for i, word in parts:
    result.enter(word, RunCode(run: int16(64 * (i + 1))))
  for i, word in LongParts:
    result.enter(word, RunCode(run: int16(1792 + 64 * i)))

func modeTable(): array[1 shl ModeBits, ModeCode] =
  result = default(array[1 shl ModeBits, ModeCode])
  for (word, code) in ModeCodes:
    result.enter(word, code)

const
  WhiteCodes* = runTable(WhiteEnds, WhiteParts) ## By the next `RunBits` bits.
  BlackCodes* = runTable(BlackEnds, BlackParts) ## By the next `RunBits` bits.
  Modes* = modeTable() ## By the next `ModeBits` bits.
