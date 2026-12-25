# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/tables
import pkg/openparser/xml
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc getNode(p: VmProcess, rt: Runtime, v: Value): XmlNode =
  if isNull(v):
    return nil
  unwrapForeign[XmlNode](p, rt, v)

proc wrapNode(p: VmProcess, rt: Runtime, n: XmlNode): Value =
  if n == nil:
    nullValue()
  else:
    p.wrapForeign(rt, n)

proc textOf(n: XmlNode): string =
  if n == nil:
    return ""
  case n.kind
  of xnText: result = n.text
  of xnElement:
    for c in n.children:
      result.add(textOf(c))
  else: discard

proc initXml*(script: Script, module: Module, p: VmProcess) =


  add("parseXml", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapNode(rt, fromXml(strVal(args[0]))))

  add("parseXmlFile", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapNode(rt, fromXml(readFile(strVal(args[0])))))

  add("tagName", @[paramDef("node", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.getNode(rt, args[0])
      if n != nil and n.kind == xnElement:
        newStr(rt, n.tag)
      else:
        newStr(rt, ""))

  add("getText", @[paramDef("node", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, textOf(p.getNode(rt, args[0]))))

  add("getAttr", @[paramDef("node", ttyPointer),
      paramDef("key", ttyString),
      paramDef("default", ttyString, emptyValue())], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.getNode(rt, args[0])
      if n != nil and n.kind == xnElement and
          n.attrs.hasKey(strVal(args[1])):
        newStr(rt, n.attrs[strVal(args[1])])
      elif argc > 2:
        newStr(rt, strVal(args[2]))
      else:
        newStr(rt, ""))

  add("childCount", @[paramDef("node", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.getNode(rt, args[0])
      if n != nil and n.kind == xnElement:
        newInt(int64(n.children.len))
      else:
        newInt(0'i64))

  add("child", @[paramDef("node", ttyPointer),
      paramDef("index", ttyInt)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.getNode(rt, args[0])
      let i = int(intVal64(args[1]))
      if n != nil and n.kind == xnElement and i >= 0 and
          i < n.children.len:
        p.wrapNode(rt, n.children[i])
      else:
        nullValue())

  add("findChild", @[paramDef("node", ttyPointer),
      paramDef("tag", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.getNode(rt, args[0])
      var found: XmlNode = nil
      if n != nil and n.kind == xnElement:
        for c in n.children:
          if c.kind == xnElement and c.tag == strVal(args[1]):
            found = c
            break
      p.wrapNode(rt, found))

  add("getXml", @[paramDef("node", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let n = p.getNode(rt, args[0])
      if n == nil:
        newStr(rt, "")
      else:
        newStr(rt, toXml(n)))
