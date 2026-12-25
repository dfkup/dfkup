# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Standard library registry and lazy loader.
#
# Every `std/<name>` module ported to the new backend is compiled into
# the dfkup binary as Nim sources. This module only owns the registry
# (`name -> init proc`) and the loader; the implementations are
# imported and registered by `lang/stdlib_all`, which the binary
# entrypoint imports. Registration is cheap and happens once at
# startup; the module's procs are not added to a running
# `Script`/`Module` until a script first does `import "std/<name>"`
# (or `conf` loads `config`), keeping scripts that import nothing
# free of per-module init work.
#
# Modules not yet ported are simply not registered: importing one
# fails with the frontend's unknown-stdlib error until its port lands
# in stdlib_all.

import std/[algorithm, options, tables]
import ./transformers
import pkg/vancode/frontend/[script, symbols]

import ./vmprocess

type
  StdlibLoadError* = object of CatchableError
  StdlibInit* = proc(script: Script, module: Module, p: VmProcess)
  StdlibCleanup* = proc()
  StdlibVmHook* = proc(p: VmProcess)

var stdlibInits = initTable[string, StdlibInit]()
var cleanupHooks: seq[StdlibCleanup] = @[]
var vmHooks: seq[StdlibVmHook] = @[]

proc registerStdlib*(name: string, init: StdlibInit) =
  ## Register one `std/<name>` implementation. Called once per module
  ## from `lang/stdlib_all`.
  stdlibInits[name] = init

proc registerStdlibCleanup*(hook: StdlibCleanup) =
  ## Register a process-wide cleanup hook run after every script
  ## (e.g. `browser` closing headless Chrome instances).
  if hook != nil:
    cleanupHooks.add(hook)

proc registerStdlibVmHook*(hook: StdlibVmHook) =
  ## Register a hook that receives the host process once it exists
  ## (e.g. `http` server callbacks re-entering the VM).
  if hook != nil:
    vmHooks.add(hook)

proc hasStdlib*(name: string): bool =
  ## True when `std/<name>` is registered in this binary.
  stdlibInits.hasKey(name)

proc registeredStdlibNames*(): seq[string] =
  ## Names of every registered `std/<name>` module, sorted.
  for name in stdlibInits.keys:
    result.add(name)
  result.sort()

proc loadStdlibModule*(name: string, script: Script,
    sysmod: Module, p: VmProcess): Module =
  ## Build the populated Module for `std/<name>`. Raises StdlibLoadError
  ## when the module is not compiled into this binary.
  if not stdlibInits.hasKey(name):
    raise newException(StdlibLoadError,
      "std \"" & name & "\" is not available")
  result = newModule(name, some(name & ".dfkup"))
  result.importModule(sysmod, "system")
  stdlibInits[name](script, result, p)

proc loadStdlibFactory*(p: VmProcess): proc (name: string):
    proc (script: Script, systemModule: Module): Module =
  ## Vancode `StdlibLoader` entry provider: the returned loader maps
  ## a stdlib name to a caching factory (nil when unregistered, which
  ## the frontend turns into its unknown-stdlib error).
  result = proc (name: string):
      proc (script: Script, systemModule: Module): Module =
    if not stdlibInits.hasKey(name):
      return nil
    var cached: Module = nil
    var done = false
    result = proc (scr: Script, sysMod: Module): Module =
      if not done:
        cached = loadStdlibModule(name, scr, sysMod, p)
        done = true
      cached

proc cleanupStdlibs*() =
  ## Run registered per-stdlib cleanup hooks (e.g. reap headless browsers).
  for hook in cleanupHooks:
    try:
      hook()
    except CatchableError:
      discard

proc setStdlibVms*(p: VmProcess) =
  ## Push the host process into every registered VM hook once it exists.
  ## Stdlib factories load at compile time, before any VM exists, so the
  ## handoff cannot happen in `loadStdlibModule`.
  for hook in vmHooks:
    try:
      hook(p)
    except CatchableError:
      discard
