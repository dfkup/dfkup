# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/date` — date and time utilities for dfkup.
##
## Built on Nim's `std/times`: a `date` value is an `int64` epoch
## timestamp (seconds since 1970-01-01 00:00:00 UTC).

import ../transformers
import std/[strutils, times]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc toTime(t: int64): Time =
  fromUnix(t)

proc toDt(t: int64): DateTime =
  toTime(t).inZone(local())

proc initDate*(script: Script, module: Module, p: VmProcess) =


  #
  # Now
  #

  add("now", @[], ttyInt, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getTime().toUnix())
  )

  add("nowMs", @[], ttyInt, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(getTime().toUnixFloat() * 1000.0))
  )

  add("epochTime", @[], ttyFloat, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getTime().toUnixFloat())
  )

  #
  # Construction
  #

  add("dateTime",
    @[paramDef("year", ttyInt), paramDef("month", ttyInt),
      paramDef("day", ttyInt),
      paramDef("hour", ttyInt, initValue(0)),
      paramDef("minute", ttyInt, initValue(0)),
      paramDef("second", ttyInt, initValue(0))], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let y = int(intVal64(args[0]))
      let m = int(intVal64(args[1]))
      let d = int(intVal64(args[2]))
      let h = int(intVal64(args[3]))
      let mi = int(intVal64(args[4]))
      let s = int(intVal64(args[5]))
      let dt = dateTime(y, Month(m), d, h, mi, s, zone = local())
      result = initValue(dt.toTime().toUnix())
  )

  #
  # Formatting / parsing
  #

  add("format",
    @[paramDef("t", ttyInt),
      paramDef("fmt", ttyString, newStr(p.session.rt, "yyyy-MM-dd HH:mm:ss"))],
    ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let t = intVal64(args[0])
      let fmt = strVal(args[1])
      result = newStr(rt, toTime(t).format(fmt, local()))
  )

  add("formatUtc",
    @[paramDef("t", ttyInt),
      paramDef("fmt", ttyString, newStr(p.session.rt, "yyyy-MM-dd HH:mm:ss"))],
    ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let t = intVal64(args[0])
      let fmt = strVal(args[1])
      result = newStr(rt, toTime(t).format(fmt, utc()))
  )

  add("toIso", @[paramDef("t", ttyInt)], ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, toTime(intVal64(args[0])).format("yyyy-MM-dd'T'HH:mm:ss", utc()) & "Z")
  )

  add("parse",
    @[paramDef("s", ttyString), paramDef("fmt", ttyString)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let s = strVal(args[0])
      let fmt = strVal(args[1])
      let dt = parse(s, fmt, local())
      result = initValue(dt.toTime().toUnix())
  )

  add("parseUtc",
    @[paramDef("s", ttyString), paramDef("fmt", ttyString)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let s = strVal(args[0])
      let fmt = strVal(args[1])
      let dt = parse(s, fmt, utc())
      result = initValue(dt.toTime().toUnix())
  )

  #
  # Components (local time)
  #

  add("year", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).year))
  )

  add("month", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).month.ord))
  )

  add("day", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).monthday))
  )

  add("hour", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).hour))
  )

  add("minute", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).minute))
  )

  add("second", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).second))
  )

  add("weekday", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).weekday.ord))
  )

  add("yearday", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(toDt(intVal64(args[0])).yearday))
  )

  add("monthName", @[paramDef("t", ttyInt)], ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $toDt(intVal64(args[0])).month)
  )

  add("weekdayName", @[paramDef("t", ttyInt)], ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $toDt(intVal64(args[0])).weekday)
  )

  #
  # Predicates / helpers
  #

  add("isLeapYear", @[paramDef("year", ttyInt)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(isLeapYear(int(intVal64(args[0]))))
  )

  add("daysInMonth",
    @[paramDef("year", ttyInt), paramDef("month", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(getDaysInMonth(Month(int(intVal64(args[1]))),
        int(intVal64(args[0])))))
  )

  add("startOfDay", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let dt = toDt(intVal64(args[0]))
      let s = dateTime(dt.year, dt.month, dt.monthday, 0, 0, 0, zone = local())
      result = initValue(s.toTime().toUnix())
  )

  add("startOfMonth", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let dt = toDt(intVal64(args[0]))
      let s = dateTime(dt.year, dt.month, 1, 0, 0, 0, zone = local())
      result = initValue(s.toTime().toUnix())
  )

  add("startOfYear", @[paramDef("t", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let dt = toDt(intVal64(args[0]))
      let s = dateTime(dt.year, mJan, 1, 0, 0, 0, zone = local())
      result = initValue(s.toTime().toUnix())
  )

  #
  # Arithmetic
  #

  add("addSeconds",
    @[paramDef("t", ttyInt), paramDef("n", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(intVal64(args[0]) + intVal64(args[1]))
  )

  add("addMinutes",
    @[paramDef("t", ttyInt), paramDef("n", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(intVal64(args[0]) + intVal64(args[1]) * 60)
  )

  add("addHours",
    @[paramDef("t", ttyInt), paramDef("n", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(intVal64(args[0]) + intVal64(args[1]) * 3600)
  )

  add("addDays",
    @[paramDef("t", ttyInt), paramDef("n", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(intVal64(args[0]) + intVal64(args[1]) * 86400)
  )

  add("addMonths",
    @[paramDef("t", ttyInt), paramDef("n", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let dt = toDt(intVal64(args[0]))
      let ti = initTimeInterval(months = int(intVal64(args[1])))
      let ndt = dt + ti
      result = initValue(ndt.toTime().toUnix())
  )

  add("addYears",
    @[paramDef("t", ttyInt), paramDef("n", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let dt = toDt(intVal64(args[0]))
      let ti = initTimeInterval(years = int(intVal64(args[1])))
      let ndt = dt + ti
      result = initValue(ndt.toTime().toUnix())
  )

  add("diff",
    @[paramDef("a", ttyInt), paramDef("b", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(intVal64(args[0]) - intVal64(args[1]))
  )

  add("diffDays",
    @[paramDef("a", ttyInt), paramDef("b", ttyInt)], ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue((intVal64(args[0]) - intVal64(args[1])) div 86400)
  )
