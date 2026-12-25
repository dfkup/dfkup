# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import std/[cmdline, parseopt]
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initCliLib*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("paramCount", @[], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(paramCount())))

  add("paramStr", @[paramDef("n", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, paramStr(int(intVal64(args[0])))))

  add("commandLineArgs", @[], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newArr(rt, paramCount())
      discard pushRoot(rt, result)
      for i in 1 .. paramCount():
        let av = newStr(rt, paramStr(i))
        discard pushRoot(rt, av)
        arrayPush(result, av)
        discard popRoot(rt)
      discard popRoot(rt))

  add("parseOpt", @[], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var positional = newArr(rt)
      var options = newObj(rt)
      discard pushRoot(rt, positional)
      discard pushRoot(rt, options)
      var p2 = initOptParser()
      for kind, key, val in getopt(p2):
        case kind
        of cmdEnd: break
        of cmdArgument:
          let kv = newStr(rt, key)
          discard pushRoot(rt, kv)
          arrayPush(positional, kv)
          discard popRoot(rt)
        of cmdLongOption:
          let ov = newStr(rt, val)
          discard pushRoot(rt, ov)
          options = objSet(rt, options, key, ov)
          discard popRoot(rt)
          discard pushRoot(rt, options)
        of cmdShortOption:
          let ov = newStr(rt, val)
          discard pushRoot(rt, ov)
          options = objSet(rt, options, $key, ov)
          discard popRoot(rt)
          discard pushRoot(rt, options)
      var resultObj = newObj(rt)
      discard pushRoot(rt, resultObj)
      discard pushRoot(rt, positional)
      resultObj = objSet(rt, resultObj, "args", positional)
      discard popRoot(rt)
      discard pushRoot(rt, resultObj)
      discard pushRoot(rt, options)
      resultObj = objSet(rt, resultObj, "opts", options)
      discard popRoot(rt)
      discard popRoot(rt)
      discard popRoot(rt)
      discard popRoot(rt)
      resultObj)
