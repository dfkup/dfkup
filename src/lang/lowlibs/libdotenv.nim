# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import std/json
import pkg/openparser/dotenv as opdotenv
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initDotenv*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("parseEnv", @[paramDef("s", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var obj = newObj(rt)
      discard pushRoot(rt, obj)
      for e in opdotenv.parseEnv(strVal(args[0])):
        let ev = newStr(rt, e.value)
        discard pushRoot(rt, ev)
        obj = objSet(rt, obj, e.key, ev)
        discard popRoot(rt)
      discard popRoot(rt)
      obj)

  add("envGet", @[paramDef("key", ttyString),
      paramDef("default", ttyString, emptyValue())], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let def = if argc > 1: strVal(args[1]) else: ""
      newStr(rt, opdotenv.get(strVal(args[0]), def)))

  add("envSet",
    @[paramDef("key", ttyString), paramDef("value", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      opdotenv.set(strVal(args[0]), strVal(args[1]))
      emptyValue())

  add("envHas", @[paramDef("key", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(opdotenv.has(strVal(args[0]))))

  add("envDel",
    @[paramDef("key", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      opdotenv.del(strVal(args[0]))
      emptyValue())
