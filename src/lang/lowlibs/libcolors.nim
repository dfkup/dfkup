# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import pkg/openparser/colors
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  ColorBox = ref object
    c: Color

proc getColor(p: VmProcess, rt: Runtime, v: Value): Color =
  let box = unwrapForeign[ColorBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a color value")
  box.c

proc initColors*(script: Script, module: Module, p: VmProcess) =


  add("parseColor", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, ColorBox(c: parseColor(strVal(args[0])))))

  add("isValidColor", @[paramDef("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      try:
        discard parseColor(strVal(args[0]))
        newBool(true)
      except ParserColorError:
        newBool(false))

  add("toHex", @[paramDef("c", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getColor(rt, args[0]).toHex()))

  add("toRgb", @[paramDef("c", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getColor(rt, args[0]).toRgbString()))

  add("toHsl", @[paramDef("c", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getColor(rt, args[0]).toHslString()))

  add("toName", @[paramDef("c", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getColor(rt, args[0]).toName()))

  add("red", @[paramDef("c", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(p.getColor(rt, args[0]).toRgb().r)))

  add("green", @[paramDef("c", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(p.getColor(rt, args[0]).toRgb().g)))

  add("blue", @[paramDef("c", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(p.getColor(rt, args[0]).toRgb().b)))

  add("alpha", @[paramDef("c", ttyPointer)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(p.getColor(rt, args[0]).a))
