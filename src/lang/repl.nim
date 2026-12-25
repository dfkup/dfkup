# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import std/[options, strformat, strutils]

import ./transformers
import pkg/vancode/abi/[instr, value]
import pkg/vancode/frontend/[ast, resolver, script, symbols]
import pkg/vancode/ffi/loader

import ./parser
import ./stdlib_loader
import ./valuebridge
import ./vmprocess
import ./lowlibs/libsystem

type ReplSession* = object
  script*: Script
  systemModule*: Module
  process*: VmProcess
  lastModule: Module
    ## Previous line's module, loaded into the next line's module so
    ## variables and functions from earlier lines stay visible.
  lineNo: int

proc parseReplFile(program: var Ast, path: string, resolver: FileResolver) =
  let code = resolver.readFile(path)
  parseScript(program, code)
  program.sourcePath = path

proc initReplSession*(): ReplSession =
  result.script = newScript()
  result.systemModule = newModule("system", some"system.dfkup")
  result.process = newVmProcess(result.script)
  initSystem(result.script, result.systemModule, result.process)
  result.script.stdlibLoader = loadStdlibFactory(result.process)
  result.script.parserCallback = parseReplFile

proc evalRepl*(session: var ReplSession, code: string): string =
  var program: Ast
  try:
    parseScript(program, code)
  except DfkupParserError as e:
    return "parse error: (" & $e.ln & "," & $e.col & "): " & e.msg
  inc session.lineNo
  let module = newModule("repl" & $session.lineNo, some"repl.dfkup")
  if session.lastModule != nil:
    discard module.load(session.lastModule)
  module.load(session.systemModule)
  session.lastModule = module
  try:
    let loaded = session.process.session.compileAndLoadModule(module, program)
    session.process.applyHostVars()
    let (res, status) = session.process.executeAllInits(loaded)
    case status
    of runDone, runReturn:
      if not isEmpty(res) and not isNull(res):
        result = displayValue(session.process.session.rt, res)
    of runUncaughtThrow:
      result = "runtime error: " &
        displayValue(session.process.session.rt, res)
    else:
      result = "runtime error: execution failed (status " & $status & ")"
  except CatchableError as e:
    result = "compile error: " & e.msg

proc runRepl*() =
  var session = initReplSession()
  echo &"DFkup REPL"
  echo &"Type 'exit' to quit"
  var buffer = ""
  var failCount = 0
  while true:
    try:
      let prompt = if buffer.len == 0: "dfkup> " else: "dfkup.. "
      stdout.write(prompt)
      stdout.flushFile()
      let line = stdin.readLine()
      if line == "exit" or line == "exit()":
        break
      buffer.add(line)
      buffer.add("\n")
      let result = evalRepl(session, buffer)
      if result.startsWith("parse error:"):
        inc failCount
        if failCount < 4:
          continue
      else:
        failCount = 0
      if result.len > 0:
        echo result
      buffer.setLen(0)
    except IOError:
      break
    except EOFError:
      break
  closeVmProcess(session.process)
