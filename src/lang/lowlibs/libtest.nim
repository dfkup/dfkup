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

import std/[os, strutils, tables, terminal]
import pkg/openparser/json
import pkg/vancode/interpreter/[chunk, sym, value]
import pkg/vancode/interpreter/stdlib/[syslib, utils]
import pkg/vancode/interpreter/vm
import pkg/vancode/interpreter/jit/compiler_bridge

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

proc valuesEqual(a, b: Value): bool =
  ## Deep structural equality. `nil` equals only `nil`; numeric types
  ## compare strictly (no int/float mixing, matching `==`); arrays compare
  ## element-wise; objects compare by key, order-insensitive. Anything
  ## exotic (pointers, coroutines, foreign handles) is never equal.
  if a == nil or b == nil:
    return a == nil and b == nil
  if a.typeId != b.typeId:
    return false
  case a.typeId
  of tyNil:
    true
  of tyBool:
    a.boolVal == b.boolVal
  of tyInt:
    a.intVal == b.intVal
  of tyFloat:
    a.floatVal == b.floatVal
  of tyString:
    if a.stringVal == nil or b.stringVal == nil:
      return a.stringVal == nil and b.stringVal == nil
    a.stringVal[] == b.stringVal[]
  of tyJsonStorage:
    if a.jsonVal == nil or b.jsonVal == nil:
      return a.jsonVal == nil and b.jsonVal == nil
    a.jsonVal == b.jsonVal
  of tyArrayObject:
    if a.objectVal == nil or b.objectVal == nil:
      return a.objectVal == nil and b.objectVal == nil
    if a.objectVal.fields.len != b.objectVal.fields.len:
      return false
    for i in 0 ..< a.objectVal.fields.len:
      if not valuesEqual(a.objectVal.fields[i].toValue,
          b.objectVal.fields[i].toValue):
        return false
    true
  of tyObjectStorage:
    if a.objectVal == nil or b.objectVal == nil:
      return a.objectVal == nil and b.objectVal == nil
    if a.objectVal.keys.len != b.objectVal.keys.len:
      return false
    for i, key in a.objectVal.keys:
      let j = b.objectVal.keys.find(key)
      if j < 0:
        return false
      if not valuesEqual(a.objectVal.fields[i].toValue,
          b.objectVal.fields[j].toValue):
        return false
    true
  of tyProc:
    a.procVal != nil and b.procVal != nil and
      a.procVal.procId == b.procVal.procId and
      a.procVal.procScript == b.procVal.procScript
  else:
    false

proc asNumber(v: Value, fname: string): float64 =
  ## Int/float operand for the comparison matchers (mixed int/float
  ## promotes); anything else is a type error.
  if v == nil:
    raise newException(ValueError, fname & ": expected a number, got nil")
  case v.typeId
  of tyInt:
    v.intVal.float64
  of tyFloat:
    v.floatVal
  else:
    raise newException(ValueError,
      fname & ": expected a number, got " & $v)

proc runTestBody(body: Value): string =
  ## Execute one test body synchronously and return "" on success or the
  ## failure message. Bodies run through a nested interpret on the host
  ## VM (same mechanism as the `http` server callbacks).
  if jitGlobalVm == nil:
    raise newException(ValueError, "test: no VM available")
  if body == nil or body.typeId != tyProc or body.procVal == nil:
    raise newException(ValueError, "test: body must be a function")
  var target: Script = nil
  if tables.contains(jitGlobalVm.importedModules, body.procVal.procScript):
    target = jitGlobalVm.importedModules[body.procVal.procScript]
  if target == nil:
    raise newException(ValueError, "test: cannot resolve test body")
  if body.procVal.procId < 0 or
      body.procVal.procId >= target.procs.len:
    raise newException(ValueError, "test: cannot resolve test body")
  let theProc = target.procs[body.procVal.procId]
  if theProc == nil or theProc.kind != pkNative or theProc.chunk == nil:
    raise newException(ValueError,
      "test: body must be a plain dfkup function")
  if theProc.paramCount != 0:
    raise newException(ValueError, "test: body takes no arguments")
  try:
    discard interpret(jitGlobalVm, target, theProc.chunk, [])
  except CatchableError as e:
    return e.msg
  ""

proc initTest*(script: Script, module: Module) =
  script.addProc(module, "test",
    @[paramDef("name", ttyString), paramDef("body", ttyProc)], ttyVoid,
    proc (args: StackView, argc: int): Value =
      let tname =
        if args[0].stringVal == nil: "" else: args[0].stringVal[]
      let msg = runTestBody(args[1])
      if msg.len == 0:
        inc testPassCount
        echo paint("[ok]", ansiGreen) & " " & tname
      else:
        inc testFailCount
        testFailedNames.add(tname)
        echo paint("[failed]", ansiRed) & " " & tname
        for line in msg.splitLines():
          echo "  " & line)

  script.addProc(module, "testReport", @[], ttyVoid,
    proc (args: StackView, argc: int): Value =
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
          names.join(", ")))

  proc numCheck(opName, symbol: string,
      cmp: proc(a, b: float64): bool {.closure.}) =
    script.addProc(module, opName,
      @[paramDef("a", ttyAny), paramDef("b", ttyAny)], ttyVoid,
      proc (args: StackView, argc: int): Value =
        let a = asNumber(args[0], opName)
        let b = asNumber(args[1], opName)
        if not cmp(a, b):
          raise newException(ValueError, opName & " failed: expected " &
            $args[0] & " " & symbol & " " & $args[1]))

  numCheck("isLessThan", "<", proc(a, b: float64): bool = a < b)
  numCheck("isGreaterThan", ">", proc(a, b: float64): bool = a > b)
  numCheck("isLessOrEqual", "<=", proc(a, b: float64): bool = a <= b)
  numCheck("isGreaterOrEqual", ">=", proc(a, b: float64): bool = a >= b)

  script.addProc(module, "isEqual",
    @[paramDef("a", ttyAny), paramDef("b", ttyAny)], ttyVoid,
    proc (args: StackView, argc: int): Value =
      if not valuesEqual(args[0], args[1]):
        raise newException(ValueError, "isEqual failed: expected " &
          $args[1] & ", got " & $args[0]))

  script.addProc(module, "isNotEqual",
    @[paramDef("a", ttyAny), paramDef("b", ttyAny)], ttyVoid,
    proc (args: StackView, argc: int): Value =
      if valuesEqual(args[0], args[1]):
        raise newException(ValueError,
          "isNotEqual failed: both are " & $args[0]))

  script.addProc(module, "isTrue", @[paramDef("x", ttyAny)], ttyVoid,
    proc (args: StackView, argc: int): Value =
      if args[0] == nil or args[0].typeId != tyBool:
        raise newException(ValueError,
          "isTrue failed: expected bool, got " & $args[0])
      if not args[0].boolVal:
        raise newException(ValueError, "isTrue failed: got false"))

  script.addProc(module, "isFalse", @[paramDef("x", ttyAny)], ttyVoid,
    proc (args: StackView, argc: int): Value =
      if args[0] == nil or args[0].typeId != tyBool:
        raise newException(ValueError,
          "isFalse failed: expected bool, got " & $args[0])
      if args[0].boolVal:
        raise newException(ValueError, "isFalse failed: got true"))

  script.addProc(module, "isNil", @[paramDef("x", ttyAny)], ttyVoid,
    proc (args: StackView, argc: int): Value =
      if args[0] != nil and args[0].typeId != tyNil:
        raise newException(ValueError,
          "isNil failed: got " & $args[0]))
