# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## Standard library registry and lazy loader.
##
## Every `std/<name>` module is compiled into the dfkup binary as Nim
## sources. This module only owns the registry (`name -> init proc`) and
## the loader; the implementations are imported and registered by
## `lang/stdlib_all`, which the binary entrypoint imports. Tests that do
## not import `stdlib_all` pay only for the modules they import
## themselves.
##
## Registration is cheap and happens once at startup; the module's procs
## are not added to a running `Script`/`Module` until a script first does
## `import "std/<name>"` (or `conf` loads `config`). That keeps scripts
## that import nothing free of per-module init work.

import std/[algorithm, options, tables]
import pkg/vancode/interpreter/[chunk, sym, codegen]

type
  StdlibLoadError* = object of CatchableError
  StdlibInit* = proc(script: Script, module: Module)
  StdlibCleanup* = proc()
  StdlibVmHook* = proc(vm: pointer)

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
  ## Register a hook that receives the host VM once it exists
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
    sysmod: Module): Module =
  ## Build the populated Module for `std/<name>`. Raises StdlibLoadError
  ## when the module is not compiled into this binary.
  if not stdlibInits.hasKey(name):
    raise newException(StdlibLoadError,
      "std \"" & name & "\" is not available")
  result = newModule(name, some(name & ".dfkup"))
  result.importModule(sysmod, "system")
  stdlibInits[name](script, result)

proc loadStdlibFactory*(name: string): ModuleLibrary =
  ## Vancode `StdlibLoader` entry: nil when `name` is not a registered
  ## dfkup stdlib (vancode reports ErrImportError); otherwise a caching
  ## factory so the module is initialized only on first import.
  if not stdlibInits.hasKey(name):
    return nil
  var cached: Module = nil
  var done = false
  result = proc(scr: Script, sysMod: Module): Module =
    if not done:
      cached = loadStdlibModule(name, scr, sysMod)
      done = true
    return cached

proc cleanupStdlibs*() =
  ## Run registered per-stdlib cleanup hooks (e.g. reap headless browsers).
  for hook in cleanupHooks:
    try:
      hook()
    except CatchableError:
      discard

proc setStdlibVms*(vm: pointer) =
  ## Push the host VM into every registered VM hook once the VM exists.
  ## Stdlib factories load at compile time, before any VM exists, so the
  ## handoff cannot happen in `loadStdlibModule`.
  for hook in vmHooks:
    try:
      hook(vm)
    except CatchableError:
      discard
