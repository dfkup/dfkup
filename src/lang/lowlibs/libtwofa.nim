# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[strutils]
import pkg/twofa
import pkg/twofa/[otp, base32]
import pkg/nimcypher/utils as cryptoUtils
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  TotpBox = ref object
    totp: TOTP
  HotpBox = ref object
    hotp: HOTP

proc wrapTotp(p: VmProcess, rt: Runtime, t: sink TOTP): Value =
  p.wrapForeign(rt, TotpBox(totp: ensureMove(t)))

proc wrapHotp(p: VmProcess, rt: Runtime, h: sink HOTP): Value =
  p.wrapForeign(rt, HotpBox(hotp: ensureMove(h)))

proc getTotp(p: VmProcess, rt: Runtime, v: Value): var TOTP =
  let box = unwrapForeign[TotpBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a TOTP value")
  box.totp

proc getHotp(p: VmProcess, rt: Runtime, v: Value): var HOTP =
  let box = unwrapForeign[HotpBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a HOTP value")
  box.hotp

proc parseAlgo(s: string): OTPAlgorithm =
  case s.toUpperAscii()
  of "SHA512", "SHA-512": algSHA512
  else: algSHA1

proc padCode(code: int, digits: int): string =
  result = $code
  while result.len < digits:
    result = "0" & result

proc initTwofa*(script: Script, module: Module, p: VmProcess) =


  add("genSecret", @[
      paramDef("nbytes", ttyInt, initValue(20'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var raw = newStringOfCap(intVal64(args[0]).int)
      var produced = 0
      while produced < intVal64(args[0]).int:
        let rnd = cryptoUtils.randomBytes[32]()
        for b in rnd:
          if produced >= intVal64(args[0]).int: break
          raw.add(char(b))
          inc produced
      result = newStr(rt, base32.encode(raw, false).toUpperAscii()))

  add("newTotp", @[paramDef("secret", ttyString),
      paramDef("issuer", ttyString, newStr(p.session.rt, "")),
      paramDef("account", ttyString, newStr(p.session.rt, "")),
      paramDef("digits", ttyInt, initValue(6'i64)),
      paramDef("interval", ttyInt, initValue(30'i64)),
      paramDef("algo", ttyString, newStr(p.session.rt, "SHA1"))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapTotp(rt, initTotp(strVal(args[0]),
        digits = intVal64(args[3]).int.OTPDigits,
        interval = intVal64(args[4]).int,
        algorithm = parseAlgo(strVal(args[5])),
        issuer = strVal(args[1]),
        accountName = strVal(args[2]))))

  add("totpNow", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, padCode(p.getTotp(rt, args[0]).now(), p.getTotp(rt, args[0]).digits.int)))

  add("totpAt", @[paramDef("h", ttyPointer),
      paramDef("timestamp", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, padCode(p.getTotp(rt, args[0]).at(intVal64(args[1]).int),
        p.getTotp(rt, args[0]).digits.int)))

  add("totpVerify", @[paramDef("h", ttyPointer),
      paramDef("code", ttyString),
      paramDef("timestamp", ttyInt, initValue(0'i64)),
      paramDef("window", ttyInt, initValue(1'i64))], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newBool(p.getTotp(rt, args[0]).verify(parseInt(strVal(args[1])),
        intVal64(args[2]).int, intVal64(args[3]).int)))

  add("totpUri", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $p.getTotp(rt, args[0]).provisioningUri()))

  add("totpQrSvg", @[paramDef("h", ttyPointer),
      paramDef("scale", ttyInt, initValue(8'i64)),
      paramDef("border", ttyInt, initValue(4'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let uri: AuthURI = p.getTotp(rt, args[0]).provisioningUri()
      result = newStr(rt, uri.getQr(scale = intVal64(args[1]).int,
        border = intVal64(args[2]).int)))

  add("newHotp", @[paramDef("secret", ttyString),
      paramDef("counter", ttyInt, initValue(0'i64)),
      paramDef("issuer", ttyString, newStr(p.session.rt, "")),
      paramDef("account", ttyString, newStr(p.session.rt, "")),
      paramDef("digits", ttyInt, initValue(6'i64)),
      paramDef("algo", ttyString, newStr(p.session.rt, "SHA1"))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapHotp(rt, initHotp(strVal(args[0]),
        digits = intVal64(args[4]).int.OTPDigits,
        algorithm = parseAlgo(strVal(args[5])),
        issuer = strVal(args[2]),
        accountName = strVal(args[3]),
        counter = intVal64(args[1]).int)))

  add("hotpAt", @[paramDef("h", ttyPointer),
      paramDef("counter", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, padCode(p.getHotp(rt, args[0]).at(intVal64(args[1]).int),
        p.getHotp(rt, args[0]).digits.int)))

  add("hotpNext", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let d = p.getHotp(rt, args[0]).digits.int
      result = newStr(rt, padCode(p.getHotp(rt, args[0]).next(), d)))

  add("hotpVerify", @[paramDef("h", ttyPointer),
      paramDef("code", ttyString),
      paramDef("counter", ttyInt, initValue(0'i64))], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newBool(p.getHotp(rt, args[0]).verify(parseInt(strVal(args[1])),
        intVal64(args[2]).int)))

  add("hotpUri", @[paramDef("h", ttyPointer),
      paramDef("counter", ttyInt, initValue(0'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $p.getHotp(rt, args[0]).provisioningUri(intVal64(args[1]).int)))

  add("genTotpUri", @[paramDef("secret", ttyString),
      paramDef("label", ttyString),
      paramDef("issuer", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, genTotpUri(strVal(args[0]), strVal(args[1]),
        strVal(args[2]))))

  add("genHotpUri", @[paramDef("secret", ttyString),
      paramDef("label", ttyString),
      paramDef("issuer", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, genHotpUri(strVal(args[0]), strVal(args[1]),
        strVal(args[2]))))
