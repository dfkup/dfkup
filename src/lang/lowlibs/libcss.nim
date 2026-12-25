# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[json, sequtils, strutils]
import pkg/openparser/css
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  CssBox = ref object
    sheet: CssStyleSheet

var cssDataCache {.global.}: CssData
var cssDataReady {.global.}: bool

proc getCssData(): CssData =
  if not cssDataReady:
    cssDataCache = loadCssData()
    cssDataReady = true
  result = cssDataCache

proc getSheet(p: VmProcess, rt: Runtime, v: Value): CssStyleSheet =
  let box = unwrapForeign[CssBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a CSS stylesheet")
  box.sheet

proc selectorText(node: CssNode): string =
  node.selectors.mapIt(toString(it)).join(", ")

proc validateSheet(sheet: CssStyleSheet): JsonNode =
  let data = getCssData()
  var total = 0
  var invalid = 0
  var errors = newJArray()
  for node in sheet.nodes:
    case node.kind
    of cssRuleSet:
      let sel = selectorText(node)
      let res = validateRuleSet(data, node)
      total += node.declarations.len
      if not res.valid:
        invalid += res.errors.len
        for e in res.errors:
          var err = newJObject()
          err["selector"] = %sel
          err["property"] = %e.property
          err["value"] = %e.value
          err["message"] = %e.message
          errors.add(err)
    of cssAtRule:
      let res = validateAtRule(data, node)
      if not res.valid:
        for e in res.errors:
          var err = newJObject()
          err["selector"] = %"@"
          err["property"] = %e.property
          err["value"] = %e.value
          err["message"] = %e.message
          errors.add(err)
        invalid += res.errors.len
    else: discard
  result = newJObject()
  result["total"] = %total
  result["invalid"] = %invalid
  result["valid"] = %(invalid == 0)
  result["errors"] = errors

proc initCss*(script: Script, module: Module, p: VmProcess) =


  add("parseCss", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, CssBox(sheet: parseCss(strVal(args[0])))))

  add("parseCssFile", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, CssBox(sheet: parseCss(readFile(strVal(args[0]))))))

  add("getCss", @[paramDef("sheet", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $p.getSheet(rt, args[0])))

  add("ruleCount", @[paramDef("sheet", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(p.getSheet(rt, args[0]).nodes.len)))

  add("selectors", @[paramDef("sheet", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var arr = newJArray()
      for node in p.getSheet(rt, args[0]).nodes:
        if node.kind == cssRuleSet:
          arr.add(%selectorText(node))
      jsonToValue(rt, arr))

  add("cssValidate", @[paramDef("sheet", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, validateSheet(p.getSheet(rt, args[0]))))
