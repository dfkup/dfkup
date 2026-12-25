# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[json, options]
import pkg/openparser/ical
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc getCal(p: VmProcess, rt: Runtime, v: Value): IcalCalendar =
  let cal = unwrapForeign[IcalCalendar](p, rt, v)
  if cal == nil:
    raise newException(ValueError, "expected an iCalendar value")
  cal

proc optStr(o: Option[string]): JsonNode =
  if o.isSome: %(o.get()) else: newJNull()

proc optDt(o: Option[IcalDt]): JsonNode =
  if o.isSome: %(writeIcalDt(o.get())) else: newJNull()

proc eventToJson(e: IcalEvent): JsonNode =
  result = newJObject()
  result["uid"] = %(e.uid)
  result["summary"] = optStr(e.summary)
  result["description"] = optStr(e.description)
  result["location"] = optStr(e.location)
  result["status"] = optStr(e.status)
  result["url"] = optStr(e.url)
  result["rrule"] = optStr(e.rrule)
  result["dtstart"] = optDt(e.dtStart)
  result["dtend"] = optDt(e.dtEnd)
  var cats = newJArray()
  for c in e.categories: cats.add(%c)
  result["categories"] = cats

proc eventsOf(cal: IcalCalendar): seq[IcalEvent] =
  for comp in cal.components:
    if comp.kind == cckEvent:
      result.add(comp.event)

proc initIcal*(script: Script, module: Module, p: VmProcess) =


  add("parseIcal", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, parseIcal(strVal(args[0]))))

  add("parseIcalFile", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, parseIcal(readFile(strVal(args[0])))))

  add("calendarInfo", @[paramDef("cal", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let cal = p.getCal(rt, args[0])
      var info = newJObject()
      info["prodId"] = optStr(cal.prodId)
      info["version"] = optStr(cal.version)
      info["eventCount"] = %(eventsOf(cal).len)
      jsonToValue(rt, info))

  add("events", @[paramDef("cal", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var arr = newJArray()
      for e in eventsOf(p.getCal(rt, args[0])):
        arr.add(eventToJson(e))
      jsonToValue(rt, arr))

  add("eventCount", @[paramDef("cal", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(eventsOf(p.getCal(rt, args[0])).len)))

  add("toIcal", @[paramDef("cal", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, toIcal(p.getCal(rt, args[0]))))
