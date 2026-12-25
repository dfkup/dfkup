# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/vcard` — vCard 3.0/4.0 parsing and generation for dfkup.

import ../transformers
import std/[strutils, options]
import pkg/openparser/vcard
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc asVCard(p: VmProcess, rt: Runtime, v: Value): VCard =
  let c = unwrapForeign[VCard](p, rt, v)
  if c == nil:
    raise newException(ValueError, "expected a vCard value")
  c

proc initVcard*(script: Script, module: Module, p: VmProcess) =


  add("parseVCard", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, parseVCard(strVal(args[0]))))

  add("toVCard", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $p.asVCard(rt, args[0])))

  add("vcardFn", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.asVCard(rt, args[0]).fn))

  add("vcardVersion", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $p.asVCard(rt, args[0]).version))

  add("vcardEmails", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var parts: seq[string]
      for e in p.asVCard(rt, args[0]).emails: parts.add(e.value)
      newStr(rt, parts.join(",")))

  add("vcardTels", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var parts: seq[string]
      for t in p.asVCard(rt, args[0]).tels: parts.add(t.value)
      newStr(rt, parts.join(",")))

  add("vcardOrg", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.asVCard(rt, args[0])
      if c.org.isSome:
        newStr(rt, c.org.get.name)
      else:
        newStr(rt, ""))

  add("vcardUid", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.asVCard(rt, args[0])
      if c.uid.isSome:
        newStr(rt, c.uid.get)
      else:
        newStr(rt, ""))

  add("vcardBday", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.asVCard(rt, args[0])
      if c.bday.isSome:
        newStr(rt, c.bday.get.value)
      else:
        newStr(rt, ""))

  add("vcardNote", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.asVCard(rt, args[0])
      if c.note.isSome:
        newStr(rt, c.note.get)
      else:
        newStr(rt, ""))

  add("vcardCategories", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.asVCard(rt, args[0]).categories.join(",")))

  add("vcardUrls", @[paramDef("card", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var parts: seq[string]
      for u in p.asVCard(rt, args[0]).urls: parts.add(u.value)
      newStr(rt, parts.join(",")))

  add("isVCardDate", @[paramDef("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isVCardDate(strVal(args[0]))))

  add("isVCardDateTime", @[paramDef("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isVCardDateTime(strVal(args[0]))))

  add("escapeVCardText", @[paramDef("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, escapeVCardText(strVal(args[0]))))

  add("unescapeVCardText", @[paramDef("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, unescapeVCardText(strVal(args[0]))))
