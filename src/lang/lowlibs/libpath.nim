# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/path` — URL/path parsing for dfkup.

import ../transformers
import std/[strutils, options]
import pkg/openparser/path
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type PathBox = ref object
  p: ref Path

proc getPath(p: VmProcess, rt: Runtime, v: Value): Path =
  let box = unwrapForeign[PathBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a path value")
  box.p[]

proc initPath*(script: Script, module: Module, p: VmProcess) =


  add("parsePath", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = parsePath(strVal(args[0]))
      let r = new Path
      r[] = pp
      p.wrapForeign(rt, PathBox(p: r)))

  add("pathToString", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $p.getPath(rt, args[0])))

  add("pathKind", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $p.getPath(rt, args[0]).kind))

  add("pathIsAbsolute", @[paramDef("p", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.getPath(rt, args[0]).isAbsolute))

  add("pathSegments", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, pp.segments.join("/"))
      else:
        newStr(rt, pp.pathSegments.join("/")))

  add("pathHost", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, "")
      else:
        newStr(rt, pp.host))

  add("pathPort", @[paramDef("p", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal or pp.port.isNone:
        newInt(0'i64)
      else:
        newInt(int64(pp.port.get)))

  add("pathQuery", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, "")
      else:
        var parts: seq[string]
        for q in pp.query: parts.add(q.key & "=" & q.value)
        newStr(rt, parts.join("&")))

  add("pathFragment", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal or pp.fragment.isNone:
        newStr(rt, "")
      else:
        newStr(rt, pp.fragment.get))

  add("pathExt", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        if pp.localExt.isSome: newStr(rt, pp.localExt.get)
        else: newStr(rt, "")
      else:
        if pp.ext.isSome: newStr(rt, pp.ext.get)
        else: newStr(rt, ""))

  add("pathScheme", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, "")
      else:
        newStr(rt, pp.scheme))

  add("pathRaw", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getPath(rt, args[0]).raw))
