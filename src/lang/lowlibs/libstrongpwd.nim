# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import std/[json]
import ../transformers
import pkg/blackpaper
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  PwdDictBox = ref object
    dict: PasswordStrengthDictionary

proc resultToJson(r: PasswordStrengthResult): JsonNode =
  result = newJObject()
  result["strength"] = %($r.strength)
  result["score"] = %(r.score)
  result["reason"] = %($r.reason)

proc getDict(p: VmProcess, rt: Runtime, v: Value): PasswordStrengthDictionary =
  let box = unwrapForeign[PwdDictBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a password dictionary")
  box.dict

proc seqFromValue(v: Value): seq[string] =
  result = @[]
  if isArrayVal(v):
    for i in 0 ..< arrLen(v):
      result.add(strVal(arrElem(v, i)))

proc initStrongpwd*(script: Script, module: Module, p: VmProcess) =


  add("checkPassword", @[paramDef("pw", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, resultToJson(passwordStrength(strVal(args[0])))))

  add("checkPasswordWithWords", @[paramDef("pw", ttyString),
      paramDef("words", ttyJson)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let words = seqFromValue(args[1])
      jsonToValue(rt, resultToJson(passwordStrength(strVal(args[0]), words))))

  add("newPwdDict", @[paramDef("words", ttyJson)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, PwdDictBox(
        dict: preparePasswordStrengthDictionary(seqFromValue(args[0])))))

  add("pwdDictAdd", @[paramDef("dict", ttyPointer),
      paramDef("words", ttyJson)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getDict(rt, args[0]).addToDictionary(seqFromValue(args[1]))
      emptyValue())

  add("checkPasswordWithDict", @[paramDef("pw", ttyString),
      paramDef("dict", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, resultToJson(passwordStrength(strVal(args[0]),
        p.getDict(rt, args[1])))))

  add("pwdStrength", @[paramDef("pw", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $passwordStrength(strVal(args[0])).strength))

  add("pwdScore", @[paramDef("pw", ttyString)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(passwordStrength(strVal(args[0])).score.float64))
