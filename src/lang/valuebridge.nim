# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Host <-> script value conversions for the new vancode backend.
# Script values are the backend's one-word `Value`s: int32 immediates,
# doubles, bool/null immediates, and heap cells (string rope, array,
# shaped object, function). There is no JSON cell kind and no host-data
# cell kind in the new backend, so JSON converts to plain object/array
# cells (`jsonToValue`/`valueToJson` below) and foreign payloads live
# in host-side boxes keyed by a hidden id property (see vmprocess.nim).
#
# Rooting: freshly allocated cells are NOT rooted by the backend GC.
# Multi-step builders root their container (and children across
# allocations) with pushRoot/popRoot; long-lived values go through
# `rootValue` in vmprocess.nim.

import std/[math, strutils, tables]

import pkg/vancode/abi/[types, value]
from pkg/vancode/backend/heap import StringCell, stringCell,
  stringAsciiFlag, stringRopeFlag, stringLatin1Encoding
import pkg/vancode/ffi/client
import pkg/openparser/json

export Runtime, Value, KeyId

template initValue*(s: string): Value =
  ## String results in host procs keep the old single-arg
  ## `initValue(s)` shape; the new backend needs the runtime handle
  ## to encode the string cell (`rt` is the impls' parameter).
  ## Non-string `initValue` calls resolve to the backend's own.
  newStr(rt, s)
export client.pushRoot, client.popRoot, client.arrayPush,
  client.objectAddProperty, client.internKeyZ, client.newObjectValue,
  client.newArrayValue
export cellArray, cellFunction, cellInvalid, cellObject, cellString

# ------------------------------------------------------------ predicates ---

proc isStringVal*(v: Value): bool {.inline.} =
  isCell(v) and kindOfCell(v) == cellString

proc isArrayVal*(v: Value): bool {.inline.} =
  isCell(v) and kindOfCell(v) == cellArray

proc isObjectVal*(v: Value): bool {.inline.} =
  isCell(v) and kindOfCell(v) == cellObject

proc isFunctionVal*(v: Value): bool {.inline.} =
  isCell(v) and kindOfCell(v) == cellFunction

proc isBoolVal*(v: Value): bool {.inline.} =
  isBool(v)

proc isNilVal*(v: Value): bool {.inline.} =
  isNull(v)

proc isNumberVal*(v: Value): bool {.inline.} =
  isInt32(v) or isDouble(v)

# ------------------------------------------------------------ projections --

proc strVal*(v: Value): string =
  ## Flat UTF-8 text of a string cell; "" for non-strings. Flat Latin-1
  ## cells copy/convert directly from the payload; ropes and UTF-16
  ## go through the backend's per-unit projection.
  if isStringVal(v):
    let cell = stringCell(v)
    if (cell.flags and stringRopeFlag) == 0 and
        cell.encoding == stringLatin1Encoding:
      let n = int(cell.length)
      let data = cast[ptr UncheckedArray[char]](
        cast[uint](cast[pointer](cell)) + uint(sizeof(StringCell)))
      if (cell.flags and stringAsciiFlag) != 0:
        result = newString(n)
        if n > 0:
          copyMem(addr result[0], unsafeAddr data[0], n)
        return
      result = newStringOfCap(n + n div 8)
      for i in 0 ..< n:
        let b = uint8(data[i])
        if b < 0x80'u8:
          result.add(char(b))
        else:
          result.add(char(0xC0'u8 or (b shr 6)))
          result.add(char(0x80'u8 or (b and 0x3F'u8)))
      return
  stringVal(v)

proc strByteLen*(rt: Runtime, v: Value): int =
  ## UTF-8 byte length of a string cell (== `strVal(v).len`) without
  ## materializing it: O(1) for ASCII via the cell length field (rope
  ##roots included), one payload scan for Latin-1. UTF-16 cells fall
  ## back to materializing.
  if not isStringVal(v):
    return 0
  var cell = stringCell(v)
  if (cell.flags and stringAsciiFlag) != 0:
    return int(cell.length)
  if cell.encoding != stringLatin1Encoding:
    return strVal(v).len
  if (cell.flags and stringRopeFlag) != 0:
    cell = stringCell(flattenString(rt, v))
    if (cell.flags and stringAsciiFlag) != 0:
      return int(cell.length)
  let data = cast[ptr UncheckedArray[char]](
    cast[uint](cast[pointer](cell)) + uint(sizeof(StringCell)))
  var extra = 0
  for i in 0 ..< int(cell.length):
    if uint8(data[i]) >= 0x80'u8:
      inc extra
  int(cell.length) + extra

proc intVal64*(v: Value): int64 {.inline.} =
  ## Lossy int projection: int32 immediates exact, doubles truncated
  ## (exact below 2^53), anything else 0.
  intVal(v)

proc floatVal64*(v: Value): float64 {.inline.} =
  floatVal(v)

proc boolValB*(v: Value): bool {.inline.} =
  boolVal(v)

# ------------------------------------------------------------ constructors -

proc newStr*(rt: Runtime, s: string): Value {.inline.} =
  hostStringValue(rt, s)

proc newInt*(v: int64): Value {.inline.} =
  initValue(v)

proc newInt*(v: int): Value {.inline.} =
  initValue(int64(v))

proc newFloat*(v: float64): Value {.inline.} =
  initValue(v)

proc newBool*(v: bool): Value {.inline.} =
  initValue(v)

proc newNil*(): Value {.inline.} =
  nullValue()

proc newArr*(rt: Runtime, capacity = 0): Value {.inline.} =
  newArrayValue(rt, capacity)

proc newObj*(rt: Runtime): Value {.inline.} =
  newObjectValue(rt)

# ------------------------------------------------------------ arrays/objects

proc arrLen*(v: Value): int {.inline.} =
  arrayLength(v)

proc arrElem*(v: Value, idx: int): Value {.inline.} =
  arrayGet(v, idx)

proc arrSet*(v: Value, idx: int, val: Value) {.inline.} =
  arraySet(v, idx, val)

proc arrPushVal*(v: Value, val: Value) {.inline.} =
  arrayPush(v, val)

proc objGet*(rt: Runtime, obj: Value, name: string): tuple[value: Value, found: bool] {.inline.} =
  objectLookup(rt, obj, internKeyZ(rt, name.cstring))

proc objGetOwn*(rt: Runtime, obj: Value, name: string): tuple[value: Value, found: bool] {.inline.} =
  objectLookupOwn(rt, obj, internKeyZ(rt, name.cstring))

proc objSet*(rt: Runtime, obj: Value, name: string, val: Value): Value {.inline.} =
  ## Returns the (possibly re-shaped) object; callers must rebind.
  objectAddProperty(rt, obj, internKeyZ(rt, name.cstring), val)

proc objKeys*(rt: Runtime, obj: Value): seq[string] =
  ## Own property names in shape order.
  let shapeId = objectShapeId(obj)
  if shapeId == 0:
    return @[]
  result = newSeq[string](shapeKeyCount(rt, shapeId))
  for i in 0 ..< result.len:
    let key = shapeKeyAt(rt, shapeId, i)
    let n = keyLength(rt, key)
    var s = newString(n)
    for j in 0 ..< n:
      s[j] = keyByteAt(rt, key, j)
    result[i] = s

proc objHasKey*(rt: Runtime, obj: Value, name: string): bool {.inline.} =
  objectOffsetOfKey(rt, obj, internKeyZ(rt, name.cstring)) >= 0

# ------------------------------------------------------------ display ------

proc jsonQuote(s: string): string =
  result = newStringOfCap(s.len + 2)
  result.add('"')
  for c in s:
    case c
    of '"': result.add("\\\"")
    of '\\': result.add("\\\\")
    of '\n': result.add("\\n")
    of '\r': result.add("\\r")
    of '\t': result.add("\\t")
    else:
      if ord(c) < 0x20:
        result.add("\\u" & toHex(ord(c), 4).toLowerAscii())
      else:
        result.add(c)
  result.add('"')

proc displayValue*(rt: Runtime, v: Value, nested = false): string =
  ## `echo` formatting (old libsystem semantics): strings raw at top
  ## level, JSON-quoted when nested; arrays compact `[a,b]`; objects
  ## `{k: v, ...}` with unquoted keys; json-origin values are plain
  ## object/array cells in the new backend, so they print in the
  ## object format (use dumpJson for JSON text).
  if isInt32(v):
    return $asInt32(v)
  if isDouble(v):
    # Integral doubles print as integers: the backend's number ops
    # produce doubles for int arithmetic (int32 specialization is a
    # JIT-tier concern), and typed echo/toStr overloads already
    # handle the float case by static type.
    let f = asDouble(v)
    if f == trunc(f) and f >= -9.0e15 and f <= 9.0e15:
      return $int64(f)
    return $f
  if isBool(v):
    return if asBool(v): "true" else: "false"
  if isNull(v):
    return "nil"
  if isUndefined(v):
    return "nil"
  if isEmpty(v):
    return ""
  if isStringVal(v):
    return if nested: jsonQuote(strVal(v)) else: strVal(v)
  if isArrayVal(v):
    let n = arrLen(v)
    result = "["
    for i in 0 ..< n:
      if i > 0: result.add(',')
      result.add(displayValue(rt, arrElem(v, i), nested = true))
    result.add(']')
    return
  if isObjectVal(v):
    result = "{"
    var first = true
    for key in objKeys(rt, v):
      let (val, found) = objGetOwn(rt, v, key)
      if not found:
        continue
      if not first: result.add(", ")
      first = false
      result.add(key)
      result.add(": ")
      result.add(displayValue(rt, val, nested = true))
    result.add('}')
    return
  if isFunctionVal(v):
    return "<proc>"
  "<value>"

proc toStrValue*(rt: Runtime, v: Value): string =
  ## `$value` rendering (libsystem `toStr`): display without quoting
  ## at the top level, except strings render as themselves.
  displayValue(rt, v)

# ------------------------------------------------------------ JSON ---------

proc jsonToValue*(rt: Runtime, j: JsonNode): Value =
  ## Convert a JSON tree to script cells. The container is rooted
  ## across child allocations; children produced recursively are
  ## rooted by their own builders before returning.
  case j.kind
  of JNull: result = nullValue()
  of JBool: result = initValue(j.getBool())
  of JInt:
    let n = j.getInt()
    if n >= -2147483648 and n <= 2147483647:
      result = initValue(int64(n))
    else:
      result = initValue(float64(n))
  of JFloat: result = initValue(j.getFloat())
  of JString: result = newStringValueZ(rt, j.getStr().cstring)
  of JArray:
    result = newArrayValue(rt, j.elems.len)
    discard pushRoot(rt, result)
    for e in j.elems:
      let ev = jsonToValue(rt, e)
      discard pushRoot(rt, ev)
      arrayPush(result, ev)
      discard popRoot(rt)
    discard popRoot(rt)
  of JObject:
    result = newObjectValue(rt)
    discard pushRoot(rt, result)
    for key, val in j.fields:
      let vv = jsonToValue(rt, val)
      discard pushRoot(rt, vv)
      result = objectAddProperty(rt, result,
        internKeyZ(rt, key.cstring), vv)
      discard popRoot(rt)
    discard popRoot(rt)

proc valueToJson*(rt: Runtime, v: Value): JsonNode =
  ## Convert script cells to a JSON tree (inverse of jsonToValue).
  ## Functions and empty slots become null; object keys keep shape
  ## order (JsonNode fields are insertion-ordered tables).
  if isInt32(v):
    return newJInt(int64(asInt32(v)))
  if isDouble(v):
    return newJFloat(asDouble(v))
  if isBool(v):
    return newJBool(asBool(v))
  if isNull(v) or isUndefined(v) or isEmpty(v):
    return newJNull()
  if isStringVal(v):
    return newJString(strVal(v))
  if isArrayVal(v):
    result = newJArray()
    for i in 0 ..< arrLen(v):
      result.add(valueToJson(rt, arrElem(v, i)))
    return
  if isObjectVal(v):
    result = newJObject()
    for key in objKeys(rt, v):
      let (val, found) = objGetOwn(rt, v, key)
      if found:
        result[key] = valueToJson(rt, val)
    return
  newJNull()
