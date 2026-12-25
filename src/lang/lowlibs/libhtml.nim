# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/html` — HTML parsing for dfkup.

import std/[strutils]
import pkg/openparser/html
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type HtmlBox = ref object
  doc: ref HtmlDocument

proc initHtml*(script: Script, module: Module, p: VmProcess) =


  add("parseHtml", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let d = parseHtml(strVal(args[0]))
      let r = new HtmlDocument
      r[] = d
      p.wrapForeign(rt, HtmlBox(doc: r)))

  add("htmlInnerText", @[paramDef("doc", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = unwrapForeign[HtmlBox](p, rt, args[0])
      newStr(rt, innerText(box.doc[])))
