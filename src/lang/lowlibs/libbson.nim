# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import pkg/openparser/bson
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc bytesToString(b: seq[byte]): string =
  result = newString(b.len)
  if b.len > 0:
    copyMem(addr result[0], unsafeAddr b[0], b.len)

proc initBson*(script: Script, module: Module, p: VmProcess) =
  add("encodeBson", params = @[paramDef("data", ttyJson)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, bytesToString(
        encodeBson(valueToJson(rt, args[0])))))

  add("decodeBson", params = @[paramDef("s", ttyString)],
    returnTy = ttyJson,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let s = strVal(args[0])
      result = jsonToValue(rt, decodeBson(toOpenArrayByte(s, 0, s.high))))
