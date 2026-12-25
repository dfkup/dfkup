# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/fuzzy` — fuzzy string matching for dfkup.

import ../transformers
import std/[json, strutils]
import pkg/openparser/fuzzy
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initFuzzy*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("fuzzyScore",
    @[paramDef("query", ttyString), paramDef("candidate", ttyString)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let r = fuzzyScore(strVal(args[0]), strVal(args[1]))
      newFloat(float64(r.score)))

  add("fuzzyMatched",
    @[paramDef("query", ttyString), paramDef("candidate", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let r = fuzzyScore(strVal(args[0]), strVal(args[1]))
      newBool(r.matched))

  add("fuzzyPositions",
    @[paramDef("query", ttyString), paramDef("candidate", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let r = fuzzyScore(strVal(args[0]), strVal(args[1]))
      var parts: seq[string]
      for pos in r.positions: parts.add($pos)
      newStr(rt, parts.join(",")))

  add("fuzzySearch",
    @[paramDef("query", ttyString), paramDef("candidates", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let query = strVal(args[0])
      let cands = strVal(args[1]).splitLines()
      let res = fuzzySearch(query, cands)
      var arr = newJArray()
      for m in res:
        var o = newJObject()
        o["text"] = %m.text
        o["score"] = %float64(m.score)
        var pos = newJArray()
        for pos2 in m.positions: pos.add(%pos2)
        o["positions"] = pos
        arr.add(o)
      jsonToValue(rt, arr))
