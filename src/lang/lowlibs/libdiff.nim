# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/diff` — text diffing for dfkup.

import std/[strutils]
import pkg/openparser/diff
import pkg/openparser/diff/render
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initDiff*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("diffUnified",
    @[paramDef("a", ttyString), paramDef("b", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let d = diff(strVal(args[0]), strVal(args[1]))
      newStr(rt, renderUnified(d)))

  add("diffFile",
    @[paramDef("pathA", ttyString), paramDef("pathB", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let d = diffFile(strVal(args[0]), strVal(args[1]))
      newStr(rt, renderUnified(d)))

  add("sameText",
    @[paramDef("a", ttyString), paramDef("b", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(sameText(strVal(args[0]), strVal(args[1]))))

  add("diffStats",
    @[paramDef("a", ttyString), paramDef("b", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let st = diffStats(strVal(args[0]), strVal(args[1]))
      newStr(rt, "added=" & $st.added & " removed=" & $st.removed &
        " changed=" & $st.changed))

  add("diffSummary",
    @[paramDef("a", ttyString), paramDef("b", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let d = diff(strVal(args[0]), strVal(args[1]))
      newStr(rt, renderSummary(d)))
