import std/[unittest, options, os, tempfiles]
import ../src/lang/transformers
import pkg/vancode/interpreter/[ast, codegen, chunk, sym, vm, value]
import ../src/lang/[parser, lowlibs/libsystem]
import ../src/dfkup

proc run(code: string): string =
  var program: Ast
  parseScript(program, code)
  var
    mainChunk = newChunk("test")
    script = newScript(mainChunk)
    module = newModule("test", some"test.dfkup")
  let systemModule = newModule("system", some"system.dfkup")
  initSystem(script, systemModule)
  module.importModule(systemModule, "system")
  script.stdpos = script.procs.high
  var gen = initCodeGen(script, module, mainChunk)
  gen.allowExprResult = true
  gen.genScript(program, none(string))
  var vmInstance = newVm()
  let resultVal = vmInstance.interpret(script, mainChunk)
  if resultVal != nil and resultVal.typeId notin {tyNil}:
    result = $resultVal

suite "Methods - functions on objects":
  test "object method call":
    check run("""
fn greet(name: string): string =
  return "hi " & name
let o = {greet: greet}
o.greet("bob")
""") == "hi bob"

  test "object method prefers field over global UFCS":
    check run("""
fn greet(name: string): string =
  return "global " & name
fn other(name: string): string =
  return "other " & name
let o = {greet: other}
o.greet("bob")
""") == "other bob"

  test "object method with default params":
    check run("""
fn getNum(n: int = 12): int =
  return n
let o = {getNum: getNum}
o.getNum()
""") == "12"

  test "object method with explicit arg":
    check run("""
fn getNum(n: int = 12): int =
  return n
let o = {getNum: getNum}
o.getNum(5)
""") == "5"

  test "call through a variable":
    check run("""
fn greet(name: string): string =
  return "hi " & name
let f = greet
f("bob")
""") == "hi bob"

  test "call through a field-read variable":
    check run("""
fn greet(name: string): string =
  return "hi " & name
let o = {greet: greet}
let f = o.greet
f("bob")
""") == "hi bob"

suite "Methods - import alias namespace":
  test "alias.proc() resolves without receiver":
    let dir = createTempDir("dfkup_methods_", "")
    defer: removeDir(dir)
    writeFile(dir / "mymod.kup", """
func hello*(name: string): string =
  return "hi " & name
""")
    writeFile(dir / "main.kup", """
import "mymod.kup" as mymod
mymod.hello("bob")
""")
    # exec resolves relative imports against the importing file's dir
    check exec(readFile(dir / "main.kup"), dir / "main.kup",
      true, false) == "hi bob"

  test "alias proc value can be stored and called":
    let dir = createTempDir("dfkup_methods_", "")
    defer: removeDir(dir)
    writeFile(dir / "mymod.kup", """
func hello*(name: string): string =
  return "hi " & name
""")
    writeFile(dir / "main.kup", """
import "mymod.kup" as mymod
let f = mymod.hello
f("bob")
""")
    check exec(readFile(dir / "main.kup"), dir / "main.kup",
      true, false) == "hi bob"
