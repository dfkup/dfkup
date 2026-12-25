# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/config` exposes a runtime config declaration.
#
#   ```nim
#   import "std/config"
#
#   config({name: "demo"})
#   ```
#
# The parser has already evaluated the object literal before this runs, so
# there is deliberately no static interception, task selection, or execution
# here. The validated value is retained as the process-global active config
# so the `conf` command can look commands up after the file has run.
#
# `commands` is reserved: when present, it must be an object whose values are
# strings. Those strings are the executable commands selected by the `conf`
# command. This declaration returns nothing; the CLI retains the validated
# object separately.
#
#   ```nim
#   import "std/config"
#
#   config({commands: {hello: "echo hello"}})
#   ```

import std/[strutils, tables]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

const commandsField = "commands"

# The most recently evaluated config commands in this process,
# captured as host strings at `config(...)` call time. (Script values
# belong to the run's runtime and do not outlive it, so the validated
# commands are copied out here for the `conf` command to look up.)
# Process-global state: the CLI takes and clears it around each run.
var activeCommands: Table[string, string] = initTable[string, string]()
var hasActiveConfig = false

proc clearActiveConfig*() =
  activeCommands.clear()
  hasActiveConfig = false

proc takeActiveConfig*(): bool =
  ## True when a config was evaluated since the last clear.
  ## Non-consuming: `findConfigCommand` reads the captured table
  ## afterwards; `clearActiveConfig` (run start/end) resets it.
  hasActiveConfig

proc commandsObject(rt: Runtime, cfg: Value): Value =
  if not isObjectVal(cfg):
    raise newException(ValueError, "config requires an object")
  let (cmds, found) = objGetOwn(rt, cfg, commandsField)
  if not found:
    raise newException(ValueError, "config has no \"commands\" object")
  if not isObjectVal(cmds):
    raise newException(ValueError,
      "config.commands must be an object mapping command names to strings")
  cmds

proc captureCommands(rt: Runtime, cfg: Value) =
  ## Validate cfg (when it carries `commands`) and copy the command
  ## strings into the active table.
  activeCommands.clear()
  hasActiveConfig = true
  if not objHasKey(rt, cfg, commandsField):
    if not isObjectVal(cfg):
      raise newException(ValueError, "config requires an object")
    return
  let commands = commandsObject(rt, cfg)
  for key in objKeys(rt, commands):
    let (cmd, ok) = objGetOwn(rt, commands, key)
    if not ok or not isStringVal(cmd):
      raise newException(ValueError, "config.commands[\"" & key &
        "\"] must be a string")
    activeCommands[key] = strVal(cmd)

proc findConfigCommand*(name: string): string =
  ## Return the shell text for one configured command.
  if activeCommands.hasKey(name):
    return activeCommands[name]
  var available: seq[string] = @[]
  for k in activeCommands.keys: available.add(k)
  let joined = available.join(", ")
  if joined.len == 0:
    raise newException(ValueError, "unknown config command \"" & name &
      "\" (no commands are available)")
  raise newException(ValueError, "unknown config command \"" & name &
    "\" (available: " & joined & ")")

proc initConfig*(script: Script, module: Module, p: VmProcess) =
  discard p
  script.addProc(module, "config", @[paramDef("data", ttyObject)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      captureCommands(rt, args[0])
      emptyValue())
