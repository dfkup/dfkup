# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import std/[strutils, sequtils, json]
import pkg/vancode/interpreter/[chunk, sym, value]
import pkg/vancode/interpreter/stdlib/[syslib, utils]

proc initStrings*(script: Script, module: Module) =

  script.addProc(module, "contains", @[p("s", ttyString), p("sub", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).contains(strFlat(args[1]))))

  script.addProc(module, "startsWith", @[p("s", ttyString), p("prefix", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).startsWith(strFlat(args[1]))))

  script.addProc(module, "endsWith", @[p("s", ttyString), p("suffix", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).endsWith(strFlat(args[1]))))

  script.addProc(module, "find", @[p("s", ttyString), p("sub", ttyString),
      p("start", ttyInt, initValue(0.int64))], ttyInt,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).find(strFlat(args[1]), args[2].intVal.int).int64))

  script.addProc(module, "count", @[p("s", ttyString), p("sub", ttyString)], ttyInt,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).count(strFlat(args[1])).int64))

  script.addProc(module, "toLower", @[p("s", ttyString)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).toLower()))

  script.addProc(module, "toUpper", @[p("s", ttyString)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).toUpper()))

  script.addProc(module, "capitalize", @[p("s", ttyString)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).capitalizeAscii()))

  script.addProc(module, "strip", @[p("s", ttyString)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).strip()))

  script.addProc(module, "isEmptyOrWhitespace", @[p("s", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).isEmptyOrWhitespace()))

  script.addProc(module, "repeat", @[p("s", ttyString), p("n", ttyInt)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strutils.repeat(strFlat(args[0]), args[1].intVal.int)))

  script.addProc(module, "replace", @[p("s", ttyString), p("from", ttyString), p("to", ttyString)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).replace(strFlat(args[1]), strFlat(args[2]))))

  script.addProc(module, "indent", @[p("s", ttyString), p("n", ttyInt)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).indent(args[1].intVal.int)))

  script.addProc(module, "unindent", @[p("s", ttyString), p("n", ttyInt)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).unindent(args[1].intVal.int)))

  script.addProc(module, "align", @[p("s", ttyString), p("width", ttyInt)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).align(args[1].intVal.int)))

  script.addProc(module, "center", @[p("s", ttyString), p("width", ttyInt)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue(strFlat(args[0]).center(args[1].intVal.int)))

  script.addProc(module, "delete", @[p("s", ttyString), p("first", ttyInt),
      p("last", ttyInt)], ttyString,
    proc (args: StackView, argc: int): Value =
      var s = strFlat(args[0])
      s.delete(args[1].intVal.int .. args[2].intVal.int)
      result = initValue(s))

  script.addProc(module, "split", @[p("s", ttyString), p("sep", ttyString)], ttyJson,
    proc (args: StackView, argc: int): Value =
      let parts = strFlat(args[0]).split(strFlat(args[1]))
      var arr = newJArray()
      for p in parts:
        arr.add(newJString(p))
      result = initValue(arr))

  script.addProc(module, "join", @[p("parts", ttyJson), p("sep", ttyString)], ttyString,
    proc (args: StackView, argc: int): Value =
      result = initValue("")
      let sep = strFlat(args[1])
      let joiner = proc(v: JsonNode): string =
        case v.kind
        of JString: v.getStr()
        of JInt: $v.getInt()
        of JFloat: $v.getFloat()
        of JBool: $v.getBool()
        of JNull: "null"
        else: ""
      for i, v in args[0].jsonVal.elems:
        result = initValue(strFlat(result) & joiner(v))
        if i < args[0].jsonVal.elems.len - 1:
          result = initValue(strFlat(result) & sep))

  script.addProc(module, "join", @[p("s", ttyArray)], ttyString,
    proc (args: StackView, argc: int): Value =
      # joins an array of strings with ", "
      for vs in args[0].objectVal.fields:
        assert vs.refVal.typeId == tyString, "join() only works on arrays of strings"
      result = initvalue("")
      result = initValue(args[0].objectVal.fields.mapIt(strFlat(it.refVal)).join(", "))
  )

  script.addProc(module, "isAlphaAscii", @[p("s", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      let s = strFlat(args[0])
      result = initValue(s.len == 1 and s[0].isAlphaAscii()))

  script.addProc(module, "isDigit", @[p("s", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      let s = strFlat(args[0])
      result = initValue(s.len == 1 and s[0].isDigit()))

  script.addProc(module, "isAlphaNumeric", @[p("s", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      let s = strFlat(args[0])
      result = initValue(s.len == 1 and s[0].isAlphaNumeric()))

  script.addProc(module, "isSpaceAscii", @[p("s", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      let s = strFlat(args[0])
      result = initValue(s.len == 1 and s[0].isSpaceAscii()))

  script.addProc(module, "parseInt", @[p("s", ttyString)], ttyInt,
    proc (args: StackView, argc: int): Value =
      result = initValue(strutils.parseInt(strFlat(args[0])).int64))

  script.addProc(module, "parseFloat", @[p("s", ttyString)], ttyFloat,
    proc (args: StackView, argc: int): Value =
      result = initValue(strutils.parseFloat(strFlat(args[0]))))

  script.addProc(module, "parseBool", @[p("s", ttyString)], ttyBool,
    proc (args: StackView, argc: int): Value =
      result = initValue(strutils.parseBool(strFlat(args[0]))))
