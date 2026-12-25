# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Ported to the new vancode backend: host procs are
# `ForeignProc(rt, args, argc): Value` registered with the friendly
# `addProc`; values move through `lang/valuebridge`. The inline
# `range`/`items` iterators of the old implementation are gone: the
# parser desugars `for` loops (see parser.desugarForLoop).

import std/[os, strutils]
when not defined(wasm):
  import std/[osproc, envvars]
import pkg/vancode/abi/[instr, value]
import pkg/vancode/frontend/[ast, symbols]

when not defined(wasm):
  import ../sysinfo as sysinfoMod
import ../valuebridge
import ../vmprocess

when defined(wasm):
  var wasmEchoBuf* {.global.}: string
    ## Captured `echo` output for the wasm bridge (`dfkupRun` returns it).
    ## The WASI `fd_write` shim discards guest stdout, so without this
    ## playground scripts would print into the void.
  template sysEcho(s: string) =
    wasmEchoBuf.add(s)
    wasmEchoBuf.add("\n")
else:
  template sysEcho(s: string) =
    echo s

proc strArg(args: StackView, i: int): string {.inline.} =
  strVal(args[i])

proc lenOf(rt: Runtime, v: Value): int64 =
  if isStringVal(v):
    return int64(strByteLen(rt, v))
  if isArrayVal(v):
    return int64(arrLen(v))
  if isObjectVal(v):
    return int64(objKeys(rt, v).len)
  0

proc initSystem*(script: Script, module: Module, p: VmProcess) =
  module.initSystemTypes()


  # echo/toStr register as RAW overloads (individual host ids): the
  # friendly trampoline re-dispatches by runtime kind, where an
  # integral double prefers the int candidate over float — wrong for
  # statically-float expressions like `echo f` with f: float = 3.0.
  proc rawStr(rt: Runtime, v: Value): Value {.inline.} =
    newStr(rt, strVal(v))
  proc rawInt(rt: Runtime, v: Value): Value {.inline.} =
    newInt(intVal64(v))
  proc rawFloat(rt: Runtime, v: Value): Value {.inline.} =
    newFloat(floatVal64(v))
  proc rawBool(rt: Runtime, v: Value): Value {.inline.} =
    newBool(boolValB(v))
  proc rawAny(rt: Runtime, v: Value): Value {.inline.} =
    newStr(rt, displayValue(rt, v))

  template rawAdd(name: string, kind: TypeKind, ret: TypeKind,
      fn: untyped) =
    let impl: HostProcImpl =
      proc (rtp: pointer, hargs: ptr UncheckedArray[Value],
          hargc: int32, outValue: ptr Value): cint {.closure.} =
        discard hargc
        outValue[] = fn(cast[Runtime](rtp), hargs[0])
        hostCallHandled
    discard script.addProc(module, name,
      @[paramDef("x", kind)], ret, impl)

  template echoAdd(kind: TypeKind, fn: untyped) =
    let impl: HostProcImpl =
      proc (rtp: pointer, hargs: ptr UncheckedArray[Value],
          hargc: int32, outValue: ptr Value): cint {.closure.} =
        discard hargc
        fn(cast[Runtime](rtp), hargs[0])
        outValue[] = emptyValue()
        hostCallHandled
    discard script.addProc(module, "echo",
      @[paramDef("x", kind)], ttyVoid, impl)

  echoAdd(ttyString, proc (rt: Runtime, v: Value) = sysEcho(strVal(v)))
  echoAdd(ttyInt, proc (rt: Runtime, v: Value) = sysEcho($intVal64(v)))
  echoAdd(ttyFloat, proc (rt: Runtime, v: Value) = sysEcho($floatVal64(v)))
  echoAdd(ttyBool, proc (rt: Runtime, v: Value) =
    sysEcho(if boolValB(v): "true" else: "false"))
  echoAdd(ttyAny, proc (rt: Runtime, v: Value) =
    sysEcho(displayValue(rt, v)))
  rawAdd("toStr", ttyAny, ttyString, rawAny)
  rawAdd("toStr", ttyInt, ttyString,
    proc (rt: Runtime, v: Value): Value = newStr(rt, $intVal64(v)))
  rawAdd("toStr", ttyFloat, ttyString,
    proc (rt: Runtime, v: Value): Value = newStr(rt, $floatVal64(v)))
  rawAdd("toStr", ttyBool, ttyString,
    proc (rt: Runtime, v: Value): Value =
      newStr(rt, if boolValB(v): "true" else: "false"))

  add("assert", @[paramDef("x", ttyBool)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      if not boolValB(args[0]):
        raise newException(ValueError, "assertion failed")
      emptyValue())

  script.addVar(module, "windows", ttyBool, initValue(hostOS == "windows"))
  script.addVar(module, "linux", ttyBool, initValue(hostOS == "linux"))
  script.addVar(module, "osx", ttyBool, initValue(hostOS == "macosx"))

  add("&", @[paramDef("a", ttyString), paramDef("b", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, strArg(args, 0) & strArg(args, 1)))

  when not defined(wasm):
    add("fileExists", @[paramDef("path", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newBool(os.fileExists(strArg(args, 0))))
    add("dirExists", @[paramDef("path", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newBool(os.dirExists(strArg(args, 0))))
    add("readFile", @[paramDef("path", ttyString)], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, readFile(strArg(args, 0))))
    add("writeFile", @[paramDef("path", ttyString),
        paramDef("content", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        writeFile(strArg(args, 0), strArg(args, 1))
        emptyValue())
    add("copyFile", @[paramDef("src", ttyString),
        paramDef("dest", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        os.copyFile(strArg(args, 0), strArg(args, 1))
        emptyValue())
    add("moveFile", @[paramDef("src", ttyString),
        paramDef("dest", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        os.moveFile(strArg(args, 0), strArg(args, 1))
        emptyValue())
    add("removeFile", @[paramDef("path", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        os.removeFile(strArg(args, 0))
        emptyValue())
    add("createDir", @[paramDef("path", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        os.createDir(strArg(args, 0))
        emptyValue())
    add("removeDir", @[paramDef("path", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        os.removeDir(strArg(args, 0))
        emptyValue())

    add("listDir", @[paramDef("path", ttyString)], ttyAny,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        result = newArr(rt)
        discard pushRoot(rt, result)
        for kind, name in os.walkDir(strArg(args, 0)):
          var entry = newObj(rt)
          discard pushRoot(rt, entry)
          let kindV = newStr(rt, $kind)
          discard pushRoot(rt, kindV)
          entry = objSet(rt, entry, "kind", kindV)
          discard pushRoot(rt, entry)
          let nameV = newStr(rt, name)
          discard pushRoot(rt, nameV)
          entry = objSet(rt, entry, "name", nameV)
          discard popRoot(rt)
          discard popRoot(rt)
          discard pushRoot(rt, entry)
          arrayPush(result, entry)
          discard popRoot(rt)
        discard popRoot(rt))

    add("ls", @[paramDef("path", ttyString)], ttyAny,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        result = newArr(rt)
        discard pushRoot(rt, result)
        for kind, name in os.walkDir(strArg(args, 0)):
          discard kind
          let nv = newStr(rt, name)
          discard pushRoot(rt, nv)
          arrayPush(result, nv)
          discard popRoot(rt)
        discard popRoot(rt))

    add("cd", @[paramDef("path", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        try:
          os.setCurrentDir(strArg(args, 0))
          newBool(true)
        except:
          newBool(false))
    add("cp", @[paramDef("src", ttyString),
        paramDef("dest", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        try:
          os.copyFile(strArg(args, 0), strArg(args, 1))
          newBool(true)
        except:
          newBool(false))
    add("mv", @[paramDef("src", ttyString),
        paramDef("dest", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        try:
          os.moveFile(strArg(args, 0), strArg(args, 1))
          newBool(true)
        except:
          newBool(false))
    add("rm", @[paramDef("path", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        try:
          os.removeFile(strArg(args, 0))
          newBool(true)
        except:
          try:
            os.removeDir(strArg(args, 0))
            newBool(true)
          except:
            newBool(false))
    add("findExe", @[paramDef("exe", ttyString)], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.findExe(strArg(args, 0))))
    add("pwd", @[], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.getCurrentDir()))
    add("putEnv", @[paramDef("key", ttyString),
        paramDef("val", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        envvars.putEnv(strArg(args, 0), strArg(args, 1))
        emptyValue())
    add("delEnv", @[paramDef("key", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        envvars.delEnv(strArg(args, 0))
        emptyValue())
    add("getCurrentDir", @[], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.getCurrentDir()))
    add("setCurrentDir", @[paramDef("path", ttyString)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        os.setCurrentDir(strArg(args, 0))
        emptyValue())
    add("expandFilename", @[paramDef("path", ttyString)], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.expandFilename(strArg(args, 0))))
    add("absolutePath", @[paramDef("path", ttyString)], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.absolutePath(strArg(args, 0))))
    add("getEnv", @[paramDef("key", ttyString)], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.getEnv(strArg(args, 0))))
    add("existsEnv", @[paramDef("key", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newBool(os.existsEnv(strArg(args, 0))))
    add("getAppDir", @[], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.getAppDir()))
    add("getAppFilename", @[], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, os.getAppFilename()))
    add("sleep", @[paramDef("milliseconds", ttyInt)], ttyVoid,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        os.sleep(int(intVal64(args[0])))
        emptyValue())
    add("getCurrentProcessId", @[], ttyInt,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newInt(int64(os.getCurrentProcessId())))
    add("getFileSize", @[paramDef("path", ttyString)], ttyInt,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newInt(int64(os.getFileSize(strArg(args, 0)))))

    block:
      # System info: a nominal object type so dot access resolves to
      # shape offsets in field order, exactly like a script object.
      let stringTy = module.sym("string")
      let intTy = module.sym("int")
      let sysInfoTy = newObjectType(module, "SystemInfo", @[
        (name: "osName", ty: stringTy),
        (name: "arch", ty: stringTy),
        (name: "cpuCores", ty: intTy),
        (name: "cpuEndian", ty: stringTy),
        (name: "totalMemory", ty: intTy),
        (name: "executablePath", ty: stringTy)])
      let impl: HostProcImpl =
        proc (rtp: pointer, hargs: ptr UncheckedArray[Value],
            hargc: int32, outValue: ptr Value): cint {.closure.} =
          let rt = cast[Runtime](rtp)
          discard hargs
          discard hargc
          let info = sysinfoMod.collectSystemInfo()
          var obj = newObj(rt)
          discard pushRoot(rt, obj)
          template setField(name: string, val: Value) =
            discard pushRoot(rt, val)
            obj = objSet(rt, obj, name, val)
            discard popRoot(rt)
          setField("osName", newStr(rt, info.osName))
          setField("arch", newStr(rt, info.arch))
          setField("cpuCores", newInt(int64(info.cpuCores)))
          setField("cpuEndian", newStr(rt, info.cpuEndian))
          setField("totalMemory", newInt(int64(info.totalMemory)))
          setField("executablePath", newStr(rt, info.executablePath))
          outValue[] = obj
          discard popRoot(rt)
          hostCallHandled
      discard script.addProc(module, "getSystemInfo", @[], ttyObject,
        impl, returnTySym = sysInfoTy)

    add("exec", @[paramDef("cmd", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newBool(osproc.execCmd(strArg(args, 0)) == 0))
    add("execOut", @[paramDef("cmd", ttyString)], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, osproc.execCmdEx(strArg(args, 0)).output))

    proc shellWrap(cmd: string): string =
      when defined(windows):
        getEnv("COMSPEC", "cmd.exe") & " /c " & cmd
      else:
        cmd

    add("execShell", @[paramDef("cmd", ttyString)], ttyBool,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        var process = osproc.startProcess(shellWrap(strArg(args, 0)),
          options = {poEvalCommand, poUsePath, poParentStreams})
        defer: close(process)
        newBool(process.waitForExit() == 0))

    add("execShellOut", @[paramDef("cmd", ttyString)], ttyAny,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        let pr = osproc.execCmdEx(shellWrap(strArg(args, 0)),
          options = {poEvalCommand, poUsePath})
        var obj = newObj(rt)
        discard pushRoot(rt, obj)
        let outV = newStr(rt, pr.output)
        discard pushRoot(rt, outV)
        obj = objSet(rt, obj, "output", outV)
        discard popRoot(rt)
        let codeV = newInt(int64(pr.exitCode))
        discard pushRoot(rt, codeV)
        obj = objSet(rt, obj, "exitCode", codeV)
        discard popRoot(rt)
        discard popRoot(rt)
        obj)

    add("readStdin", @[], ttyString,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        newStr(rt, stdin.readAll()))
    add("readStdinLines", @[], ttyAny,
      proc (rt: Runtime, args: StackView, argc: int): Value =
        result = newArr(rt)
        discard pushRoot(rt, result)
        for line in stdin.lines:
          let lv = newStr(rt, line)
          discard pushRoot(rt, lv)
          arrayPush(result, lv)
          discard popRoot(rt)
        discard popRoot(rt))

  add("joinPath", @[paramDef("a", ttyString),
      paramDef("b", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, os.joinPath(strArg(args, 0), strArg(args, 1))))

  add("parentDir", @[paramDef("path", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, os.parentDir(strArg(args, 0))))

  add("fmt", @[paramDef("tmpl", ttyString),
      paramDef("args", ttyObject)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var s = strArg(args, 0)
      if isObjectVal(args[1]):
        for key in objKeys(rt, args[1]):
          let (val, found) = objGetOwn(rt, args[1], key)
          if not found:
            continue
          let valRep =
            if isStringVal(val): strVal(val)
            elif isNumberVal(val) or isBoolVal(val): displayValue(rt, val)
            else: "nil"
          s = s.replace("{" & key & "}", valRep)
      newStr(rt, s))

  add("inc", @[paramDef("x", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(intVal64(args[0]) + 1))

  add("len", @[paramDef("data", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(strByteLen(rt, args[0]))))
  add("len", @[paramDef("data", ttyArray)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(arrLen(args[0]))))
  add("len", @[paramDef("data", ttyAny)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(lenOf(rt, args[0])))

  add("high", @[paramDef("data", ttyAny)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(lenOf(rt, args[0]) - 1))

  add("__dfkupIsUndefined", @[paramDef("v", ttyAny)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isEmpty(args[0]) or isUndefined(args[0])))

  add("__dfkupUfcsMissing", @[paramDef("name", ttyString)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      raise newException(ValueError,
        "no method '" & strArg(args, 0) & "' and no callable field of that name"))

  installCoroutineBuiltins(p, module)
