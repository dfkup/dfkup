import std/[os, strutils, tempfiles, unittest]
import ../src/lang/transformers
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

  test "stdlib modules still import and run":
    let outp = exec("""
import "std/json"
import "std/strings"

let d = parseJson("{\"a\": 1}")
let s = toUpper("hello")
dumpJson(d) & " " & s
""", "stdlib_smoke", true, false)
    check "HELLO" in outp
    check "\"a\"" in outp
