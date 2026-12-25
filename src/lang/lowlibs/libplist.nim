# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/plist` — Apple property list (XML/binary) parsing for dfkup.

import std/[strutils]
import pkg/openparser/plist
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initPlist*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("parsePlist", @[paramDef("s", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, parsePlist(strVal(args[0]))))

  add("parsePlistFile", @[paramDef("path", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, parsePlistFile(strVal(args[0]))))

  add("parseXmlPlist", @[paramDef("s", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, parseXmlPlist(strVal(args[0]))))

  add("parseXmlPlistFile", @[paramDef("path", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, parseXmlPlistFile(strVal(args[0]))))

  add("toXmlPlist", @[paramDef("node", ttyJson)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, toXmlPlist(valueToJson(rt, args[0]))))
