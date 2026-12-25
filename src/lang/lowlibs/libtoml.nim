# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[json, tables]
import pkg/openparser/toml
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc tomlToJson(n: TomlNode): JsonNode =
  if n == nil:
    return newJNull()
  case n.kind
  of tvkString: result = %(n.strVal)
  of tvkInteger: result = %(n.intVal)
  of tvkFloat: result = %(n.floatVal)
  of tvkBoolean: result = %(n.boolVal)
  of tvkDateTime: result = %(n.getValue())
  of tvkArray:
    result = newJArray()
    for item in n.arrayVal:
      result.add(tomlToJson(item))
  of tvkTable:
    result = newJObject()
    for k, v in n.tableVal:
      result[k] = tomlToJson(v)

proc getNode(p: VmProcess, rt: Runtime, v: Value): TomlNode =
  if isNull(v):
    return nil
  unwrapForeign[TomlNode](p, rt, v)

proc wrapNode(p: VmProcess, rt: Runtime, n: TomlNode): Value =
  if n == nil:
    nullValue()
  else:
    p.wrapForeign(rt, n)

proc initToml*(script: Script, module: Module, p: VmProcess) =


  add("parseToml", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapNode(rt, parseTOML(strVal(args[0]))))

  add("parseTomlFile", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapNode(rt, parseTOML(readFile(strVal(args[0])))))

  add("get", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapNode(rt, p.getNode(rt, args[0]).get(strVal(args[1]))))

  add("getStr", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getNode(rt, args[0]).get(strVal(args[1])).getStr()))

  add("getInt", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(p.getNode(rt, args[0]).get(strVal(args[1])).getInt()))

  add("getFloat", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(p.getNode(rt, args[0]).get(strVal(args[1])).getFloat()))

  add("getBool", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.getNode(rt, args[0]).get(strVal(args[1])).getBool()))

  add("getArray", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.getNode(rt, args[0]).get(strVal(args[1]))
      if n != nil and n.kind == tvkArray:
        jsonToValue(rt, tomlToJson(n))
      else:
        jsonToValue(rt, newJArray()))

  add("hasKey", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.getNode(rt, args[0]).get(strVal(args[1])) != nil))

  add("getToml", @[paramDef("data", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, dumpTOML(p.getNode(rt, args[0]))))

  add("toJson", @[paramDef("data", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, tomlToJson(p.getNode(rt, args[0]))))
