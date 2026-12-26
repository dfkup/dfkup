# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/http` - minimal HTTP server for dfkup, on powpow's
# HttpServer (previously supranim's webserver wrapper; supranim is
# no longer a dependency). `listen(server, port, callback)` blocks
# serving on the calling thread; the script callback
# `fn(path, method): string` runs per request and its return value
# is the 200 text/plain response body. A raising callback stops
# the server (deferred one timer tick) and the error is re-raised
# from `listen`. Routing is the script's job (match on path); a
# router can be written in dfkup when needed.

import ../transformers
import std/strutils
import std/httpcore except HttpMethod
import pkg/powpow
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  HttpServerBox = ref object
    p: VmProcess
    rt: Runtime
    srv: HttpServer
    cb: Value
    errMsg: string
    stopScheduled: bool

proc getServer(p: VmProcess, rt: Runtime, v: Value): HttpServerBox =
  let box = unwrapForeign[HttpServerBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a web server")
  box

proc noteErr(box: HttpServerBox, msg: string) =
  if msg.len > 0 and box.errMsg.len == 0:
    box.errMsg = msg

proc scheduleStop(box: HttpServerBox) =
  ## Stop the loop from inside a callback without tearing it down
  ## mid-response: deferred to a timer tick after the callback
  ## returns. Idempotent.
  if box.stopScheduled or box.srv == nil:
    return
  box.stopScheduled = true
  let srv = box.srv
  try:
    discard srv.getLoop.addTimer(10) do (id: int):
      try:
        srv.getLoop.stop()
      except CatchableError:
        discard
  except CatchableError:
    try:
      srv.getLoop.stop()
    except CatchableError:
      discard

proc fireHttp(box: HttpServerBox, req: HttpRequest, res: HttpResponse) =
  {.gcsafe.}:
    var body = ""
    if not isEmpty(box.cb) and not isNull(box.cb) and
        not isUndefined(box.cb):
      # getPath is a lent view into the parser buffer (recycled
      # after dispatch); copy it before re-entering the VM.
      let pathCopy = string(req.getPath())
      let meth = $req.getMethod()
      let pathV = newStr(box.rt, pathCopy)
      let methV = newStr(box.rt, meth)
      discard pushRoot(box.rt, pathV)
      discard pushRoot(box.rt, methV)
      var err = ""
      try:
        let rv = box.p.callScript(box.cb, [pathV, methV])
        if isStringVal(rv):
          body = strVal(rv)
      except CatchableError as e:
        err = e.msg
      discard popRoot(box.rt)
      discard popRoot(box.rt)
      if err.len > 0:
        noteErr(box, err)
    discard res.status(Http200)
    discard res.header("Content-Type", "text/plain")
    res.send(body)
    if box.errMsg.len > 0:
      scheduleStop(box)

proc initHttp*(script: Script, module: Module, p: VmProcess) =
  discard newPointerType(module, "WebServer", module.sym("pointer"))
  discard newPointerType(module, "Request", module.sym("pointer"))

  add("newWebServer", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = HttpServerBox(p: p, rt: rt, srv: newHttpServer())
      p.wrapForeign(rt, box))

  add("listen",
    @[paramDef("server", ttyPointer), paramDef("port", ttyInt),
      paramDef("callback", ttyProc)],
    ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getServer(rt, args[0])
      box.rt = rt
      box.cb = args[2]
      p.rootValue(rt, args[2])
      box.srv.start(
        proc (req: HttpRequest, res: HttpResponse) {.gcsafe.} =
          fireHttp(box, req, res),
        Port(int(intVal64(args[1]))))
      try:
        box.srv.close()
      except CatchableError:
        discard
      if box.errMsg.len > 0:
        raise newException(ValueError, box.errMsg)
      emptyValue())
