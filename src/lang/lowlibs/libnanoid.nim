# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import pkg/openparser/nanoid
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  NanoIdBindError* = object of ValueError

proc initNanoId*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("nanoidAlphabet", @[], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, urlAlphabet))

  add("nanoid", @[
      paramDef("size", ttyInt, initValue(int64(defaultSize)))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let size = if argc > 0: int(intVal64(args[0]))
        else: defaultSize
      newStr(rt, nanoid(size)))

  add("nanoidNonSecure", @[
      paramDef("size", ttyInt, initValue(int64(defaultSize)))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let size = if argc > 0: int(intVal64(args[0]))
        else: defaultSize
      newStr(rt, nanoidNonSecure(size)))

  add("nanoidCustom", @[
      paramDef("alphabet", ttyString),
      paramDef("size", ttyInt, initValue(int64(defaultSize)))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let size = if argc > 1: int(intVal64(args[1]))
        else: defaultSize
      newStr(rt, customAlphabet(strVal(args[0]), size)))
