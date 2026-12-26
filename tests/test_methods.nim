import std/[unittest, options, os, tempfiles, tables]
{.push warning[UnusedImport]: off.}
import ../src/lang/transformers
{.pop.}
import pkg/vancode/abi/[instr, value]
import pkg/vancode/frontend/[ast, codegen, symbols]
import pkg/vancode/ffi/loader
import ../src/lang/[parser, stdlib_loader, valuebridge, vmprocess]
import ../src/lang/lowlibs/libsystem

var lastProcess: VmProcess

proc exec(code: string): Value =
  ## Run `code` in a fresh session. The session is intentionally not
  ## closed: returned cell values must stay valid for assertions.
  dfGenericProcs.clear()
  var program: Ast
  parseScript(program, code)
  let script = newScript()
  let module = newModule("test", some"test.dfkup")
  lastProcess = newVmProcess(script)
  let systemModule = newModule("system", some"system.dfkup")
  initSystem(script, systemModule, lastProcess)
  module.importModule(systemModule, "system")
  script.stdlibLoader = loadStdlibFactory(lastProcess)
  let loaded = lastProcess.session.compileAndLoadModule(module, program)
  lastProcess.applyHostVars()
  let (res, status) = lastProcess.executeAllInits(loaded)
  if status == runUncaughtThrow:
    raise newException(ValueError,
      displayValue(lastProcess.session.rt, res))
  if status != runDone and status != runReturn:
    raise newException(ValueError,
      "execution failed (status " & $status & ")")
  result = res
  if program.nodes.len > 0 and
      program.nodes[^1].kind notin {nkEmpty, nkNil, nkBool, nkInt, nkFloat,
        nkString, nkIdent, nkPrefix, nkInfix, nkDot, nkBracket, nkCall,
        nkArray, nkObjectStorage, nkIf, nkAwait, nkYield, nkThen}:
    result = emptyValue()

proc run(code: string): string =
  ## The script's final value, rendered as a string.
  let v = exec(code)
  if not isEmpty(v) and not isNull(v):
    result = displayValue(lastProcess.session.rt, v)
import ../src/dfkup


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
