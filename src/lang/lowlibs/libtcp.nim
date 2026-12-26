# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/tcp` - TCP servers and clients for dfkup, on top of powpow
# (pkg/powpow/net/tcp). Callback driven like std/ws: setters take
# script functions, tcpServe/tcpClientRun block on the calling
# thread and re-enter script callbacks through
# VmProcess.callScript. A callback that raises stops the loop and
# the error is re-raised from the blocking call. tcpStop is
# deferred by one timer tick so it is safe inside callbacks.
#
# Callback signatures (script side):
#   onAccept:  fn(conn)
#   onConnect: fn(conn)
#   onData:    fn(conn, data)
#   onClose:   fn(conn)
#   onError:   fn(err)          (client only)

import ../transformers
import std/[strutils]
import pkg/powpow/loop
import pkg/powpow/net/tcp
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  TcpConnBox = ref object
    conn: Connection

  TcpServerBox = ref object
    p: VmProcess
    rt: Runtime
    srv: TcpServer
    cbAccept: Value
    cbData: Value
    cbClose: Value
    errMsg: string
    stopScheduled: bool

  TcpClientBox = ref object
    p: VmProcess
    rt: Runtime
    loop: Loop
    conn: Connection
    armed: bool
    cbConnect: Value
    cbData: Value
    cbClose: Value
    cbErr: Value
    errMsg: string

proc connBox(p: VmProcess, rt: Runtime, conn: Connection): Value =
  p.wrapForeign(rt, TcpConnBox(conn: conn))

proc getConn(p: VmProcess, rt: Runtime, v: Value): Connection =
  let box = unwrapForeign[TcpConnBox](p, rt, v)
  if box == nil or box.conn == nil:
    raise newException(ValueError, "expected a tcp connection")
  box.conn

proc getServer(p: VmProcess, rt: Runtime, v: Value): TcpServerBox =
  let box = unwrapForeign[TcpServerBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a tcp server")
  box

proc getClient(p: VmProcess, rt: Runtime, v: Value): TcpClientBox =
  let box = unwrapForeign[TcpClientBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a tcp client")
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

proc invoke(p: VmProcess, rt: Runtime, cb: Value,
    args: openArray[Value]): string =
  ## Call a script callback with every argument rooted across the
  ## call (fresh cells are not GC-rooted by the backend). Returns
  ## "" on success, the error message on failure.
  for a in args:
    discard pushRoot(rt, a)
  try:
    discard p.callScript(cb, args)
  except CatchableError as e:
    result = e.msg
  for a in args:
    discard popRoot(rt)

proc noteErr(box: TcpServerBox, msg: string) =
  if msg.len > 0 and box.errMsg.len == 0:
    box.errMsg = msg

proc noteErr(box: TcpClientBox, msg: string) =
  if msg.len > 0 and box.errMsg.len == 0:
    box.errMsg = msg

proc scheduleServerStop(box: TcpServerBox) =
  ## Deferred stop for use inside callbacks: powpow may still be
  ## mid-dispatch on the frame that fired the callback. Idempotent.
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

proc stopClientLoop(box: TcpClientBox) =
  try:
    if box.conn != nil:
      box.conn.close()
  except CatchableError:
    discard
  try:
    box.loop.stop()
  except CatchableError:
    discard

# ---- server callbacks ----

proc fireServerAccept(box: TcpServerBox, conn: Connection) =
  if not hasCb(box.cbAccept):
    return
  let err = invoke(box.p, box.rt, box.cbAccept,
    [connBox(box.p, box.rt, conn)])
  if err.len > 0:
    noteErr(box, err)
    scheduleServerStop(box)

proc fireServerData(box: TcpServerBox, conn: Connection,
    data: openArray[byte]) =
  if not hasCb(box.cbData):
    return
  let err = invoke(box.p, box.rt, box.cbData,
    [connBox(box.p, box.rt, conn),
     newStr(box.rt, bytesToStr(data))])
  if err.len > 0:
    noteErr(box, err)
    scheduleServerStop(box)

proc fireServerClose(box: TcpServerBox, conn: Connection) =
  if not hasCb(box.cbClose):
    return
  let err = invoke(box.p, box.rt, box.cbClose,
    [connBox(box.p, box.rt, conn)])
  if err.len > 0:
    noteErr(box, err)
    scheduleServerStop(box)

# ---- client callbacks ----

proc fireClientConnect(box: TcpClientBox, conn: Connection) =
  box.conn = conn
  if not hasCb(box.cbConnect):
    return
  let err = invoke(box.p, box.rt, box.cbConnect,
    [connBox(box.p, box.rt, conn)])
  if err.len > 0:
    noteErr(box, err)
    stopClientLoop(box)

proc fireClientData(box: TcpClientBox, conn: Connection,
    data: openArray[byte]) =
  if not hasCb(box.cbData):
    return
  let err = invoke(box.p, box.rt, box.cbData,
    [connBox(box.p, box.rt, conn),
     newStr(box.rt, bytesToStr(data))])
  if err.len > 0:
    noteErr(box, err)
    stopClientLoop(box)

proc fireClientClose(box: TcpClientBox, conn: Connection) =
  if not hasCb(box.cbClose):
    return
  let err = invoke(box.p, box.rt, box.cbClose,
    [connBox(box.p, box.rt, conn)])
  if err.len > 0:
    noteErr(box, err)
    stopClientLoop(box)

proc fireClientError(box: TcpClientBox, err: string) =
  if not hasCb(box.cbErr):
    return
  let callErr = invoke(box.p, box.rt, box.cbErr,
    [newStr(box.rt, err)])
  if callErr.len > 0:
    noteErr(box, callErr)
    stopClientLoop(box)

proc initTcp*(script: Script, module: Module, p: VmProcess) =

  # ---- server ----

  add("newTcpServer", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = TcpServerBox(p: p, rt: rt)
      box.srv = newTcpServer(
        proc (conn: Connection, data: openArray[byte]) =
          fireServerData(box, conn, data),
        proc (conn: Connection) =
          fireServerAccept(box, conn),
        proc (conn: Connection) =
          fireServerClose(box, conn))
      p.wrapForeign(rt, box))

  add("tcpOnAccept", @[paramDef("srv", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getServer(rt, args[0]).cbAccept, args[1])
      emptyValue())

  add("tcpOnData", @[paramDef("srv", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getServer(rt, args[0]).cbData, args[1])
      emptyValue())

  add("tcpOnClose", @[paramDef("srv", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getServer(rt, args[0]).cbClose, args[1])
      emptyValue())

  add("tcpListen", @[paramDef("srv", ttyPointer),
      paramDef("address", ttyString), paramDef("port", ttyInt)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getServer(rt, args[0]).srv.listen(strVal(args[1]),
        int(intVal64(args[2])))
      emptyValue())

  add("tcpListen", @[paramDef("srv", ttyPointer),
      paramDef("port", ttyInt)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getServer(rt, args[0]).srv.listen("0.0.0.0",
        int(intVal64(args[1])))
      emptyValue())

  add("tcpServe", @[paramDef("srv", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getServer(rt, args[0])
      box.rt = rt
      box.srv.run()
      if box.errMsg.len > 0:
        raise newException(ValueError, box.errMsg)
      emptyValue())

  add("tcpStop", @[paramDef("srv", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      scheduleServerStop(p.getServer(rt, args[0]))
      emptyValue())

  # ---- client ----

  add("newTcpClient", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, TcpClientBox(p: p, rt: rt, loop: newLoop())))

  add("tcpClientOnConnect", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbConnect, args[1])
      emptyValue())

  add("tcpClientOnData", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbData, args[1])
      emptyValue())

  add("tcpClientOnClose", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbClose, args[1])
      emptyValue())

  add("tcpClientOnError", @[paramDef("cli", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getClient(rt, args[0]).cbErr, args[1])
      emptyValue())

  add("tcpClientConnect", @[paramDef("cli", ttyPointer),
      paramDef("address", ttyString), paramDef("port", ttyInt)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getClient(rt, args[0])
      if box.armed:
        return newBool(false)
      box.armed = true
      box.loop.connect(strVal(args[1]), int(intVal64(args[2])),
        proc (conn: Connection) =
          fireClientConnect(box, conn),
        proc (conn: Connection, data: openArray[byte]) =
          fireClientData(box, conn, data),
        proc (conn: Connection) =
          fireClientClose(box, conn),
        proc (err: string) =
          fireClientError(box, err))
      newBool(true))

  add("tcpClientRun", @[paramDef("cli", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getClient(rt, args[0])
      box.rt = rt
      box.loop.run()
      if box.errMsg.len > 0:
        raise newException(ValueError, box.errMsg)
      emptyValue())

  add("tcpClientClose", @[paramDef("cli", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      stopClientLoop(p.getClient(rt, args[0]))
      emptyValue())

  add("tcpClientIsConnected", @[paramDef("cli", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getClient(rt, args[0])
      newBool(box.conn != nil and box.conn.state == Connected))

  add("tcpClientSend", @[paramDef("cli", ttyPointer),
      paramDef("data", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getClient(rt, args[0])
      if box.conn != nil and box.conn.state == Connected:
        newInt(int64(box.conn.send(strVal(args[1]))))
      else:
        newInt(0'i64))

  # ---- connection ----

  add("tcpSend", @[paramDef("conn", ttyPointer),
      paramDef("data", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(p.getConn(rt, args[0]).send(strVal(args[1])))))

  add("tcpClose", @[paramDef("conn", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).close()
      emptyValue())

  add("tcpIsOpen", @[paramDef("conn", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(p.getConn(rt, args[0]).state == Connected))

  add("tcpPeer", @[paramDef("conn", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getConn(rt, args[0]).getClientIp()))

  add("tcpSetNoDelay", @[paramDef("conn", ttyPointer),
      paramDef("on", ttyBool)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getConn(rt, args[0]).setNoDelay(boolValB(args[1]))
      emptyValue())
