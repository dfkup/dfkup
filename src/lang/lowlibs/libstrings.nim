# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import std/[strutils, sequtils]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initStrings*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("contains", @[p("s", ttyString), p("sub", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(strVal(args[0]).contains(strVal(args[1]))))
  add("startsWith", @[p("s", ttyString), p("prefix", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(strVal(args[0]).startsWith(strVal(args[1]))))
  add("endsWith", @[p("s", ttyString), p("suffix", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(strVal(args[0]).endsWith(strVal(args[1]))))
  add("find", @[p("s", ttyString), p("sub", ttyString),
      p("start", ttyInt, initValue(0.int64))], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let start = if argc > 2: int(intVal64(args[2])) else: 0
      newInt(int64(strVal(args[0]).find(strVal(args[1]), start))))
  add("count", @[p("s", ttyString), p("sub", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(strVal(args[0]).count(strVal(args[1])))))
  add("toLower", @[p("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).toLower()))
  add("toUpper", @[p("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).toUpper()))
  add("capitalize", @[p("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).capitalizeAscii()))
  add("strip", @[p("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).strip()))
  add("isEmptyOrWhitespace", @[p("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(strVal(args[0]).isEmptyOrWhitespace()))
  add("repeat", @[p("s", ttyString), p("n", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strutils.repeat(strVal(args[0]), int(intVal64(args[1])))))
  add("replace", @[p("s", ttyString), p("from", ttyString),
      p("to", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).replace(strVal(args[1]), strVal(args[2]))))
  add("indent", @[p("s", ttyString), p("n", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).indent(int(intVal64(args[1])))))
  add("unindent", @[p("s", ttyString), p("n", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).unindent(int(intVal64(args[1])))))
  add("align", @[p("s", ttyString), p("width", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).align(int(intVal64(args[1])))))
  add("center", @[p("s", ttyString), p("width", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strVal(args[0]).center(int(intVal64(args[1])))))
  add("delete", @[p("s", ttyString), p("first", ttyInt),
      p("last", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var s = strVal(args[0])
      s.delete(int(intVal64(args[1])) .. int(intVal64(args[2])))
      newStr(rt, s))

  add("split", @[p("s", ttyString), p("sep", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let parts = strVal(args[0]).split(strVal(args[1]))
      result = newArr(rt, parts.len)
      discard pushRoot(rt, result)
      for part in parts:
        let pv = newStr(rt, part)
        discard pushRoot(rt, pv)
        arrayPush(result, pv)
        discard popRoot(rt)
      discard popRoot(rt))

  proc scalarText(v: Value): string =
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

  # ttyAny (not ttyJson) so std/json's join wins by exact match when
  # both modules are imported (identical signatures would be ambiguous).
  add("join", @[p("parts", ttyAny), p("sep", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let sep = strVal(args[1])
      var parts: seq[string] = @[]
      if isArrayVal(args[0]):
        for i in 0 ..< arrLen(args[0]):
          parts.add(scalarText(arrElem(args[0], i)))
      newStr(rt, parts.join(sep)))

  add("join", @[p("s", ttyArray)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var parts: seq[string] = @[]
      if isArrayVal(args[0]):
        for i in 0 ..< arrLen(args[0]):
          let e = arrElem(args[0], i)
          if not isStringVal(e):
            raise newException(ValueError,
              "join() only works on arrays of strings")
          parts.add(strVal(e))
      newStr(rt, parts.join(", ")))

  template charCheck(name: string, pred: untyped) =
    add(name, @[p("s", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        let s = strVal(args[0])
        newBool(s.len == 1 and pred(s[0])))

  charCheck("isAlphaAscii", isAlphaAscii)
  charCheck("isDigit", isDigit)
  charCheck("isAlphaNumeric", isAlphaNumeric)
  charCheck("isSpaceAscii", isSpaceAscii)

  add("parseInt", @[p("s", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(parseInt(strVal(args[0])).int64))
  add("parseFloat", @[p("s", ttyString)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(parseFloat(strVal(args[0]))))
  add("parseBool", @[p("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(parseBool(strVal(args[0]))))
