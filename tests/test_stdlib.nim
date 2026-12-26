import std/[os, strutils, tempfiles, unittest]
{.push warning[UnusedImport]: off.}
import ../src/lang/transformers
{.pop.}
import ../src/dfkup

suite "Stdlib - compiled into the binary":
  test "std/uuid works from an imported user module":
    let dir = createTempDir("dfkup_stdlib_", "")
    defer: removeDir(dir)
    writeFile(dir / "huuid.dfkup", """
import "std/uuid"

func myid*(): string =
  return uuidV4()
""")
    writeFile(dir / "main.dfkup", """
import "huuid.dfkup"

myid()
""")
    let outp = exec(readFile(dir / "main.dfkup"), dir / "main.dfkup",
      true, false)
    check outp.len == 36

  test "std/test assertions pass and report":
    # A passing run prints [ok]/summary lines to stdout and raises
    # nothing; any failing assertion would raise out of exec instead.
    discard exec("""
import "std/test"

fn checkMath() =
  assert 1 + 1 == 2
  isEqual(1 + 1, 2)
  isNotEqual(1 + 1, 3)
  isLessThan(2, 3)
  isGreaterThan(3, 2)
  isLessOrEqual(3, 3)
  isGreaterOrEqual(3, 3)
  isTrue(1 == 1)
  isFalse(1 == 2)
  isNil(nil)

test("math", checkMath)
testReport()
""", "test_assert", true, false)

  test "std/test failures raise with names":
    try:
      discard exec("""
import "std/test"

fn checkBad() =
  isEqual(1 + 1, 3)

test("bad", checkBad)
testReport()
""", "test_fail", true, false)
      fail()
    except DfkupError as e:
      check "test run failed" in e.msg
      check "1 failed" in e.msg
      check "bad" in e.msg
    let outp = exec("""
import "std/json"
import "std/strings"

let d = parseJson("{\"a\": 1}")
let s = toUpper("hello")
dumpJson(d) & " " & s
""", "stdlib_smoke", true, false)
    check "HELLO" in outp
    check "\"a\"" in outp
