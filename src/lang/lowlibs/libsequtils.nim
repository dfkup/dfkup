# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Ported to the new backend. Transforming procs (distinct/concat/
# reverse/flatten/sort) declare `ttyAny` returns: the old
# `array[int]` return-typed syms have no friendly-registration
# equivalent, and `any` values still carry runtime array cells.

import std/algorithm
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc valueEq(a, b: Value): bool =
  if isNull(a) and isNull(b): return true
  if isNull(a) or isNull(b): return false
  if isBoolVal(a) and isBoolVal(b): return asBool(a) == asBool(b)
  if isNumberVal(a) and isNumberVal(b):
    return floatVal64(a) == floatVal64(b)
  if isStringVal(a) and isStringVal(b): return strVal(a) == strVal(b)
  false

proc valueLess(a, b: Value): bool =
  if isNumberVal(a) and isNumberVal(b):
    return floatVal64(a) < floatVal64(b)
  if isStringVal(a) and isStringVal(b):
    return strVal(a) < strVal(b)
  false

proc elemsOf(v: Value): seq[Value] =
  if isArrayVal(v):
    result = newSeq[Value](arrLen(v))
    for i in 0 ..< result.len:
      result[i] = arrElem(v, i)

proc buildArray(rt: Runtime, elems: seq[Value]): Value =
  result = newArr(rt, elems.len)
  discard pushRoot(rt, result)
  for e in elems:
    discard pushRoot(rt, e)
    arrayPush(result, e)
    discard popRoot(rt)
  discard popRoot(rt)

proc initSequtils*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("isEmpty", @[paramDef("data", ttyArray)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(arrLen(args[0]) == 0))

  add("contains", @[paramDef("data", ttyArray),
      paramDef("val", ttyInt)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      for e in elemsOf(args[0]):
        if valueEq(e, args[1]):
          return newBool(true)
      newBool(false))

  add("count", @[paramDef("data", ttyArray),
      paramDef("val", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var c = 0
      for e in elemsOf(args[0]):
        if valueEq(e, args[1]):
          inc c
      newInt(int64(c)))

  add("indexOf", @[paramDef("data", ttyArray),
      paramDef("val", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      for i, e in elemsOf(args[0]):
        if valueEq(e, args[1]):
          return newInt(int64(i))
      newInt(-1'i64))

  add("first", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if arrLen(args[0]) > 0:
        arrElem(args[0], 0)
      else:
        newInt(0'i64))

  add("last", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if arrLen(args[0]) > 0:
        arrElem(args[0], arrLen(args[0]) - 1)
      else:
        newInt(0'i64))

  add("min", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let f = elemsOf(args[0])
      if f.len == 0:
        return newInt(0'i64)
      result = f[0]
      for i in 1 ..< f.len:
        if valueLess(f[i], result):
          result = f[i])

  add("max", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let f = elemsOf(args[0])
      if f.len == 0:
        return newInt(0'i64)
      result = f[0]
      for i in 1 ..< f.len:
        if valueLess(result, f[i]):
          result = f[i])

  add("distinct", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var seen: seq[Value] = @[]
      for e in elemsOf(args[0]):
        var dup = false
        for s in seen:
          if valueEq(s, e):
            dup = true
            break
        if not dup:
          seen.add(e)
      buildArray(rt, seen))

  add("concat", @[paramDef("a", ttyArray),
      paramDef("b", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      buildArray(rt, elemsOf(args[0]) & elemsOf(args[1])))

  add("reverse", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var f = elemsOf(args[0])
      # reverse in place (std/algorithm reverse works on seqs)
      for i in 0 ..< f.len div 2:
        swap(f[i], f[f.len - 1 - i])
      buildArray(rt, f))

  add("flatten", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var flat: seq[Value] = @[]
      for e in elemsOf(args[0]):
        if isArrayVal(e):
          flat.add(elemsOf(e))
        else:
          flat.add(e)
      buildArray(rt, flat))

  add("sort", @[paramDef("data", ttyArray)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var f = elemsOf(args[0])
      f.sort(proc (a, b: Value): int =
        if valueEq(a, b): return 0
        if valueLess(a, b): return -1
        return 1)
      buildArray(rt, f))

  add("add", @[paramDef("s", ttyArray),
      paramDef("item", ttyAny)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if isArrayVal(args[0]):
        p.rootValue(rt, args[1])
        arrayPush(args[0], args[1])
      emptyValue())
