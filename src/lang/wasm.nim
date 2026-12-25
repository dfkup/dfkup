# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `dfkup` for wasm32 — string-in/string-out bridge for the browser
## playground (no Emscripten; pure wasm via the WASI SDK + a JS shim).
##
## Only the image-linked lowlibs (`system`, `json`, `strings`, `sequtils`,
## `regex`, `url`, `path`) are available: the full stdlib is compiled into native
## binaries via `lang/stdlib_all`, but the browser playground does not
## link that graph. Filesystem, shell, environment and process builtins are compiled out of
## `system` under `-d:wasm` (see `lang/lowlibs/libsystem`), `echo` output
## is captured into `wasmEchoBuf`, and scripts run on the VM only
## (the backend JIT declines on wasm32, so this is interpreter-only).
##
## Memory protocol (linear memory is exported by the module):
## - host writes input bytes via `dfkupAlloc`, then calls an API proc,
## - the call returns 0 on success (result bytes in the shared buffer)
##   or 1 on error (message bytes in the shared buffer),
## - host reads `dfkupResultLen` bytes at `dfkupResultPtr` and copies out.

import ./transformers
import std/[tables, options, strutils]
import pkg/vancode/abi/[instr, value]
import pkg/vancode/backend/embed
import pkg/vancode/frontend/[ast, resolver, script, symbols]
import pkg/vancode/ffi/loader

import ./parser
import ./valuebridge
import ./vmprocess
import ./lowlibs/libsystem
import ./lowlibs/libjson as internalJson
import ./lowlibs/libstrings as internalStrings
import ./lowlibs/libsequtils as internalSequtils
import ./lowlibs/libregex as internalRegex
import ./lowlibs/liburl as internalUrl
import ./lowlibs/libpath as internalPath

import pkg/openparser/json

const DfkupWasmVersion* = "0.1.0"
  ## Mirrors the `versionStr` in the CLI block of `src/dfkup.nim`.
  ## Keep the two in sync on every version bump.

var wasmResult {.global.}: string

proc copyFromHost(p: pointer, len: int): string =
  ## Copy `len` bytes from wasm linear memory into a Nim string.
  result = newString(len)
  if len > 0:
    copyMem(addr result[0], p, len)

proc takeError(msg: string): cint =
  wasmResult = msg
  1

proc takeOk(output: string): cint =
  wasmResult = output
  0

proc wasmStdlibFactory(p: VmProcess): proc (name: string):
    proc (script: Script, systemModule: Module): Module =
  ## Serve the image-linked lowlibs; anything else is unavailable
  ## (the wasm playground does not link `lang/stdlib_all`, so the
  ## loader returns nil and the frontend reports the import error).
  result = proc (name: string):
      proc (script: Script, systemModule: Module): Module =
    if name notin ["json", "strings", "sequtils", "regex", "url", "path"]:
      return nil
    var cached: Module = nil
    var done = false
    result = proc (scr: Script, sysMod: Module): Module =
      if not done:
        cached = newModule(name, some(name & ".dfkup"))
        cached.importModule(sysMod, "system")
        case name
        of "json": internalJson.initJson(scr, cached, p)
        of "strings": internalStrings.initStrings(scr, cached, p)
        of "sequtils": internalSequtils.initSequtils(scr, cached, p)
        of "url": internalUrl.initUrl(scr, cached, p)
        of "path": internalPath.initPath(scr, cached, p)
        else: internalRegex.initRegex(scr, cached, p)
        done = true
      cached

proc wasmParseFile(astProgram: var Ast, path: string,
    resolver: FileResolver) =
  ## File imports cannot resolve without a filesystem: fail loudly
  ## instead of dereferencing the nil callback and segfaulting.
  discard resolver
  raise newException(CatchableError,
    "file imports are unavailable in the wasm build: " & path)

proc runSource(code: string): string =
  ## Parse, compile and interpret one script; `echo` output and a trailing
  ## expression value are joined into the returned string.
  let
    script = newScript()
    module = newModule("playground", some("playground"))
    process = newVmProcess(script)
  var program: Ast
  try:
    parseScript(program, code)
  except DfkupParserError as e:
    raise newException(CatchableError, "parse error: " & e.msg)
  let systemModule = newModule("system", some("system.dfkup"))
  initSystem(script, systemModule, process)
  module.importModule(systemModule, "system")

  wasmEchoBuf = ""
  script.stdlibLoader = wasmStdlibFactory(process)
  script.parserCallback = wasmParseFile
  try:
    let loaded = process.session.compileAndLoadModule(module, program)
    process.applyHostVars()
    let (res, status) = process.executeAllInits(loaded)
    if status == runUncaughtThrow:
      raise newException(CatchableError,
        "runtime error: " & displayValue(process.session.rt, res))
    if status notin {runDone, runReturn}:
      raise newException(CatchableError,
        "runtime error: execution failed (status " & $status & ")")
    result = wasmEchoBuf.strip(leading = false, trailing = true)
    let endsWithExpr = program.nodes.len > 0 and
      program.nodes[^1].kind in {nkEmpty, nkNil, nkBool, nkInt, nkFloat,
        nkString, nkIdent, nkPrefix, nkInfix, nkDot, nkBracket, nkCall,
        nkArray, nkObjectStorage, nkIf, nkAwait, nkYield, nkThen}
    if endsWithExpr and not isEmpty(res) and not isNull(res):
      if result.len > 0:
        result.add("\n")
      result.add(displayValue(process.session.rt, res))
  finally:
    closeVmProcess(process)

proc dfkupAlloc*(size: csize_t): pointer {.exportc.} =
  ## Allocate `size` bytes for host-provided input. Host writes input
  ## bytes into the returned pointer before calling an API proc.
  if size == 0:
    return nil
  alloc(size)

proc dfkupFree*(p: pointer) {.exportc.} =
  ## Release a pointer previously returned by `dfkupAlloc`.
  if p != nil:
    dealloc(p)

proc dfkupResultPtr*(): pointer {.exportc.} =
  ## Pointer to the first byte of the last result (or error message).
  if wasmResult.len == 0:
    nil
  else:
    unsafeAddr wasmResult[0]

proc dfkupResultLen*(): cint {.exportc.} =
  ## Length in bytes of the last result (or error message).
  wasmResult.len.cint

proc dfkupRun*(srcPtr: pointer, srcLen: cint): cint {.exportc.} =
  ## Execute a dfkup script. Returns 0 with `echo` output + trailing
  ## expression value in the result buffer, 1 with the error message.
  try:
    takeOk(runSource(copyFromHost(srcPtr, srcLen.int)))
  except CatchableError as e:
    takeError(e.msg)
  except Exception as e:
    takeError(e.msg)

proc dfkupAst*(srcPtr: pointer, srcLen: cint): cint {.exportc.} =
  ## Parse a dfkup script and return its AST as JSON.
  try:
    var program: Ast
    try:
      parseScript(program, copyFromHost(srcPtr, srcLen.int))
    except DfkupParserError as e:
      raise newException(CatchableError, "parse error: " & e.msg)
    takeOk(toJson(program.nodes))
  except CatchableError as e:
    takeError(e.msg)
  except Exception as e:
    takeError(e.msg)

proc dfkupVersion*(): cint {.exportc.} =
  ## Report the engine version through the shared result buffer.
  takeOk(DfkupWasmVersion)
