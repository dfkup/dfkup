import std/[unittest, strutils, os]
import pkg/powpow/loop
import pkg/powpow/net/tcp
import ../src/dfkup

# Peers run in Nim threads on the powpow side; the dfkup side
# blocks in tcpServe/tcpClientRun on the main thread. Threads talk
# to the test body over a channel only.

var peerChan: Channel[string]

# Process-lifetime channel: peer threads may still send after a
# failed test, and sending on a closed channel crashes the whole
# test process. Tests drain leftovers instead of closing it.
open(peerChan, 64)

proc tcpEchoServerBody(port: int)
proc tcpPeerClientBody(port: int)

proc tcpEchoServerThread(port: int) {.thread.} =
  {.gcsafe.}:
    tcpEchoServerBody(port)

proc tcpPeerClientThread(port: int) {.thread.} =
  {.gcsafe.}:
    tcpPeerClientBody(port)

proc tcpEchoServerBody(port: int) =
  var srv: TcpServer
  srv = newTcpServer(
    proc (conn: Connection, data: openArray[byte]) =
      let m = cast[string](@data)
      peerChan.send("msg:" & m)
      discard conn.send("echo:" & m)
      if m == "done":
        discard srv.getLoop.addTimer(10) do (id: int):
          srv.stop(),
    proc (conn: Connection) =
      peerChan.send("accept:" & conn.getClientIp()),
    proc (conn: Connection) =
      peerChan.send("closed"))
  srv.listen("127.0.0.1", port)
  peerChan.send("ready")
  srv.run()
  peerChan.send("stopped")

proc tcpPeerClientBody(port: int) =
  # Retry until the dfkup server is listening (the test body blocks
  # in tcpServe right after creating this thread, and a single
  # connect attempt could race the bind).
  var connected = false
  peerChan.send("armed")
  for attempt in 0 ..< 50:
    let loop = newLoop()
    discard loop.addTimer(10_000) do (id: int):
      loop.stop()
    loop.connect("127.0.0.1", port,
      proc (conn: Connection) =
        connected = true
        peerChan.send("connected")
        discard conn.send("ping-x"),
      proc (conn: Connection, data: openArray[byte]) =
        let m = cast[string](@data)
        peerChan.send("got:" & m)
        if m == "echo:ping-x":
          discard conn.send("bye")
        elif m == "echo:bye":
          conn.close()
          loop.stop(),
      proc (conn: Connection) =
        peerChan.send("closed"),
      proc (err: string) =
        peerChan.send("err:" & err)
        loop.stop())
    loop.run()
    if connected:
      break
    sleep(100)
  peerChan.send("client-done")

proc drainPeer(): seq[string] =
  result = @[]
  while true:
    let (ok, m) = peerChan.tryRecv()
    if not ok:
      break
    result.add(m)

proc run(code: string): string =
  exec(code, "test_tcp", true, false)

suite "Stdlib - std/tcp client against a powpow server":
  test "connect, send, echo, done, clean close":
    discard drainPeer()
    var th: Thread[int]
    createThread(th, tcpEchoServerThread, 19121)
    check peerChan.recv() == "ready"
    let outp = run("""
import "std/tcp"

var cli = newTcpClient()

fn onConnect(conn: pointer) =
  assert tcpIsOpen(conn)
  discard tcpSend(conn, "hello tcp")

fn onData(conn: pointer, data: string) =
  if data == "echo:hello tcp":
    discard tcpSend(conn, "done")
  elif data == "echo:done":
    tcpClientClose(cli)

fn onClose(conn: pointer) =
  tcpClientClose(cli)

tcpClientOnConnect(cli, onConnect)
tcpClientOnData(cli, onData)
tcpClientOnClose(cli, onClose)
assert tcpClientConnect(cli, "127.0.0.1", 19121)
tcpClientRun(cli)
"ok"
""")
    check outp == "ok"
    joinThread(th)
    let ev = drainPeer()
    check "accept:127.0.0.1" in ev
    check "msg:hello tcp" in ev
    check "msg:done" in ev
    check "stopped" in ev

suite "Stdlib - std/tcp server against a powpow client":
  test "accept, echo both messages, stop from callback":
    discard drainPeer()
    var th: Thread[int]
    createThread(th, tcpPeerClientThread, 19122)
    let outp = run("""
import "std/tcp"

var srv = newTcpServer()

fn onData(conn: pointer, data: string) =
  discard tcpSend(conn, "echo:" & data)
  if data == "bye":
    tcpStop(srv)

tcpOnData(srv, onData)
tcpListen(srv, "127.0.0.1", 19122)
tcpServe(srv)
"served"
""")
    check outp == "served"
    joinThread(th)
    let ev = drainPeer()
    check "got:echo:ping-x" in ev
    check "got:echo:bye" in ev
    check "client-done" in ev

suite "Stdlib - std/tcp errors":
  test "unreachable endpoint reports through onError and run returns":
    let outp = run("""
import "std/tcp"

var cli = newTcpClient()
var sawError = false

fn onError(err: string) =
  sawError = true
  tcpClientClose(cli)

tcpClientOnError(cli, onError)
discard tcpClientConnect(cli, "127.0.0.1", 19123)
tcpClientRun(cli)
if sawError:
  "done"
else:
  "no-error"
""")
    check outp == "done"
