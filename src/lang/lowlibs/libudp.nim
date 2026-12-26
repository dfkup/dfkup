# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/udp` - UDP sockets for dfkup, on top of powpow
# (pkg/powpow/net/udp). Callback driven like std/ws and std/tcp:
# udpOnData takes a script function, udpRun blocks on the calling
# thread and re-enters script code through VmProcess.callScript.
# A callback that raises stops the loop and the error is re-raised
# from udpRun. udpStop defers the actual stop by one timer tick so
# it is safe inside callbacks; udpClose tears down immediately.
#
# Callback signature (script side):
#   onData: fn(sender, data)   sender is "ip:port" (IPv6 bracketed)

import ../transformers
import std/[strutils]
import pkg/powpow/loop
import pkg/powpow/net/common
import pkg/powpow/net/tcp
import pkg/powpow/net/udp
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  UdpBox = ref object
    p: VmProcess
    rt: Runtime
    sock: UdpSocket
    cbData: Value
    errMsg: string
    stopScheduled: bool

proc getSock(p: VmProcess, rt: Runtime, v: Value): UdpBox =
  let box = unwrapForeign[UdpBox](p, rt, v)
  if box == nil or box.sock == nil:
    raise newException(ValueError, "expected a udp socket")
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

proc noteErr(box: UdpBox, msg: string) =
  if msg.len > 0 and box.errMsg.len == 0:
    box.errMsg = msg

proc scheduleStop(box: UdpBox) =
  ## Deferred stop for use inside callbacks: powpow may still be
  ## mid-dispatch on the datagram that fired the callback.
  ## Idempotent.
  if box.stopScheduled or box.sock == nil:
    return
  box.stopScheduled = true
  let sock = box.sock
  try:
    discard sock.getLoop.addTimer(10) do (id: int):
      try:
        sock.stop()
      except CatchableError:
        discard
  except CatchableError:
    try:
      sock.stop()
    except CatchableError:
      discard

proc senderString(sa: Sockaddr_storage): string =
  ## "ip:port" rendering of a datagram sender (IPv6 bracketed).
  ## The port sits at offset 2 in both sockaddr_in layouts.
  let ip = formatIp(sa)
  let p = cast[ptr Sockaddr_in](unsafeAddr sa)[].sin_port.uint16
  let port = int((p shr 8) or (p shl 8))
  if ':' in ip:
    "[" & ip & "]:" & $port
  else:
    ip & ":" & $port

proc fireData(box: UdpBox, sender: Sockaddr_storage,
    data: openArray[byte]) =
  if not hasCb(box.cbData):
    return
  let err = invoke(box.p, box.rt, box.cbData,
    [newStr(box.rt, senderString(sender)),
     newStr(box.rt, bytesToStr(data))])
  if err.len > 0:
    noteErr(box, err)
    scheduleStop(box)

proc makeBound(p: VmProcess, rt: Runtime, address: string,
    port: int): Value =
  let box = UdpBox(p: p, rt: rt)
  box.sock = bindUdp(address, port,
    proc (sender: Sockaddr_storage, data: openArray[byte]) =
      fireData(box, sender, data))
  p.wrapForeign(rt, box)

proc makeConnected(p: VmProcess, rt: Runtime, address: string,
    port: int): Value =
  let box = UdpBox(p: p, rt: rt)
  box.sock = connectUdp(address, port,
    proc (sender: Sockaddr_storage, data: openArray[byte]) =
      fireData(box, sender, data))
  p.wrapForeign(rt, box)

proc initUdp*(script: Script, module: Module, p: VmProcess) =

  add("udpBind", @[paramDef("address", ttyString),
      paramDef("port", ttyInt)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      makeBound(p, rt, strVal(args[0]), int(intVal64(args[1]))))

  add("udpBind", @[paramDef("port", ttyInt)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      makeBound(p, rt, "0.0.0.0", int(intVal64(args[0]))))

  add("udpConnect", @[paramDef("address", ttyString),
      paramDef("port", ttyInt)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      makeConnected(p, rt, strVal(args[0]), int(intVal64(args[1]))))

  add("udpOnData", @[paramDef("sock", ttyPointer),
      paramDef("fn", ttyProc)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      setCb(p, rt, p.getSock(rt, args[0]).cbData, args[1])
      emptyValue())

  add("udpSendTo", @[paramDef("sock", ttyPointer),
      paramDef("data", ttyString), paramDef("address", ttyString),
      paramDef("port", ttyInt)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(p.getSock(rt, args[0]).sock.sendTo(
        strVal(args[1]), strVal(args[2]), int(intVal64(args[3]))))))

  add("udpSend", @[paramDef("sock", ttyPointer),
      paramDef("data", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(int64(p.getSock(rt, args[0]).sock.send(strVal(args[1])))))

  add("udpRun", @[paramDef("sock", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getSock(rt, args[0])
      box.rt = rt
      box.sock.run()
      if box.errMsg.len > 0:
        raise newException(ValueError, box.errMsg)
      emptyValue())

  add("udpStop", @[paramDef("sock", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      scheduleStop(p.getSock(rt, args[0]))
      emptyValue())

  add("udpClose", @[paramDef("sock", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.getSock(rt, args[0]).sock.close()
      emptyValue())
