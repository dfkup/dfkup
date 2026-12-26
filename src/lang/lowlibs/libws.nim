# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/ws` - WebSocket client and standalone server for dfkup, on
# top of powpow (pkg/powpow/ws: the WsClient facade plus the
# standalone WsServer from proto/ws). Both sides are callback
# driven: register script functions with the wsOn*/wsClientOn*
# setters, then block in wsServe/wsClientRun while the powpow loop
# runs on this thread and re-enters script code through
# VmProcess.callScript. A callback that raises stops the loop; the
# error is re-raised from the blocking call once it returns.
#
# Callback signatures (script side):
#   onOpen:    fn(conn)
#   onMessage: fn(conn, kind, data)   kind: "text" | "binary" |
#                                        "ping" | "pong" | "close"
#   onClose:   fn(conn, code, reason)
#   onError:   fn(conn, err)

import ../transformers
import std/[strutils]
import pkg/powpow/ws
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  WsConnBox = ref object
    conn: WsConnection

  WsServerBox = ref object
    p: VmProcess
    rt: Runtime
    srv: WsServer
    cbOpen: Value
    cbMsg: Value
    cbClose: Value
    cbErr: Value
    errMsg: string
    stopScheduled: bool

  WsClientBox = ref object
    p: VmProcess
    rt: Runtime
    cli: WsClient
    cbOpen: Value
    cbMsg: Value
    cbClose: Value
    cbErr: Value
    errMsg: string

proc connBox(p: VmProcess, rt: Runtime, ws: WsConnection): Value =
  p.wrapForeign(rt, WsConnBox(conn: ws))

proc getConn(p: VmProcess, rt: Runtime, v: Value): WsConnection =
  let box = unwrapForeign[WsConnBox](p, rt, v)
  if box == nil or box.conn == nil:
    raise newException(ValueError, "expected a websocket connection")
  box.conn

proc getServer(p: VmProcess, rt: Runtime, v: Value): WsServerBox =
  let box = unwrapForeign[WsServerBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a websocket server")
  box

proc getClient(p: VmProcess, rt: Runtime, v: Value): WsClientBox =
  let box = unwrapForeign[WsClientBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a websocket client")
  box

proc hasCb(v: Value): bool {.inline.} =
  not isEmpty(v) and not isNull(v) and not isUndefined(v)

proc setCb(p: VmProcess, rt: Runtime, field: var Value, v: Value) =
  field = v
  p.rootValue(rt, v)

proc bytesToStr(data: openArray[byte]): string =
  result = newString(data.len)
  if data.len > 0:
    copyMem(addr result[0], unsafeAddr data[0], data.len)

proc strToBytes(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  if s.len > 0:
    copyMem(unsafeAddr result[0], unsafeAddr s[0], s.len)

proc kindStr(kind: WsFrameKind): string =
  case kind
  of wsText: "text"
  of wsBinary: "binary"
  of wsPing: "ping"
  of wsPong: "pong"
  of wsClose: "close"
  of wsContinuation: "continuation"

proc noteErr(box: WsServerBox, msg: string) =
  if msg.len > 0 and box.errMsg.len == 0:
    box.errMsg = msg

proc invoke(p: VmProcess, rt: Runtime, cb: Value,
    args: openArray[Value]): string =
  ## Call a script callback with every argument rooted across the
  ## call. Freshly allocated cells are not GC-rooted by the backend,
  ## so an unrooted string argument can be collected or moved
  ## before the callback reads it (observed as a same-content
  ## string failing script-side == against a literal). Returns ""
  ## on success, the error message on failure.
  for a in args:
    discard pushRoot(rt, a)
  try:
    discard p.callScript(cb, args)
  except CatchableError as e:
    result = e.msg
  for a in args:
    discard popRoot(rt)

proc scheduleServerStop(box: WsServerBox) =
  ## Stop a WsServer from inside a callback without tearing it down
  ## mid-dispatch: powpow is still processing the frame that fired
  ## the callback (e.g. flushing a close frame), so the actual stop
  ## is deferred to a timer tick after the callback returns.
  ## Idempotent: repeated stops (message + close handlers) are fine.
  if box.stopScheduled or box.srv == nil:
    return
  box.stopScheduled = true
  let srv = box.srv
  try:
    discard srv.getLoop.addTimer(10) do (id: int):
      try:
        srv.stop()
      except CatchableError:
        discard
  except CatchableError:
    try:
      srv.stop()
    except CatchableError:
      discard

proc fireServerOpen(box: WsServerBox, ws: WsConnection) =
  if not hasCb(box.cbOpen):
    return
  let err = invoke(box.p, box.rt, box.cbOpen,
    [connBox(box.p, box.rt, ws)])
  if err.len > 0:
    noteErr(box, err)
    scheduleServerStop(box)

proc fireServerMessage(box: WsServerBox, ws: WsConnection,
    kind: WsFrameKind, data: openArray[byte]) =
  if not hasCb(box.cbMsg):
    return
  let err = invoke(box.p, box.rt, box.cbMsg,
    [connBox(box.p, box.rt, ws),
     newStr(box.rt, kindStr(kind)),
     newStr(box.rt, bytesToStr(data))])
  if err.len > 0:
    noteErr(box, err)
    scheduleServerStop(box)

proc fireServerClose(box: WsServerBox, ws: WsConnection,
    code: int, reason: string) =
  if not hasCb(box.cbClose):
    return
  let err = invoke(box.p, box.rt, box.cbClose,
    [connBox(box.p, box.rt, ws),
     newInt(int64(code)),
     newStr(box.rt, reason)])
  if err.len > 0:
    noteErr(box, err)
    scheduleServerStop(box)

proc fireServerError(box: WsServerBox, ws: WsConnection, err: string) =
  if not hasCb(box.cbErr):
    return
  let callErr = invoke(box.p, box.rt, box.cbErr,
    [connBox(box.p, box.rt, ws), newStr(box.rt, err)])
  if callErr.len > 0:
    noteErr(box, callErr)
    scheduleServerStop(box)

proc noteErr(box: WsClientBox, msg: string) =
  if msg.len > 0 and box.errMsg.len == 0:
    box.errMsg = msg

proc fireClientOpen(box: WsClientBox, ws: WsConnection) =
  if not hasCb(box.cbOpen):
    return
  let err = invoke(box.p, box.rt, box.cbOpen,
    [connBox(box.p, box.rt, ws)])
  if err.len > 0:
    noteErr(box, err)
    try:
      box.cli.close()
    except CatchableError:
      discard

proc fireClientMessage(box: WsClientBox, ws: WsConnection,
    kind: WsFrameKind, data: openArray[byte]) =
  if not hasCb(box.cbMsg):
    return
  let err = invoke(box.p, box.rt, box.cbMsg,
    [connBox(box.p, box.rt, ws),
     newStr(box.rt, kindStr(kind)),
     newStr(box.rt, bytesToStr(data))])
  if err.len > 0:
    noteErr(box, err)
    try:
      box.cli.close()
    except CatchableError:
      discard

proc fireClientClose(box: WsClientBox, ws: WsConnection,
    code: int, reason: string) =
  if not hasCb(box.cbClose):
    return
  let err = invoke(box.p, box.rt, box.cbClose,
    [connBox(box.p, box.rt, ws),
     newInt(int64(code)),
     newStr(box.rt, reason)])
  if err.len > 0:
    noteErr(box, err)
    try:
      box.cli.close()
    except CatchableError:
      discard

proc fireClientError(box: WsClientBox, ws: WsConnection, err: string) =
  if not hasCb(box.cbErr):
    return
  let callErr = invoke(box.p, box.rt, box.cbErr,
    [connBox(box.p, box.rt, ws), newStr(box.rt, err)])
  if callErr.len > 0:
    noteErr(box, callErr)
    try:
      box.cli.close()
    except CatchableError:
      discard

proc initWs*(script: Script, module: Module, p: VmProcess) =

  # ---- server ----

  add("newWsServer", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = WsServerBox(p: p, rt: rt)
      let srv = newWsServer()
      box.srv = srv
      srv.onOpen(proc (ws: WsConnection) =
        fireServerOpen(box, ws))
      srv.onMessage(proc (ws: WsConnection, kind: WsFrameKind,
          data: openArray[byte]) =
        fireServerMessage(box, ws, kind, data))
      srv.onClose(proc (ws: WsConnection, code: int, reason: string) =
        fireServerClose(box, ws, code, reason))
      srv.onError(proc (ws: WsConnection, err: string) =
        fireServerError(box, ws, err))
      p.wrapForeign(rt, box))

  add("wsOnOpen", @[paramDef("srv", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getServer(rt, args[0]).cbOpen, args[1])
      emptyValue())

  add("wsOnMessage", @[paramDef("srv", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getServer(rt, args[0]).cbMsg, args[1])
      emptyValue())

  add("wsOnClose", @[paramDef("srv", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getServer(rt, args[0]).cbClose, args[1])
      emptyValue())

  add("wsOnError", @[paramDef("srv", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getServer(rt, args[0]).cbErr, args[1])
      emptyValue())

  add("wsListen", @[paramDef("srv", ttyPointer),
      paramDef("address", ttyString), paramDef("port", ttyInt)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getServer(rt, args[0]).srv.listen(strVal(args[1]),
        int(intVal64(args[2])))
      emptyValue())

  add("wsListen", @[paramDef("srv", ttyPointer),
      paramDef("port", ttyInt)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getServer(rt, args[0]).srv.listen("0.0.0.0",
        int(intVal64(args[1])))
      emptyValue())

  add("wsServe", @[paramDef("srv", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getServer(rt, args[0])
      box.rt = rt
      box.srv.start()
      if box.errMsg.len > 0:
        raise newException(ValueError, box.errMsg)
      emptyValue())

  add("wsStop", @[paramDef("srv", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      scheduleServerStop(p.getServer(rt, args[0]))
      emptyValue())

  # ---- client ----

  add("newWsClient", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = WsClientBox(p: p, rt: rt)
      let cli = newWsClient()
      box.cli = cli
      cli.onOpen(proc (ws: WsConnection) =
        fireClientOpen(box, ws))
      cli.onMessage(proc (ws: WsConnection, kind: WsFrameKind,
          data: openArray[byte]) =
        fireClientMessage(box, ws, kind, data))
      cli.onClose(proc (ws: WsConnection, code: int, reason: string) =
        fireClientClose(box, ws, code, reason))
      cli.onError(proc (ws: WsConnection, err: string) =
        fireClientError(box, ws, err))
      p.wrapForeign(rt, box))

  add("newWsClient", @[paramDef("maxRetries", ttyInt),
      paramDef("backoffStartMs", ttyInt),
      paramDef("backoffMaxMs", ttyInt)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = WsClientBox(p: p, rt: rt)
      let cli = newWsClient(WsReconnectPolicy(
        maxRetries: int(intVal64(args[0])),
        backoffStartMs: int(intVal64(args[1])),
        backoffMaxMs: int(intVal64(args[2])),
        jitter: 0.25))
      box.cli = cli
      cli.onOpen(proc (ws: WsConnection) =
        fireClientOpen(box, ws))
      cli.onMessage(proc (ws: WsConnection, kind: WsFrameKind,
          data: openArray[byte]) =
        fireClientMessage(box, ws, kind, data))
      cli.onClose(proc (ws: WsConnection, code: int, reason: string) =
        fireClientClose(box, ws, code, reason))
      cli.onError(proc (ws: WsConnection, err: string) =
        fireClientError(box, ws, err))
      p.wrapForeign(rt, box))

  add("wsClientOnOpen", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbOpen, args[1])
      emptyValue())

  add("wsClientOnMessage", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbMsg, args[1])
      emptyValue())

  add("wsClientOnClose", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbClose, args[1])
      emptyValue())

  add("wsClientOnError", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbErr, args[1])
      emptyValue())

  add("wsClientConnect", @[paramDef("cli", ttyPointer),
      paramDef("url", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      try:
        newBool(p.getClient(rt, args[0]).cli.connect(strVal(args[1])))
      except WsError as e:
        raise newException(ValueError, "wsClientConnect: " & e.msg))

  add("wsClientRun", @[paramDef("cli", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getClient(rt, args[0])
      box.rt = rt
      box.cli.run()
      if box.errMsg.len > 0:
        raise newException(ValueError, box.errMsg)
      emptyValue())

  add("wsClientClose", @[paramDef("cli", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getClient(rt, args[0]).cli.close()
      emptyValue())

  add("wsClientIsConnected", @[paramDef("cli", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.getClient(rt, args[0]).cli.isConnected()))

  add("wsClientSend", @[paramDef("cli", ttyPointer),
      paramDef("text", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getClient(rt, args[0]).cli.sendMessage(strVal(args[1]))
      emptyValue())

  # ---- connection ----

  add("wsSend", @[paramDef("conn", ttyPointer),
      paramDef("text", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).sendText(strVal(args[1]))
      emptyValue())

  add("wsSendBinary", @[paramDef("conn", ttyPointer),
      paramDef("data", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).sendBinary(strToBytes(strVal(args[1])))
      emptyValue())

  add("wsPing", @[paramDef("conn", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).sendPing()
      emptyValue())

  add("wsPing", @[paramDef("conn", ttyPointer),
      paramDef("data", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).sendPing(
        strToBytes(strVal(args[1])))
      emptyValue())

  add("wsPong", @[paramDef("conn", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).sendPong()
      emptyValue())

  add("wsPong", @[paramDef("conn", ttyPointer),
      paramDef("data", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).sendPong(
        strToBytes(strVal(args[1])))
      emptyValue())

  add("wsClose", @[paramDef("conn", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).closeWs()
      emptyValue())

  add("wsClose", @[paramDef("conn", ttyPointer),
      paramDef("code", ttyInt)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).closeWs(int(intVal64(args[1])))
      emptyValue())

  add("wsClose", @[paramDef("conn", ttyPointer),
      paramDef("code", ttyInt), paramDef("reason", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).closeWs(int(intVal64(args[1])),
        strVal(args[2]))
      emptyValue())

  add("wsIsOpen", @[paramDef("conn", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.getConn(rt, args[0]).isEstablished()))
