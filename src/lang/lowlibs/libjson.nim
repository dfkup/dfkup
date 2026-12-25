# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Ported to the new backend: JSON values are plain object/array cells
# (valuebridge jsonToValue/valueToJson). `ttyJson` remains the declared
# return kind for compatibility with script type annotations.

import std/[json, strutils]
import pkg/openparser/json as opjson
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc kindName(v: Value): string =
  if isStringVal(v):
    "JString"
  elif isInt32(v):
    "JInt"
  elif isDouble(v):
    "JFloat"
  elif isBool(v):
    "JBool"
  elif isArrayVal(v):
    "JArray"
  elif isObjectVal(v):
    "JObject"
  else:
    "JNull"

proc scalarText(rt: Runtime, v: Value): string =
  ## join() element rendering (old libjson joiner semantics).
  if isStringVal(v):
    strVal(v)
  elif isInt32(v):
    $asInt32(v)
  elif isDouble(v):
    $asDouble(v)
  elif isBool(v):
    if asBool(v): "true" else: "false"
  elif isNull(v) or isUndefined(v):
    "null"
  else:
    ""

proc initJson*(script: Script, module: Module, p: VmProcess) =
  discard p

  script.addProc(module, "parseJson", @[paramDef("s", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, opjson.fromJson(strVal(args[0]))))

  script.addProc(module, "dumpJson", @[paramDef("v", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, opjson.toJson(valueToJson(rt, args[0]))))

  script.addProc(module, "toJson", @[paramDef("v", ttyAny)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if isFunctionVal(args[0]):
        newStr(rt, "<proc>")
      else:
        args[0])

  script.addProc(module, "pretty", @[paramDef("v", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, pretty(valueToJson(rt, args[0]))))

  script.addProc(module, "keys", @[paramDef("obj", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newArr(rt)
      if isObjectVal(args[0]):
        discard pushRoot(rt, result)
        for key in objKeys(rt, args[0]):
          let kv = newStr(rt, key)
          discard pushRoot(rt, kv)
          arrayPush(result, kv)
          discard popRoot(rt)
        discard popRoot(rt))

  script.addProc(module, "values", @[paramDef("obj", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newArr(rt)
      if isObjectVal(args[0]):
        discard pushRoot(rt, result)
        for key in objKeys(rt, args[0]):
          let (val, found) = objGetOwn(rt, args[0], key)
          if found:
            discard pushRoot(rt, val)
            arrayPush(result, val)
            discard popRoot(rt)
        discard popRoot(rt))

  script.addProc(module, "join", @[paramDef("arr", ttyJson),
      paramDef("sep", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let sep = strVal(args[1])
      var parts: seq[string] = @[]
      if isArrayVal(args[0]):
        for i in 0 ..< arrLen(args[0]):
          parts.add(scalarText(rt, arrElem(args[0], i)))
      newStr(rt, parts.join(sep)))

  script.addProc(module, "get", @[paramDef("obj", ttyJson),
      paramDef("key", ttyString),
      paramDef("default", ttyJson, nullValue())], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if isObjectVal(args[0]):
        let (val, found) = objGetOwn(rt, args[0], strVal(args[1]))
        if found:
          return val
      if argc > 2: args[2] else: nullValue())

  script.addProc(module, "get", @[paramDef("obj", ttyJson),
      paramDef("key", ttyString),
      paramDef("default", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if isObjectVal(args[0]):
        let (val, found) = objGetOwn(rt, args[0], strVal(args[1]))
        if found:
          return val
      if argc > 2: newStr(rt, strVal(args[2])) else: nullValue())

  script.addProc(module, "getStr", @[paramDef("v", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if isStringVal(args[0]):
        newStr(rt, strVal(args[0]))
      else:
        newStr(rt, displayValue(rt, args[0])))

  script.addProc(module, "getInt", @[paramDef("v", ttyJson)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let v = args[0]
      if isInt32(v):
        newInt(int64(asInt32(v)))
      elif isDouble(v):
        newInt(int64(asDouble(v)))
      elif isBool(v):
        newInt(if asBool(v): 1'i64 else: 0'i64)
      elif isStringVal(v):
        try:
          newInt(parseBiggestInt(strVal(v)))
        except ValueError:
          raise newException(ValueError,
            "cannot convert JSON string to int: \"" & strVal(v) & "\"")
      else:
        raise newException(ValueError, "cannot convert JSON " &
          kindName(v) & " to int"))

  script.addProc(module, "getFloat", @[paramDef("v", ttyJson)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let v = args[0]
      if isDouble(v):
        newFloat(asDouble(v))
      elif isInt32(v):
        newFloat(float64(asInt32(v)))
      elif isBool(v):
        newFloat(if asBool(v): 1.0 else: 0.0)
      elif isStringVal(v):
        try:
          newFloat(parseFloat(strVal(v)))
        except ValueError:
          raise newException(ValueError,
            "cannot convert JSON string to float: \"" & strVal(v) & "\"")
      else:
        raise newException(ValueError, "cannot convert JSON " &
          kindName(v) & " to float"))

  script.addProc(module, "getBool", @[paramDef("v", ttyJson)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let v = args[0]
      if isBool(v):
        newBool(asBool(v))
      elif isInt32(v):
        newBool(asInt32(v) != 0)
      elif isDouble(v):
        newBool(asDouble(v) != 0.0)
      elif isStringVal(v):
        case strVal(v)
        of "true": newBool(true)
        of "false": newBool(false)
        else:
          raise newException(ValueError,
            "cannot convert JSON string to bool: \"" & strVal(v) & "\"")
      elif isNull(v):
        newBool(false)
      else:
        raise newException(ValueError, "cannot convert JSON " &
          kindName(v) & " to bool"))
