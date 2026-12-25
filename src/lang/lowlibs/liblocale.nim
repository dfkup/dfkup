# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/locale` — gettext-based localization for dfkup.
##
## Wraps openparser/gettext: load `.mo`/`.po` catalogs and translate
## messages, with plural-form support.

import ../transformers
import std/[json, strutils, tables]
import pkg/openparser/gettext/[mo, po]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initLocale*(script: Script, module: Module, p: VmProcess) =


  add("openMo", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, openMoCatalog(strVal(args[0]))))

  add("closeMo", @[paramDef("cat", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var c = unwrapForeign[MoCatalog](p, rt, args[0])
      if c != nil:
        close(c)
      emptyValue())

  add("translateMo",
    @[paramDef("cat", ttyPointer), paramDef("msgid", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = unwrapForeign[MoCatalog](p, rt, args[0])
      newStr(rt, translate(c, strVal(args[1]))))

  add("ntranslateMo",
    @[paramDef("cat", ttyPointer), paramDef("singular", ttyString),
      paramDef("plural", ttyString), paramDef("n", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = unwrapForeign[MoCatalog](p, rt, args[0])
      let cc = compileMo(c)
      newStr(rt, ntranslate(cc, strVal(args[1]), strVal(args[2]),
        int(intVal64(args[3])))))

  add("pluralIndexMo",
    @[paramDef("cat", ttyPointer), paramDef("n", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = unwrapForeign[MoCatalog](p, rt, args[0])
      let cc = compileMo(c)
      newInt(int64(pluralIndex(cc, int(intVal64(args[1]))))))

  add("openPo", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, openPoCatalog(strVal(args[0]))))

  add("closePo", @[paramDef("cat", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = unwrapForeign[PoCatalog](p, rt, args[0])
      if c != nil:
        close(c)
      emptyValue())

  add("translatePo",
    @[paramDef("cat", ttyPointer), paramDef("msgid", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = unwrapForeign[PoCatalog](p, rt, args[0])
      let cc = compilePo(c)
      newStr(rt, translate(cc, strVal(args[1]))))

  add("ntranslatePo",
    @[paramDef("cat", ttyPointer), paramDef("singular", ttyString),
      paramDef("plural", ttyString), paramDef("n", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = unwrapForeign[PoCatalog](p, rt, args[0])
      let cc = compilePo(c)
      newStr(rt, ntranslate(cc, strVal(args[1]), strVal(args[2]),
        int(intVal64(args[3])))))

  add("poHeaders", @[paramDef("cat", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = unwrapForeign[PoCatalog](p, rt, args[0])
      var j = newObj(rt)
      discard pushRoot(rt, j)
      for k, v in parsePoHeaders(c):
        let vv = newStr(rt, v)
        discard pushRoot(rt, vv)
        j = objSet(rt, j, k, vv)
        discard popRoot(rt)
      discard popRoot(rt)
      j)
