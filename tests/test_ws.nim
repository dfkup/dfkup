import std/[unittest, strutils]
import pkg/powpow/ws
import ../src/dfkup

# Network peers run in Nim threads on the powpow side; the dfkup
# side under test runs through exec() on the main thread and blocks
# in its wsServe/wsClientRun loop until the scripted conversation
# completes. Threads talk to the test body over a channel only.

var peerChan: Channel[string]

# Process-lifetime channel: peer threads may still send after a
# failed test, and sending on a closed channel crashes the whole
# test process. Tests drain leftovers instead of closing it.
open(peerChan, 64)

proc wsEchoServerBody(port: int)
proc wsPeerClientBody(port: int)

proc wsEchoServerThread(port: int) {.thread.} =
  {.gcsafe.}:
    wsEchoServerBody(port)

proc wsEchoServerBody(port: int) =
  let wss = newWsServer()
  wss.onMessage do (ws: WsConnection, kind: WsFrameKind,
      data: openArray[byte]):
    if kind == wsText:
      let m = cast[string](@data)
      peerChan.send("msg:" & m)
      ws.sendText("echo: " & m)
      if m == "done":
        discard wss.getLoop.addTimer(10) do (id: int):
          wss.stop()
  wss.listen("127.0.0.1", port)
  peerChan.send("ready")
  wss.start()
  peerChan.send("stopped")

proc wsPeerClientThread(port: int) {.thread.} =
  {.gcsafe.}:
    wsPeerClientBody(port)

proc wsPeerClientBody(port: int) =
  let cli = newWsClient(WsReconnectPolicy(
    maxRetries: 30, backoffStartMs: 100, backoffMaxMs: 500, jitter: 0.0))
  cli.onOpen do (ws: WsConnection):
    peerChan.send("open")
    ws.sendText("ping-x")
  cli.onMessage do (ws: WsConnection, kind: WsFrameKind,
      data: openArray[byte]):
    if kind == wsText:
      let m = cast[string](@data)
      peerChan.send("got:" & m)
      if m == "echo: ping-x":
        ws.sendText("bye")
      elif m == "echo: bye":
        cli.close()
  cli.onError do (ws: WsConnection, err: string):
    peerChan.send("err:" & err)
  discard cli.connect("ws://127.0.0.1:" & $port & "/")
  peerChan.send("armed")
  cli.run()
  peerChan.send("client-done")

proc drainPeer(): seq[string] =
  result = @[]
  while true:
    let (ok, m) = peerChan.tryRecv()
    if not ok:
      break
    result.add(m)

proc run(code: string): string =
  exec(code, "test_ws", true, false)

suite "Stdlib - std/ws client against a powpow server":
  test "connect, send, echo, done, clean close":
    discard drainPeer()
    var th: Thread[int]
    createThread(th, wsEchoServerThread, 19101)
    check peerChan.recv() == "ready"
    let outp = run("""
import "std/ws"
import "std/strings"

var cli = newWsClient(5, 100, 500)

fn onOpen(conn: pointer) =
  wsSend(conn, "hello ws")

fn onMessage(conn: pointer, kind: string, data: string) =
  assert kind == "text"
  if data == "echo: hello ws":
    wsSend(conn, "done")
  elif data == "echo: done":
    wsClose(conn, 1000, "bye")

fn onClose(conn: pointer, code: int, reason: string) =
  assert code == 1000
  wsClientClose(cli)

wsClientOnOpen(cli, onOpen)
wsClientOnMessage(cli, onMessage)
wsClientOnClose(cli, onClose)
assert wsClientConnect(cli, "ws://127.0.0.1:19101/chat")
wsClientRun(cli)
"ok"
""")
    check outp == "ok"
    joinThread(th)
    let ev = drainPeer()
    check "msg:hello ws" in ev
    check "msg:done" in ev
    check "stopped" in ev

suite "Stdlib - std/ws server against a powpow client":
  test "accept, echo both messages, stop from callback":
    discard drainPeer()
    var th: Thread[int]
    createThread(th, wsPeerClientThread, 19102)
    let outp = run("""
import "std/ws"

var srv = newWsServer()

fn onMessage(conn: pointer, kind: string, data: string) =
  assert kind == "text"
  wsSend(conn, "echo: " & data)
  if data == "bye":
    wsStop(srv)

fn onClose(conn: pointer, code: int, reason: string) =
  wsStop(srv)

wsOnMessage(srv, onMessage)
wsOnClose(srv, onClose)
wsListen(srv, "127.0.0.1", 19102)
wsServe(srv)
"served"
""")
    check outp == "served"
    joinThread(th)
    let ev = drainPeer()
    check "got:echo: ping-x" in ev
    check "got:echo: bye" in ev
    check "client-done" in ev

suite "Stdlib - std/ws errors":
  test "malformed scheme raises":
    try:
      discard run("""
import "std/ws"

var cli = newWsClient()
wsClientConnect(cli, "http://example.com/chat")
""")
      fail()
    except DfkupError as e:
      check "wsClientConnect" in e.msg

  test "unreachable endpoint returns after retries give up":
    let outp = run("""
import "std/ws"

var cli = newWsClient(1, 10, 20)
discard wsClientConnect(cli, "ws://127.0.0.1:19103/nope")
wsClientRun(cli)
"done"
""")
    check outp == "done"
