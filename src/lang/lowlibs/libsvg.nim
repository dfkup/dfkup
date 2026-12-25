# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import pkg/openparser/svg
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  SvgBox = ref object
    doc: SvgDocument

proc getDoc(p: VmProcess, rt: Runtime, v: Value): SvgDocument =
  let box = unwrapForeign[SvgBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected an SVG document")
  box.doc

proc countNodes(n: SvgNode): int =
  if n == nil:
    return 0
  result = 1
  if n.kind == svgElement:
    for c in n.children:
      result += countNodes(c)

proc countTag(n: SvgNode, tag: SvgTag): int =
  if n == nil:
    return 0
  if n.kind == svgElement:
    if n.tag == tag:
      inc result
    for c in n.children:
      result += countTag(c, tag)

proc initSvg*(script: Script, module: Module, p: VmProcess) =


  add("parseSvg", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, SvgBox(doc: parseSvg(strVal(args[0])))))

  add("parseSvgFile", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, SvgBox(doc: parseSvg(readFile(strVal(args[0]))))))

  add("toSvg", @[paramDef("doc", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, toSvg(p.getDoc(rt, args[0]))))

  add("rootTag", @[paramDef("doc", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, tagName(p.getDoc(rt, args[0]).root)))

  add("nodeCount", @[paramDef("doc", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(countNodes(p.getDoc(rt, args[0]).root))))

  add("countTag", @[paramDef("doc", ttyPointer),
      paramDef("tag", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(countTag(p.getDoc(rt, args[0]).root,
        getSvgTag(strVal(args[1]))))))
