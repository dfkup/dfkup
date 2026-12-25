# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[net, httpcore]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols
import pkg/supranim/network/webserver

import ../valuebridge
import ../vmprocess

type
  DfkupWebServer = ref object
    inner: WebServer
    callback: Value

var hostProcess: VmProcess
var httpCallback: Value
var httpRt: Runtime

proc httpOnRequest(req: var Request) {.nimcall, gcsafe.} =
  {.gcsafe.}:
    var body = ""
    if not isEmpty(httpCallback) and not isNull(httpCallback):
      let path = if req.path.len == 0: "/" else: req.path
      let methStr = $req.httpMethod
      let meth = if methStr.len == 0: "GET" else: methStr
      try:
        let pathV = newStr(httpRt, path)
        let methV = newStr(httpRt, meth)
        let rv = hostProcess.callScript(httpCallback, [pathV, methV])
        if isStringVal(rv):
          body = strVal(rv)
      except CatchableError:
        body = ""
    req.send(Http200, body,
      newHttpHeaders([("Content-Type", "text/plain")]))

proc setHttpHostVm*(p: VmProcess) =
  ## Point this image's callback dispatch at the host process. The
  ## host calls it after creating its session (via the stdlib_loader
  ## VM hook); the server loop runs inside the `listen` host proc, so
  ## request callbacks re-enter the VM reentrantly on this thread.
  hostProcess = p

proc getServer(p: VmProcess, rt: Runtime, v: Value): DfkupWebServer =
  let box = unwrapForeign[DfkupWebServer](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a web server")
  box

proc initHttp*(script: Script, module: Module, p: VmProcess) =
  discard newPointerType(module, "WebServer", module.sym("pointer"))
  discard newPointerType(module, "Request", module.sym("pointer"))


  add("newWebServer", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, DfkupWebServer(inner: newWebServer(Port(8000)))))

  add("listen",
    @[paramDef("server", ttyPointer), paramDef("port", ttyInt),
      paramDef("callback", ttyProc)],
    ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let s = p.getServer(rt, args[0])
      let port = Port(int(intVal64(args[1])))
      s.inner.port = port
      s.callback = args[2]
      httpCallback = args[2]
      httpRt = rt
      p.rootValue(rt, args[2])
      s.inner.start(httpOnRequest)
      emptyValue())
