## Gives an image of a file as pixels, or as the bytes of a picture file.

import std/[options, sequtils, strutils]
import ./[filters, limits, objects, reader]
import ./draw/[imagesamples, readimage, resources, spaces]
import ./images/[dct, pixels]
import ./paint/color
from ./draw/list import DrawImage
from ./imagelist import PdfImage
from ./read/unpack import FilterKind, imageFilterOf

type
  ImageFileKind* = enum ## `$` gives the usual ending of such a file's name.
    ikJpeg = "jpg"
    ikPng = "png"
    ikJp2 = "jp2" ## JPEG 2000 in its file format.
    ikJ2k = "j2k" ## JPEG 2000 as a bare codestream, without that format around it.

  ImageFile* = object ## An image as the bytes of a picture file.
    kind*: ImageFileKind
    bytes*: string
    faults*: set[ImageFault]
      ## What was worked around for a PNG. Empty for a JPEG. For JPEG 2000 `ifMask` when
      ## the image has a mask outside its data, which `bytes` lack.

func fitted(mask: Plane, width, height, rows: int): string =
  ## A mask of any size as the alpha of an image: for each pixel the cell under its centre.
  ## Opaque where the mask has no cells, and everywhere without a mask. The image has data
  ## for `rows` rows, and those below are seen through.
  func cell(pixel, count, fullSize: int): int =
    ((2 * pixel + 1) * fullSize div (2 * count)) shr mask.halvings

  let columns = mapIt(0 ..< width, cell(it, width, mask.fullWidth))
  result = newString(width * height)
  for y in 0 ..< rows:
    let row = cell(y, height, mask.fullHeight)
    for x, column in columns:
      result[y * width + x] =
        if row < mask.height:
          char(mask.bytes[row * mask.width + column])
        else:
          '\xFF'

func padded(bytes: openArray[byte], size: int): string =
  ## The bytes, with zeros behind them up to `size`.
  result = newString(size)
  if bytes.len > 0:
    copyMem(addr result[0], addr bytes[0], bytes.len)

func toPixels(read: ReducedImage, limits: PdfLimits): Pixels =
  ## `read` is an image that was not halved.
  let
    isStencil = read.colour.channels == 0
    channels = max(1, read.colour.channels)
    (width, height) =
      if isStencil:
        (read.alpha.fullWidth, read.alpha.fullHeight)
      else:
        (read.colour.fullWidth, read.colour.fullHeight)
  # `readImage` only took memory for the rows that have data. The height is a claim.
  if height > limits.maxDecodedStreamBytes div (width * channels):
    raise limitError("maxDecodedStreamBytes")
  result = Pixels(
    width: width,
    height: height,
    channels: channels,
    pixels: read.colour.bytes.padded(width * height * channels),
    faults: read.faults,
  )
  if read.alpha.height > 0 or read.rows < height:
    result.alpha = read.alpha.fitted(width, height, read.rows)

proc imageDict(res: Resources, r: var PdfReader, id: PdfRef): PdfDict =
  ## The dictionary of an image. Raises `PdfSyntaxError` for an object that is none.
  result = res.dictionary(r, id)
  let subtype = res.follow(r, result.getOrDefault("Subtype"))
  if subtype.kind != pkName or string(subtype.nameVal) != "Image":
    raise imageError("object " & $id.num & " is no image")

proc isStencil(res: Resources, r: var PdfReader, dict: PdfDict): bool =
  let entry = res.follow(r, dict.getOrDefault("ImageMask"))
  entry.kind == pkBool and entry.boolVal

proc pixels*(r: var PdfReader, image: PdfImage): Pixels =
  ## Reads an image whole, with 8 bits a channel: 16 bits are rounded. Gray stays
  ## gray, and every other colour becomes red, green and blue as the page shows it, but
  ## for a colour profile, which is not applied. `alpha` holds the soft mask or the colour
  ## key; a mask of another size is fitted to the image. A stencil gives black pixels, and
  ## as `alpha` where the page would paint. Rows that the file has no data for are seen
  ## through. `faults` tells of those and of all else that was worked around, such as a
  ## mask that is not used. `missing` stays 0.
  ##
  ## Unpacks the image each time and keeps nothing. For 5000 by 4000 pixels in RGB, 60 MB
  ## of `pixels`, a call was measured to take 170 MB at most while it ran; a mask or a
  ## predictor adds to that. Let go of each picture before the next: all those of a file
  ## seldom fit into memory.
  ##
  ## Only `id` of `image` is used, and everything else is read from the file, so `image`
  ## must come from the same reader. Another file has another object by that number: its
  ## image is given, if it is one. `maxImageBytes` holds for each call by itself.
  ##
  ## Every error is a `PdfError` and leaves the reader usable: `PdfUnsupportedError` for
  ## data that is not decoded, whose `feature` names it, `JPXDecode` for JPEG 2000 and
  ## `CCITTFaxDecode` for a stencil of fax data; `PdfSyntaxError` for an object that is no
  ## image, a size below 1, no colour space and no whole row of data; `PdfLimitError` when
  ## the image passes `maxImageBytes`, or its samples or `pixels` pass
  ## `maxDecodedStreamBytes`.
  let
    res = initResources(PdfDict())
    dict = res.imageDict(r, image.id)
    source = DrawImage(
      id: image.id,
      width: int32(res.follow(r, dict.getOrDefault("Width")).whole.get(0)),
      height: int32(res.follow(r, dict.getOrDefault("Height")).whole.get(0)),
      isStencil: res.isStencil(r, dict),
    )
  var count = ImageCount()
  result = r.readImage(source, 0, count).toPixels(r.limits)

proc isPlain(res: Resources, r: var PdfReader, decode: PdfObject, count: int): bool =
  ## Whether `/Decode` leaves the samples of `count` components as they are.
  let entry = res.follow(r, decode)
  result =
    entry.kind == pkNull or (entry.kind == pkArray and entry.arrayVal.len >= 2 * count)
  if result and entry.kind == pkArray:
    for i in 0 ..< 2 * count:
      let number = res.follow(r, entry.arrayVal[i]).number
      result = result and number == some(float64(i mod 2))

proc ownJpeg(res: var Resources, r: var PdfReader, id: PdfRef, dict: PdfDict): string =
  ## The JPEG data of an image, when a viewer shows it alone as the page shows the image.
  ## Empty otherwise.
  result = ""
  let
    spec = dict.getOrDefault("ColorSpace")
    isWhole =
      dict.getOrDefault("SMask").kind == pkNull and
      dict.getOrDefault("Mask").kind == pkNull and not res.isStencil(r, dict)
  if isWhole and res.follow(r, spec).kind != pkNull:
    let
      space = res.readSpace(r, spec).value
      count = space.componentCount
    # A viewer does not know the white point and gamma of a calibrated space.
    if space.kind in {csGray, csRgb} and
        res.isPlain(r, dict.getOrDefault("Decode"), count):
      let
        stream = r.decodedForImage(id)
        info = jpegInfo(stream.data)
        transform = res.follow(r, stream.imageParms.getOrDefault("ColorTransform"))
        # Writers often state the transform that the data has anyway, as `addJpeg` does.
        isOwn = transform.kind == pkNull or transform.whole == some(info.colorTransform)
      if info.components == count and isOwn:
        result = stream.data.padded(stream.data.len)

proc jpeg2000(r: var PdfReader, id: PdfRef, dict: PdfDict): ImageFile =
  const
    FileStart = "\x00\x00\x00\x0CjP  \r\n\x87\n" ## The first box of the file format.
    CodestreamStart = "\xFF\x4F\xFF\x51"
  let data = r.decodedForImage(id).data
  result = ImageFile(kind: ikJp2, bytes: data.padded(data.len))
  if result.bytes.startsWith(CodestreamStart):
    result.kind = ikJ2k
  elif not result.bytes.startsWith(FileStart):
    raise imageError("JPXDecode data that is no JPEG 2000")
  if dict.getOrDefault("SMask").kind != pkNull or
      dict.getOrDefault("Mask").kind != pkNull:
    result.faults.incl ifMask

proc imageFile*(
    r: var PdfReader, image: PdfImage, level: range[0 .. 9] = 6
): ImageFile =
  ## Gives an image as a file to save, with `$kind` as the ending of its name.
  ##
  ## JPEG data comes as it stands in the file, `ikJpeg`, when a viewer then shows what the
  ## page shows: gray or RGB, in a colour space of as many components that is a device
  ## space or a colour profile, and with no mask, no colour key, no `/Decode` that changes
  ## anything and no `/ColorTransform` other than that of the data. The profile stays
  ## behind. In a calibrated space, `CalGray` or `CalRGB`, the image becomes a PNG file. A
  ## viewer may turn the picture as its Exif data says, which a page does not. Only the
  ## headers are read: data that is cut or damaged behind them is given as it is, with no
  ## word in `faults`.
  ##
  ## JPEG 2000 data comes as it stands too, `ikJp2` or `ikJ2k`, since it is not decoded
  ## here. Only its first bytes are checked. The size, colour space, `/Decode` and mask
  ## that the PDF gives beside it are left out.
  ##
  ## Any other image becomes a PNG file, `ikPng`, of what `pixels` gives, packed at
  ## `level`, from 0, stored, to 9. That takes longer than reading the pixels, and
  ## holds them beside the file. A program that packs on other threads calls `pixels` here
  ## and `toPng` there.
  ##
  ## Takes `image` and raises as `pixels` does. Data that comes as it stands is not
  ## unpacked, so `maxDecodedStreamBytes` alone bounds it. `PdfSyntaxError` for JPEG 2000
  ## data that does not start as such.
  var res = initResources(PdfDict())
  let
    dict = res.imageDict(r, image.id)
    filter = r.imageFilterOf(dict)
  if filter == some(fkJpx):
    result = r.jpeg2000(image.id, dict)
  else:
    result = ImageFile(kind: ikJpeg)
    if filter == some(fkDct):
      result.bytes = res.ownJpeg(r, image.id, dict)
    if result.bytes.len == 0:
      let read = r.pixels(image)
      result = ImageFile(kind: ikPng, bytes: read.toPng(level), faults: read.faults)
