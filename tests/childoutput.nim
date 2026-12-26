import std/streams

proc readToEnd*(stream: Stream): string =
  ## Read a child pipe through EOF. Windows pipes can return a short read while still open.
  var buffer = newString(4096)
  while true:
    let count = stream.readDataStr(buffer, 0 ..< buffer.len)
    if count == 0:
      break
    result.add buffer[0 ..< count]
