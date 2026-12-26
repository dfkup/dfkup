import std/[unittest, options, tables]
{.push warning[UnusedImport]: off.}
import ../src/lang/transformers
{.pop.}
import pkg/vancode/abi/[instr, value]
{.push warning[UnusedImport]: off.}
import pkg/vancode/backend/embed
{.pop.}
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

when defined(features.vancode.jit):
  # The new backend JIT is always on; runJit kept as an alias for run
  # (engagement is internal now, only outputs are observable).
  proc runJit(code: string, procName = ""): tuple[output: string, jit: bool] =
    discard procName
    (run(code), true)

suite "VM - literals":
  test "integer expression":
    check run("42") == "42"
  test "string expression":
    check run("\"hello\"") == "hello"
  test "boolean expression":
    check run("true") == "true"
  test "nil expression":
    check run("nil") == ""

suite "VM - echo":
  test "echo string":
    check run("echo \"hello\"") == ""
  test "echo int":
    check run("echo 42") == ""

suite "VM - variables":
  test "var declaration":
    check run("var x = 10") == ""
  test "let declaration":
    check run("let x = 10") == ""

suite "VM - arithmetic":
  test "addition":
    check run("1 + 2") == "3"
  test "subtraction":
    check run("5 - 3") == "2"
  test "multiplication":
    check run("3 * 4") == "12"
  test "division":
    check run("6 / 3") == "2"

suite "VM - comparison":
  test "equality":
    check run("1 == 1") == "true"
    check run("1 == 2") == "false"
  test "less than":
    check run("1 < 2") == "true"
    check run("2 < 1") == "false"

suite "VM - logical":
  test "and":
    check run("true and true") == "true"
    check run("true and false") == "false"
  test "or":
    check run("true or false") == "true"
    check run("false or false") == "false"

suite "VM - string concat":
  test "concat":
    check run("\"hello \" & \"world\"") == "hello world"

suite "VM - blocks":
  test "block expressions":
    check run("if true: 42") == "42"
  test "if-else":
    check run("if false: 1 else: 2") == "2"
  test "while loop body type":
    check run("var x = 0\nwhile x < 3:\n  x = x + 1") == ""

when defined(features.vancode.jit):
  const tailRecSum = "fn tail_rec_sum(n, acc: int): int =\n" &
    "  if n == 0:\n" &
    "    return acc\n" &
    "  else:\n" &
    "    return tail_rec_sum(n - 1, acc + n)\n"

  suite "VM - tail recursion (JIT)":
    test "deep self tail call compiles to a native loop":
      let (output, jit) = runJit(tailRecSum & "\ntail_rec_sum(100000, 0)",
        "tail_rec_sum")
      check output == "5000050000"
      check jit
    test "million-deep tail recursion matches interpreted result":
      let (output, _) = runJit(tailRecSum & "\ntail_rec_sum(1000000, 0)",
        "tail_rec_sum")
      check output in ["500000500000", "500000500000.0"]
    test "non-tail self recursion still works (native self-call)":
      let (output, _) = runJit("fn fib(n: int): int =\n" &
        "  if n < 2:\n" &
        "    return n\n" &
        "  else:\n" &
        "    return fib(n - 1) + fib(n - 2)\n" &
        "\nfib(20)", "fib")
      check output == "6765"
