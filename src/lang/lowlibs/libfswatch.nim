# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[json, tables]
import pkg/powpow/loop as powLoop
import pkg/powpow/fswatch
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

var
  watchLoop: Loop
  watchers: Table[int, FileWatcher] = initTable[int, FileWatcher]()
  watcherPaths: Table[int, string] = initTable[int, string]()
  nextWatchId = 1
  pendingEvents: seq[tuple[id: int, events: seq[string]]] = @[]

proc eventName(e: FileSystemEvent): string =
  case e
  of fseModified: "modified"
  of fseCreated: "created"
  of fseDeleted: "deleted"
  of fseRenamed: "renamed"
  of fseAttrib: "attrib"
  of fseLinkCount: "linkcount"
  of fseRevoke: "revoke"

proc ensureLoop() =
  if watchLoop == nil:
    watchLoop = newLoop()

proc initFswatch*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("watch", @[paramDef("path", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ensureLoop()
      let id = nextWatchId
      inc nextWatchId
      let path = strVal(args[0])
      let cb: FileWatcherCb = proc (w: FileWatcher, events: set[FileSystemEvent]) {.closure.} =
        var names: seq[string] = @[]
        for e in events:
          names.add(eventName(e))
        pendingEvents.add((id, names))
      let watcher = newFileWatcher(watchLoop, path, cb)
      if watcher == nil:
        newInt(-1'i64)
      else:
        watchers[id] = watcher
        watcherPaths[id] = path
        newInt(int64(id)))

  add("unwatch", @[paramDef("id", ttyInt)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let id = int(intVal64(args[0]))
      if watchers.hasKey(id):
        watchers[id].close()
        watchers.del(id)
        watcherPaths.del(id)
        newBool(true)
      else:
        newBool(false))

  add("watchPath", @[paramDef("id", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let id = int(intVal64(args[0]))
      newStr(rt, watcherPaths.getOrDefault(id, "")))

  add("pollWatchers", @[
      paramDef("timeoutMs", ttyInt, initValue(100'i64))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ensureLoop()
      let timeoutMs = if argc > 0: int(intVal64(args[0])) else: 100
      powLoop.poll(watchLoop, timeoutMs)
      var arr = newJArray()
      for (id, events) in pendingEvents:
        var o = newJObject()
        o["id"] = %(id)
        o["path"] = %(watcherPaths.getOrDefault(id, ""))
        var evs = newJArray()
        for e in events:
          evs.add(%e)
        o["events"] = evs
        arr.add(o)
      pendingEvents = @[]
      jsonToValue(rt, arr))
