# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/test` - minimal test runner.
##
##   ```kup
##   import "std/test"
##
##   fn checkAdds() =
##     assert 1 + 1 == 2
##     isEqual(1 + 1, 2)
##
##   test("adds", checkAdds)
##   ```
##
## Each `test` runs its body immediately and prints `[ok] <name>` or
## `[failed] <name>` with the failure message indented below it. Bodies
## take no arguments; a body that raises fails its case but never aborts
## the run. `testReport()` prints the `pass N/M tests` summary and raises
## when anything failed - `dfkup test` calls it automatically after each
## file, `dfkup run` leaves it to the script.

import ../transformers
import std/[os, strutils, tables, terminal]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

var testPassCount = 0
var testFailCount = 0
var testFailedNames: seq[string] = @[]

const
  ansiReset = "\e[0m"
  ansiGreen = "\e[32m"
  ansiRed = "\e[31m"

proc useColor(): bool =
  ## Colors on TTYs only (plain on pipes), honoring NO_COLOR/TERM.
  isatty(stdout) and getEnv("NO_COLOR") == "" and getEnv("TERM") != "dumb"

proc paint(s, code: string): string =
  if useColor():
    code & s & ansiReset
  else:
    s

proc valuesEqual(rt: Runtime, a, b: Value): bool =
  ## Deep structural equality. `nil` equals only `nil`; numeric types
  ## compare strictly (no int/float mixing, matching `==`); arrays compare
  ## element-wise; objects compare by key, order-insensitive. Anything
  ## exotic (pointers, coroutines, foreign handles) is never equal.
  if isNull(a) or isNull(b):
    return isNull(a) and isNull(b)
  if isBool(a) and isBool(b):
    return asBool(a) == asBool(b)
  if isInt32(a) and isInt32(b):
    return asInt32(a) == asInt32(b)
  if isNumberVal(a) and isNumberVal(b):
    # Mixed int/float compare numerically (script `==` semantics):
    # backend number ops produce doubles for int arithmetic, so a
    # computed 2 must equal the literal 2 here.
    return floatVal64(a) == floatVal64(b)
  if isStringVal(a) and isStringVal(b):
    return strVal(a) == strVal(b)
  if isArrayVal(a) and isArrayVal(b):
    if arrLen(a) != arrLen(b):
      return false
    for i in 0 ..< arrLen(a):
      if not valuesEqual(rt, arrElem(a, i), arrElem(b, i)):
        return false
    return true
  if isObjectVal(a) and isObjectVal(b):
    let aKeys = objKeys(rt, a)
    if aKeys.len != objKeys(rt, b).len:
      return false
    for key in aKeys:
      let (av, aok) = objGetOwn(rt, a, key)
      let (bv, bok) = objGetOwn(rt, b, key)
      if not aok or not bok or not valuesEqual(rt, av, bv):
        return false
    return true
  if isFunctionVal(a) and isFunctionVal(b):
    return bitsOf(a) == bitsOf(b)
  false

proc asNumber(rt: Runtime, v: Value, fname: string): float64 =
  ## Int/float operand for the comparison matchers (mixed int/float
  ## promotes); anything else is a type error.
  if isEmpty(v) or isNull(v):
    raise newException(ValueError, fname & ": expected a number, got nil")
  if isInt32(v):
    float64(asInt32(v))
  elif isDouble(v):
    asDouble(v)
  else:
    raise newException(ValueError,
      fname & ": expected a number, got " & displayValue(rt, v))

proc runTestBody(p: VmProcess, rt: Runtime, body: Value): string =
  ## Execute one test body synchronously and return "" on success or the
  ## failure message. Bodies run as reentrant script calls on the host
  ## session (same mechanism as the `http` server callbacks).
  discard rt
  if not isFunctionVal(body):
    raise newException(ValueError, "test: body must be a function")
  try:
    discard p.callScript(body, [])
  except CatchableError as e:
    return e.msg
  ""

proc initTest*(script: Script, module: Module, p: VmProcess) =


  add("test",
    @[paramDef("name", ttyString), paramDef("body", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let tname = strVal(args[0])
      let msg = p.runTestBody(rt, args[1])
      if msg.len == 0:
        inc testPassCount
        echo paint("[ok]", ansiGreen) & " " & tname
      else:
        inc testFailCount
        testFailedNames.add(tname)
        echo paint("[failed]", ansiRed) & " " & tname
        for line in msg.splitLines():
          echo "  " & line
      emptyValue())

  add("testReport", @[], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      discard rt
      let total = testPassCount + testFailCount
      if total == 0:
        echo "no tests found"
      elif testFailCount == 0:
        echo paint("pass " & $testPassCount & "/" & $total & " tests",
          ansiGreen)
      else:
        echo paint("fail " & $testPassCount & "/" & $total & " tests: " &
          testFailedNames.join(", "), ansiRed)
      let failed = testFailCount
      let passed = testPassCount
      let names = testFailedNames
      testPassCount = 0
      testFailCount = 0
      testFailedNames = @[]
      if failed > 0:
        raise newException(ValueError, "test run failed (" &
          $passed & " passed, " & $failed & " failed): " &
          names.join(", "))
      emptyValue())

  proc numCheck(opName, symbol: string,
      cmp: proc(a, b: float64): bool {.closure.}) =
    add(opName,
      @[paramDef("a", ttyAny), paramDef("b", ttyAny)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        let a = asNumber(rt, args[0], opName)
        let b = asNumber(rt, args[1], opName)
        if not cmp(a, b):
          raise newException(ValueError, opName & " failed: expected " &
            displayValue(rt, args[0]) & " " & symbol & " " &
            displayValue(rt, args[1]))
        emptyValue())

  numCheck("isLessThan", "<", proc(a, b: float64): bool = a < b)
  numCheck("isGreaterThan", ">", proc(a, b: float64): bool = a > b)
  numCheck("isLessOrEqual", "<=", proc(a, b: float64): bool = a <= b)
  numCheck("isGreaterOrEqual", ">=", proc(a, b: float64): bool = a >= b)

  add("isEqual",
    @[paramDef("a", ttyAny), paramDef("b", ttyAny)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if not valuesEqual(rt, args[0], args[1]):
        raise newException(ValueError, "isEqual failed: expected " &
          displayValue(rt, args[1]) & ", got " &
          displayValue(rt, args[0]))
      emptyValue())

  add("isNotEqual",
    @[paramDef("a", ttyAny), paramDef("b", ttyAny)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if valuesEqual(rt, args[0], args[1]):
        raise newException(ValueError,
          "isNotEqual failed: both are " & displayValue(rt, args[0]))
      emptyValue())

  add("isTrue", @[paramDef("x", ttyAny)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if not isBool(args[0]):
        raise newException(ValueError,
          "isTrue failed: expected bool, got " & displayValue(rt, args[0]))
      if not asBool(args[0]):
        raise newException(ValueError, "isTrue failed: got false")
      emptyValue())

  add("isFalse", @[paramDef("x", ttyAny)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if not isBool(args[0]):
        raise newException(ValueError,
          "isFalse failed: expected bool, got " & displayValue(rt, args[0]))
      if asBool(args[0]):
        raise newException(ValueError, "isFalse failed: got true")
      emptyValue())

  add("isNil", @[paramDef("x", ttyAny)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if not isNull(args[0]) and not isEmpty(args[0]):
        raise newException(ValueError,
          "isNil failed: got " & displayValue(rt, args[0]))
      emptyValue())
