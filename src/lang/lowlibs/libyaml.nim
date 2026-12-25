# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[json, tables]
import pkg/openparser/yaml
import pkg/vancode/abi/[instr, value]
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type YamlBox = ref object
  ## One payload type for both foreign kinds the old implementation
  ## distinguished by foreign tag: whole documents (YAMLObject) and
  ## sub-nodes (YamlNode).
  isObj: bool
  obj: YAMLObject
  node: YamlNode

proc yamlToJson(n: YamlNode): JsonNode =
  if n == nil:
    return newJNull()
  case n.kind
  of yamlNull: result = newJNull()
  of yamlBoolean: result = %(n.boolValue)
  of yamlInteger: result = %(n.intValue)
  of yamlFloat: result = %(n.floatValue)
  of yamlString: result = %(n.strValue)
  of yamlObject:
    result = newJObject()
    for k, v in n.objValue:
      result[k] = yamlToJson(v)
  of yamlArray:
    result = newJArray()
    for item in n.arrValue:
      result.add(yamlToJson(item))

proc safeObjGet(obj: YAMLObject, key: string): YamlNode =
  if '.' notin key:
    if obj.hasKey(key): obj[key] else: nil
  else:
    let dotIdx = key.find('.')
    let head = key[0 ..< dotIdx]
    let tail = key[dotIdx+1 .. ^1]
    if not obj.hasKey(head):
      return nil
    let next = obj[head]
    if next == nil:
      return nil
    next.get(tail)

proc getBox(p: VmProcess, rt: Runtime, v: Value): YamlBox =
  if isNull(v):
    return nil
  unwrapForeign[YamlBox](p, rt, v)

proc resolveNode(p: VmProcess, rt: Runtime, v: Value,
    key: string): YamlNode =
  let box = p.getBox(rt, v)
  if box == nil:
    return nil
  if box.isObj:
    result = safeObjGet(box.obj, key)
  else:
    let node = box.node
    if node == nil:
      result = nil
    else:
      result = node.get(key)

proc wrapNode(p: VmProcess, rt: Runtime, n: YamlNode): Value =
  if n == nil:
    nullValue()
  else:
    p.wrapForeign(rt, YamlBox(node: n))

proc initYaml*(script: Script, module: Module, p: VmProcess) =


  add("parseYaml", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, YamlBox(isObj: true, obj: parseYAML(strVal(args[0])))))

  add("parseYamlFile", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, YamlBox(isObj: true,
        obj: parseYAML(readFile(strVal(args[0]))))))

  add("get", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapNode(rt, p.resolveNode(rt, args[0], strVal(args[1]))))

  add("getStr", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.resolveNode(rt, args[0], strVal(args[1])).getStr()))

  add("getInt", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(p.resolveNode(rt, args[0], strVal(args[1])).getInt()))

  add("getFloat", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(p.resolveNode(rt, args[0], strVal(args[1])).getFloat()))

  add("getBool", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.resolveNode(rt, args[0], strVal(args[1])).getBool()))

  add("getArray", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.resolveNode(rt, args[0], strVal(args[1]))
      if n != nil and n.kind == yamlArray:
        jsonToValue(rt, yamlToJson(n))
      else:
        jsonToValue(rt, newJArray()))

  add("hasKey", @[paramDef("data", ttyPointer),
      paramDef("key", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.resolveNode(rt, args[0], strVal(args[1])) != nil))

  block:
    # Raw registration (not the friendly trampoline): `len` already
    # has a friendly group from libsystem, whose runtime-kind
    # dispatch cannot tell a pointer payload from `any`. Static
    # overload scoring picks this exact ttyPointer candidate.
    let lenImpl: HostProcImpl =
      proc (rtp: pointer, hargs: ptr UncheckedArray[Value],
          hargc: int32, outValue: ptr Value): cint {.closure.} =
        discard hargc
        let rt = cast[Runtime](rtp)
        let box = p.getBox(rt, hargs[0])
        if box == nil:
          outValue[] = newInt(0'i64)
        elif box.isObj:
          outValue[] = newInt(int64(box.obj.len))
        else:
          let n = box.node
          if n != nil and n.kind == yamlArray:
            outValue[] = newInt(int64(n.arrValue.len))
          elif n != nil and n.kind == yamlObject:
            outValue[] = newInt(int64(n.objValue.len))
          else:
            outValue[] = newInt(0'i64)
        hostCallHandled
    discard script.addProc(module, "len",
      @[paramDef("data", ttyPointer)], ttyInt, lenImpl)

  add("toYaml", @[paramDef("data", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, dump(valueToJson(rt, args[0]))))
