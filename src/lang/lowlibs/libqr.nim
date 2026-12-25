# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[json, strutils, math]
import pkg/openparser/qr
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess


type
  QrBindError* = object of ValueError

proc familyName(f: QrFamily): string =
  ## Human-readable name for a QR symbology family.
  case f
  of famModel1: "model1"
  of famModel2: "model2"
  of famMicro: "micro"
  of famRmqr: "rmqr"

#
# Option reading
#
# Most entry points take an options object rather than a long positional
# list, so scripts can pass only what they care about. Anything absent falls
# back to openparser's default.
#

proc optArg(rt: Runtime, args: StackView, argc: int, i: int): JsonNode =
  ## Read an optional `options` argument. An omitted one arrives as a
  ## non-object, so treat anything that is not an object as no options.
  if i >= 0 and i < argc and isObjectVal(args[i]):
    return valueToJson(rt, args[i])
  newJObject()

proc optStr(o: JsonNode, key: string, default: string): string =
  if o != nil and o.kind == JObject and o.hasKey(key) and
     o[key].kind == JString:
    return o[key].getStr()
  default

proc optInt(o: JsonNode, key: string, default: int): int =
  if o != nil and o.kind == JObject and o.hasKey(key):
    case o[key].kind
    of JInt: return o[key].getInt()
    of JFloat: return o[key].getFloat.int
    else: discard
  default

proc optBool(o: JsonNode, key: string, default: bool): bool =
  if o != nil and o.kind == JObject and o.hasKey(key) and
     o[key].kind == JBool:
    return o[key].getBool()
  default

proc parseEc(raw: string, default: QrEcLevel): QrEcLevel =
  ## Parse an error correction level, accepting a letter or a word.
  case raw.toLowerAscii
  of "": default
  of "l", "low": ecLow
  of "m", "medium": ecMedium
  of "q", "quartile": ecQuartile
  of "h", "high": ecHigh
  else: raise newException(QrBindError, "unknown error correction level: " & raw)

proc optEc(o: JsonNode, default: QrEcLevel): QrEcLevel =
  ## Read an error correction level out of an options object.
  parseEc(optStr(o, "ec", ""), default)

proc optOptions(o: JsonNode): QrEncodeOptions =
  ## Build a `QrEncodeOptions` from a dfkup options object.
  result = defaultQrEncodeOptions()
  if o == nil or o.kind != JObject: return
  result.ecLevel = optEc(o, result.ecLevel)
  result.minVersion = optInt(o, "minVersion", result.minVersion)
  result.maxVersion = optInt(o, "maxVersion", result.maxVersion)
  result.mask = optInt(o, "mask", result.mask)
  result.eci = optInt(o, "eci", result.eci)
  if o.hasKey("structuredAppend") and o["structuredAppend"].kind == JObject:
    let sa = o["structuredAppend"]
    result.structuredAppend.enabled = optBool(sa, "enabled", false)
    result.structuredAppend.index = optInt(sa, "index", 0)
    result.structuredAppend.total = optInt(sa, "total", 0)
    result.structuredAppend.parity = byte(optInt(sa, "parity", 0))

#
# Matrix conversion
#
# A `QrMatrix` cannot cross into dfkup, so matrices travel as an array of
# row strings, one character per module: "1" is dark, "0" is light.
#

proc matrixToRows(m: QrMatrix): JsonNode =
  result = newJArray()
  for y in 0 ..< m.height:
    var row = newStringOfCap(m.width)
    for x in 0 ..< m.width:
      row.add(if m[x, y]: '1' else: '0')
    result.add(newJString(row))

proc rowsToMatrix(n: JsonNode): QrMatrix =
  ## Rebuild a matrix from its rows. rMQR symbols are rectangular, so the
  ## width comes from the row length and the height from the row count.
  if n == nil or n.kind != JArray or n.len == 0:
    raise newException(QrBindError, "expected a non-empty array of row strings")
  var rows: seq[string]
  for item in n:
    if item.kind != JString:
      raise newException(QrBindError, "matrix rows must be strings")
    let r = item.getStr()
    if r.len == 0:
      raise newException(QrBindError, "matrix rows must not be empty")
    rows.add(r)
  let w = rows[0].len
  for r in rows:
    if r.len != w:
      raise newException(QrBindError, "matrix rows must all be the same width")
    for c in r:
      if c != '0' and c != '1':
        raise newException(QrBindError,
          "matrix rows must contain only '0' and '1', got '" & c & "'")
  result = initQrMatrix(w, rows.len)
  for y, r in rows:
    for x, c in r:
      result[x, y] = c == '1'

proc bytesToHex(b: openArray[byte]): string =
  result = newStringOfCap(b.len * 2)
  for c in b:
    result.add toHex(int(c), 2).toLowerAscii()

proc hexToBytes(s: string): seq[byte] =
  let clean = s.replace("-", "").replace(" ", "")
  if clean.len mod 2 != 0:
    raise newException(QrBindError, "hex string must have an even length")
  for i in 0 ..< clean.len div 2:
    try:
      result.add byte(parseHexInt(clean[i * 2 .. i * 2 + 1]))
    except ValueError:
      raise newException(QrBindError, "not a valid hex string: " & s)

proc hexToBytes16(s: string): array[16, byte] =
  let b = hexToBytes(s)
  if b.len != 16:
    raise newException(QrBindError, "a 16-byte key needs 32 hex characters")
  for i in 0 ..< 16:
    result[i] = b[i]

proc bytesToJson(b: openArray[byte]): JsonNode =
  result = newJArray()
  for c in b:
    result.add(%int(c))

proc jsonToBytes(n: JsonNode, what: string): seq[byte] =
  if n == nil or n.kind != JArray:
    raise newException(QrBindError, what & " must be an array of bytes")
  for item in n:
    case item.kind
    of JInt: result.add byte(item.getInt() and 0xFF)
    of JFloat: result.add byte(item.getFloat.int and 0xFF)
    else: raise newException(QrBindError, what & " must contain only numbers")

#
# Decode results
#

proc decodeResultToJson(r: QrDecodeResult): JsonNode =
  result = newJObject()
  result["ok"] = %r.ok
  if not r.ok: return
  result["text"] = %r.text
  result["family"] = %(familyName(r.family))
  result["version"] = %r.version
  result["ec"] = %($r.ecLevel)
  result["mask"] = %r.mask
  result["eci"] = %r.eci
  result["structuredAppend"] = %*{
    "enabled": r.structuredAppend.enabled,
    "index": r.structuredAppend.index,
    "total": r.structuredAppend.total,
    "parity": int(r.structuredAppend.parity)
  }
  var segs = newJArray()
  for s in r.segments:
    var o = newJObject()
    o["mode"] = %(int(s.mode))
    o["nchars"] = %s.nchars
    o["data"] = %bytesToHex(s.data)
    segs.add(o)
  result["segments"] = segs
  result["rows"] = matrixToRows(r.matrix)

proc sqrcResultToJson(r: SqrcOpenResult): JsonNode =
  result = newJObject()
  result["ok"] = %r.ok
  result["publicText"] = %r.publicText
  result["privateText"] = %r.privateText
  result["scannedText"] = %r.scannedText

#
# Image decoding
#

proc grayImage(w, h: int, pixels: JsonNode): GrayImage =
  ## Build a `GrayImage` from a dfkup array of 0-255 pixel values.
  if w < 1 or h < 1:
    raise newException(QrBindError, "image dimensions must be positive")
  if pixels == nil or pixels.kind != JArray:
    raise newException(QrBindError, "pixels must be an array of 0-255 values")
  if pixels.len != w * h:
    raise newException(QrBindError,
      "expected " & $(w * h) & " pixels for a " & $w & "x" & $h &
      " image, got " & $pixels.len)
  result = initGrayImage(w, h)
  for i in 0 ..< pixels.len:
    let p = pixels[i]
    case p.kind
    of JInt: result.pixels[i] = uint8(clamp(p.getInt(), 0, 255))
    of JFloat: result.pixels[i] = uint8(clamp(p.getFloat.int, 0, 255))
    else: raise newException(QrBindError, "pixels must contain only numbers")

proc readPgm(path: string): GrayImage =
  ## Read a binary (P5) or ASCII (P2) portable graymap. This is the simplest
  ## image format that needs no dependency to decode.
  let raw = readFile(path)
  if raw.len < 2 or raw[0] != 'P' or (raw[1] != '5' and raw[1] != '2'):
    raise newException(QrBindError,
      path & " is not a portable graymap (P2 or P5)")
  let binary = raw[1] == '5'
  var pos = 2

  # header tokens are whitespace separated; in P2 a '#' runs to end of line
  proc nextToken(): string =
    while true:
      while pos < raw.len and raw[pos] in Whitespace: inc pos
      if pos < raw.len and raw[pos] == '#':
        while pos < raw.len and raw[pos] notin {'\n', '\r'}: inc pos
        continue
      break
    let start = pos
    while pos < raw.len and raw[pos] notin Whitespace: inc pos
    raw[start ..< pos]

  let
    w = parseInt(nextToken())
    h = parseInt(nextToken())
    maxVal = parseInt(nextToken())
  if w < 1 or h < 1:
    raise newException(QrBindError, path & " has invalid dimensions")
  if maxVal < 1 or maxVal > 255:
    raise newException(QrBindError, path & " must be 8-bit (maxval 1-255)")
  # exactly one whitespace byte separates the header from binary data
  if binary and pos < raw.len and raw[pos] in Whitespace: inc pos

  result = initGrayImage(w, h)
  if binary:
    if raw.len - pos < w * h:
      raise newException(QrBindError, path & " is truncated")
    for i in 0 ..< w * h:
      result.pixels[i] = uint8(raw[pos + i])
  else:
    for i in 0 ..< w * h:
      result.pixels[i] = uint8(clamp(parseInt(nextToken()), 0, 255))

#
# The module
#

proc initQr*(script: Script, module: Module, p: VmProcess) =


  #
  # Model 2 rendering
  #

  add("qrSvg", @[paramDef("text", ttyString),
      paramDef("scale", ttyInt, initValue(8'i64)),
      paramDef("border", ttyInt, initValue(4'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let m = encodeQr(strVal(args[0]))
      result = initValue(m.toSvg(
        scale = intVal64(args[1]).int, border = intVal64(args[2]).int)))

  add("qrSvg", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      let m = encodeQr(strVal(args[0]), optOptions(o))
      result = initValue(m.toSvg(
        scale = optInt(o, "scale", 8),
        border = optInt(o, "border", 4),
        dark = optStr(o, "dark", "#000000"),
        light = optStr(o, "light", "#ffffff"))))

  add("qrTerminal", @[paramDef("text", ttyString),
      paramDef("border", ttyInt, initValue(2'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let m = encodeQr(strVal(args[0]))
      result = initValue(m.toTerminal(border = intVal64(args[1]).int)))

  add("qrTerminal", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = initValue(encodeQr(strVal(args[0]), optOptions(o))
        .toTerminal(border = optInt(o, "border", 2))))

  #
  # Other families
  #

  add("qrMicroSvg", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      let m = encodeMicro(strVal(args[0]),
        ec = optEc(o, ecLow),
        version = MicroVersion(optInt(o, "version", int(mvAuto))),
        mask = optInt(o, "mask", -1))
      result = initValue(m.toSvg(
        scale = optInt(o, "scale", 8), border = optInt(o, "border", 4))))

  add("qrMicroTerminal", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = initValue(encodeMicro(strVal(args[0]),
        ec = optEc(o, ecLow),
        version = MicroVersion(optInt(o, "version", int(mvAuto))),
        mask = optInt(o, "mask", -1))
        .toTerminal(border = optInt(o, "border", 2))))

  add("qrRmqrSvg", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = initValue(encodeRmqr(strVal(args[0]),
        ec = optEc(o, ecMedium),
        version = optStr(o, "version", ""))
        .toSvg(scale = optInt(o, "scale", 8),
               border = optInt(o, "border", 4))))

  add("qrRmqrTerminal", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = initValue(encodeRmqr(strVal(args[0]),
        ec = optEc(o, ecMedium),
        version = optStr(o, "version", ""))
        .toTerminal(border = optInt(o, "border", 2))))

  add("qrModel1Svg", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = initValue(encodeModel1(strVal(args[0]),
        ec = optEc(o, ecMedium),
        version = optInt(o, "version", 0),
        mask = optInt(o, "mask", -1))
        .toSvg(scale = optInt(o, "scale", 8),
               border = optInt(o, "border", 4))))

  add("qrModel1Terminal", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = initValue(encodeModel1(strVal(args[0]),
        ec = optEc(o, ecMedium),
        version = optInt(o, "version", 0),
        mask = optInt(o, "mask", -1))
        .toTerminal(border = optInt(o, "border", 2))))

  #
  # AQR: a Model 2 core with a second payload in a data ring
  #

  add("qrAqrSvg", @[paramDef("main", ttyString),
      paramDef("ring", ttyString), paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 2)
      result = initValue(encodeAqr(strVal(args[0]), strVal(args[1]),
        ec = optEc(o, ecMedium),
        version = optInt(o, "version", 0))
        .toSvg(scale = optInt(o, "scale", 8),
               border = optInt(o, "border", 4))))

  add("qrAqrTerminal", @[paramDef("main", ttyString),
      paramDef("ring", ttyString), paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 2)
      result = initValue(encodeAqr(strVal(args[0]), strVal(args[1]),
        ec = optEc(o, ecMedium),
        version = optInt(o, "version", 0))
        .toTerminal(border = optInt(o, "border", 2))))

  #
  # SQRC: a public area plus an AES-sealed private area
  #

  add("qrSqrcSvg", @[paramDef("publicData", ttyString),
      paramDef("privateData", ttyString), paramDef("key", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 3)
      result = initValue(encodeSqrc(strVal(args[0]), strVal(args[1]),
        hexToBytes16(strVal(args[2])), optOptions(o),
        extended = optBool(o, "extended", false))
        .toSvg(scale = optInt(o, "scale", 8),
               border = optInt(o, "border", 4))))

  add("qrSqrcTerminal", @[paramDef("publicData", ttyString),
      paramDef("privateData", ttyString), paramDef("key", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 3)
      result = initValue(encodeSqrc(strVal(args[0]), strVal(args[1]),
        hexToBytes16(strVal(args[2])), optOptions(o),
        extended = optBool(o, "extended", false))
        .toTerminal(border = optInt(o, "border", 2))))

  add("qrSqrcSeal", @[paramDef("privateData", ttyString),
      paramDef("key", ttyString),
      paramDef("publicData", ttyString, newStr(p.session.rt, "")),
      paramDef("extended", ttyBool, initValue(false))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sealPrivate(strVal(args[0]),
        hexToBytes16(strVal(args[1])),
        publicData = strVal(args[2]),
        extended = boolValB(args[3]))))

  add("qrSqrcOpen", @[paramDef("blob", ttyString),
      paramDef("key", ttyString),
      paramDef("publicData", ttyString, newStr(p.session.rt, "")),
      paramDef("extended", ttyBool, initValue(false))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(openPrivate(strVal(args[0]),
        hexToBytes16(strVal(args[1])),
        publicData = strVal(args[2]),
        extended = boolValB(args[3]))))

  add("qrSqrcSplit", @[paramDef("text", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let parts = splitSqrcText(strVal(args[0]))
      result = jsonToValue(rt, %*{
        "extended": parts.extended,
        "blob": parts.blob,
        "publicData": parts.publicData
      }))

  add("qrSqrcOpenText", @[paramDef("text", ttyString),
      paramDef("key", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, sqrcResultToJson(decodeSqrcText(
        strVal(args[0]), hexToBytes16(strVal(args[1]))))))

  add("qrSqrcDecodeRows", @[paramDef("rows", ttyJson),
      paramDef("key", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, sqrcResultToJson(decodeSqrcMatrix(
        rowsToMatrix(valueToJson(rt, args[0])), hexToBytes16(strVal(args[1]))))))

  #
  # Payload builders
  #

  add("qrWifiPayload", @[paramDef("ssid", ttyString),
      paramDef("password", ttyString, newStr(p.session.rt, "")),
      paramDef("encryption", ttyString, newStr(p.session.rt, "WPA")),
      paramDef("hidden", ttyBool, initValue(false))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(makeWifi(strVal(args[0]),
        password = strVal(args[1]),
        encryption = strVal(args[2]),
        hidden = boolValB(args[3]))))

  add("qrMecardPayload", @[paramDef("name", ttyString),
      paramDef("phone", ttyString, newStr(p.session.rt, "")),
      paramDef("email", ttyString, newStr(p.session.rt, "")),
      paramDef("url", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(makeMecard(strVal(args[0]),
        phone = strVal(args[1]),
        email = strVal(args[2]),
        url = strVal(args[3]))))

  add("qrVcardPayload", @[paramDef("card", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = optArg(rt, args, argc, 0)
      if c == nil or c.kind != JObject:
        raise newException(QrBindError, "vCard fields must be an object")
      result = initValue(makeVCard(VCard(
        fullName: optStr(c, "fullName", ""),
        org: optStr(c, "org", ""),
        title: optStr(c, "title", ""),
        phone: optStr(c, "phone", ""),
        email: optStr(c, "email", ""),
        url: optStr(c, "url", ""),
        address: optStr(c, "address", ""),
        note: optStr(c, "note", "")))))

  add("qrUrlPayload", @[paramDef("url", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(makeUrl(strVal(args[0]))))

  add("qrSmsPayload", @[paramDef("phone", ttyString),
      paramDef("message", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(makeSms(strVal(args[0]),
        message = strVal(args[1]))))

  add("qrEmailPayload", @[paramDef("to", ttyString),
      paramDef("subject", ttyString, newStr(p.session.rt, "")),
      paramDef("body", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(makeEmail(strVal(args[0]),
        subject = strVal(args[1]),
        body = strVal(args[2]))))

  #
  # Encoding to a matrix
  #

  add("qrRows", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, matrixToRows(
        encodeQr(strVal(args[0]), optOptions(optArg(rt, args, argc, 1))))))

  add("qrRowsBytes", @[paramDef("data", ttyJson),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let bytes = jsonToBytes(valueToJson(rt, args[0]), "data")
      result = jsonToValue(rt, matrixToRows(
        encodeQrBytes(bytes, optOptions(optArg(rt, args, argc, 1))))))

  add("qrMicroRows", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = jsonToValue(rt, matrixToRows(encodeMicro(strVal(args[0]),
        ec = optEc(o, ecLow),
        version = MicroVersion(optInt(o, "version", int(mvAuto))),
        mask = optInt(o, "mask", -1)))))

  add("qrRmqrRows", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = jsonToValue(rt, matrixToRows(encodeRmqr(strVal(args[0]),
        ec = optEc(o, ecMedium),
        version = optStr(o, "version", "")))))

  add("qrModel1Rows", @[paramDef("text", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 1)
      result = jsonToValue(rt, matrixToRows(encodeModel1(strVal(args[0]),
        ec = optEc(o, ecMedium),
        version = optInt(o, "version", 0),
        mask = optInt(o, "mask", -1)))))

  add("qrAqrRows", @[paramDef("main", ttyString),
      paramDef("ring", ttyString), paramDef("options", ttyJson, newObj(p.session.rt))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 2)
      result = jsonToValue(rt, matrixToRows(encodeAqr(strVal(args[0]),
        strVal(args[1]),
        ec = optEc(o, ecMedium),
        version = optInt(o, "version", 0)))))

  add("qrSqrcRows", @[paramDef("publicData", ttyString),
      paramDef("privateData", ttyString), paramDef("key", ttyString),
      paramDef("options", ttyJson, newObj(p.session.rt))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 3)
      result = jsonToValue(rt, matrixToRows(encodeSqrc(strVal(args[0]),
        strVal(args[1]), hexToBytes16(strVal(args[2])),
        optOptions(o), extended = optBool(o, "extended", false)))))

  #
  # Decoding
  #

  # Tries each family in turn and reports the first that decodes, so a script
  # does not have to know which symbology produced the matrix.
  add("qrDecodeRows", @[paramDef("rows", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let m = rowsToMatrix(valueToJson(rt, args[0]))
      var last = QrDecodeResult(ok: false, eci: -1)
      for attempt in [decodeQrMatrix(m), decodeMicroMatrix(m),
                      decodeRmqrMatrix(m), decodeModel1Matrix(m)]:
        if attempt.ok:
          result = jsonToValue(rt, decodeResultToJson(attempt))
          return
        last = attempt
      result = jsonToValue(rt, decodeResultToJson(last)))

  add("qrDecodeImage", @[paramDef("width", ttyInt),
      paramDef("height", ttyInt), paramDef("pixels", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let img = grayImage(intVal64(args[0]).int, intVal64(args[1]).int,
        valueToJson(rt, args[2]))
      result = jsonToValue(rt, decodeResultToJson(decodeQrImage(img))))

  add("qrDecodePgm", @[paramDef("path", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, decodeResultToJson(decodeQrImage(
        readPgm(strVal(args[0]))))))

  add("qrDecodeText", @[paramDef("rows", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      # try every family, not just model 2, so qrDecodeText works on whatever
      # qrMicroRows, qrRmqrRows and qrModel1Rows produced
      let m = rowsToMatrix(valueToJson(rt, args[0]))
      for attempt in [decodeQrMatrix(m), decodeMicroMatrix(m),
                      decodeRmqrMatrix(m), decodeModel1Matrix(m)]:
        if attempt.ok:
          result = initValue(attempt.text)
          return
      raise newException(QrBindError, "could not decode the QR matrix"))

  #
  # AQR and Reed-Solomon internals
  #

  add("qrAqrRing", @[paramDef("rows", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(readAqrRing(rowsToMatrix(valueToJson(rt, args[0])))))

  add("qrAqrCoreRows", @[paramDef("rows", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, matrixToRows(
        aqrCore(rowsToMatrix(valueToJson(rt, args[0]))))))

  # Takes the *core* rows, not the whole AQR symbol: `decodeAqrCore` already
  # strips the ring, and re-stripping a core is not an AQR symbol.
  add("qrAqrDecodeCore", @[paramDef("rows", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, decodeResultToJson(
        decodeQrMatrix(rowsToMatrix(valueToJson(rt, args[0]))))))

  add("qrRsEncode", @[paramDef("data", ttyJson),
      paramDef("nsym", ttyInt)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let parity = rsEncodeParity(jsonToBytes(valueToJson(rt, args[0]), "data"),
        intVal64(args[1]).int)
      result = jsonToValue(rt, bytesToJson(parity)))

  add("qrRsEncodeHex", @[paramDef("data", ttyString),
      paramDef("nsym", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(bytesToHex(rsEncodeParity(
        hexToBytes(strVal(args[0])), intVal64(args[1]).int))))

  # rsDecode corrects in place and raises when the errors exceed the budget,
  # so a failure is reported as ok=false rather than thrown.
  add("qrRsDecodeHex", @[paramDef("codewords", ttyString),
      paramDef("nsym", ttyInt)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var cw = hexToBytes(strVal(args[0]))
      var ok = true
      try:
        rsDecode(cw, intVal64(args[1]).int)
      except QrError:
        ok = false
      result = jsonToValue(rt, %*{"ok": ok, "codewords": bytesToJson(cw)}))

  add("qrRsIsValid", @[paramDef("codewords", ttyString),
      paramDef("nsym", ttyInt)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(rsIsValid(hexToBytes(strVal(args[0])),
        intVal64(args[1]).int)))

  add("qrGalois", @[paramDef("op", ttyString),
      paramDef("a", ttyInt), paramDef("b", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let
        a = uint8(intVal64(args[1]).int and 0xFF)
        b = uint8(intVal64(args[2]).int and 0xFF)
      case strVal(args[0])
      of "mul": result = initValue(int(gfMul(a, b)))
      of "div": result = initValue(int(gfDiv(a, b)))
      of "inv": result = initValue(int(gfInv(a)))
      of "pow": result = initValue(int(gfPow(a, b.int)))
      else: raise newException(QrBindError,
        "unknown galois op: " & strVal(args[0]) &
        " (expected mul, div, inv or pow)"))

  # `inv` takes one operand, everything else two
  add("qrGalois", @[paramDef("op", ttyString),
      paramDef("a", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let a = uint8(intVal64(args[1]).int and 0xFF)
      case strVal(args[0])
      of "inv": result = initValue(int(gfInv(a)))
      else: raise newException(QrBindError,
        "galois op '" & strVal(args[0]) &
        "' needs two operands, only 'inv' takes one"))

  add("qrPolyMul", @[paramDef("p", ttyJson),
      paramDef("q", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, bytesToJson(polyMul(
        jsonToBytes(valueToJson(rt, args[0]), "p"),
        jsonToBytes(valueToJson(rt, args[1]), "q")))))

  add("qrPolyEval", @[paramDef("p", ttyJson),
      paramDef("x", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int(polyEval(
        jsonToBytes(valueToJson(rt, args[0]), "p"),
        uint8(intVal64(args[1]).int and 0xFF)))))

  #
  # Geometry and capacity introspection
  #

  add("qrDataCodewords", @[paramDef("version", ttyInt),
      paramDef("ec", ttyString, newStr(p.session.rt, "M"))], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int(numDataCodewords(intVal64(args[0]).int,
        parseEc(strVal(args[1]), ecMedium)))))

  add("qrAlignmentPositions",
    @[paramDef("version", ttyInt)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, %*alignmentPositions(intVal64(args[0]).int)))

  add("qrPenaltyScore", @[paramDef("rows", ttyJson)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int(penaltyScore(rowsToMatrix(valueToJson(rt, args[0]))))))

  add("qrModel1Size", @[paramDef("version", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int(model1Size(intVal64(args[0]).int))))

  add("qrMicroCapacity", @[paramDef("version", ttyInt),
      paramDef("ec", ttyString, newStr(p.session.rt, "L"))], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(microDataCapacity(
        MicroVersion(intVal64(args[0]).int),
        parseEc(strVal(args[1]), ecLow))))

  add("qrRmqrSizeName", @[paramDef("version", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(rmqrSizeName(intVal64(args[0]).int)))

  # the reserved map is one flag per module, row-major
  add("qrReservedMap", @[paramDef("version", ttyInt)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = jsonToValue(rt, %*reservedMap(intVal64(args[0]).int)))
