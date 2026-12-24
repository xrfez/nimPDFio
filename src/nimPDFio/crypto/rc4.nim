## The RC4 stream cipher. It is weak: old PDF files need it, nothing new should use it.

func rc4*(key, data: openArray[byte]): string =
  ## Encrypts `data`, or decrypts it: both are the same. The key has 1 to 256 bytes.
  assert key.len in 1 .. 256
  var state {.noinit.}: array[256, uint8]
  for i in 0 .. 255:
    state[i] = uint8(i)
  var j = 0'u8
  for i in 0 .. 255:
    j = j + state[i] + key[i mod key.len]
    swap(state[i], state[j])
  result = newString(data.len)
  var i = 0'u8
  j = 0
  for at, b in data:
    i = i + 1
    let a = state[i]
    j = j + a
    let c = state[j]
    state[i] = c
    state[j] = a
    result[at] = char(b xor state[a + c])
