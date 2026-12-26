import std/[unittest, strutils, os]
import pkg/powpow/loop
import pkg/powpow/net/common
import pkg/powpow/net/udp
import ../src/dfkup

# Peers run in Nim threads on the powpow side; the dfkup side
# blocks in udpRun on the main thread. Threads talk to the test
# body over a channel only.

var peerChan: Channel[string]

# Process-lifetime channel: peer threads may still send after a
# failed test, and sending on a closed channel crashes the whole
# test process. Tests drain leftovers instead of closing it.
open(peerChan, 64)

proc udpEchoServerBody(port: int)
proc udpPeerClientBody(port: int)

proc udpEchoServerThread(port: int) {.thread.} =
  {.gcsafe.}:
    udpEchoServerBody(port)

proc udpPeerClientThread(port: int) {.thread.} =
  {.gcsafe.}:
    udpPeerClientBody(port)

proc udpEchoServerBody(port: int) =
  var sock: UdpSocket
  sock = bindUdp("127.0.0.1", port,
    proc (sender: Sockaddr_storage, data: openArray[byte]) =
      let m = cast[string](@data)
      peerChan.send("msg:" & m)
      discard sock.sendTo("echo:" & m, sender)
      if m == "done":
        discard sock.getLoop.addTimer(10) do (id: int):
          sock.stop())
  peerChan.send("ready")
  sock.run()
  peerChan.send("stopped")

proc udpPeerClientBody(port: int) =
  # Re-send "ping-x" on a timer until the echo comes back: the
  # dfkup server binds on the main thread after this thread starts.
  let loop = newLoop()
  var echoed = false
  var sock: UdpSocket
  sock = connectUdp(loop, "127.0.0.1", port,
    proc (sender: Sockaddr_storage, data: openArray[byte]) =
      let m = cast[string](@data)
      peerChan.send("got:" & m)
      if m == "echo:ping-x":
        echoed = true
        discard sock.send("bye")
      elif m == "echo:bye":
        sock.close()
        loop.stop())
  var arm: proc() {.closure.}
  arm = proc() =
    discard loop.addTimer(100) do (id: int):
      if not echoed:
        discard sock.send("ping-x")
        arm()
  arm()
  peerChan.send("armed")
  loop.run()
  peerChan.send("client-done")

proc drainPeer(): seq[string] =
  result = @[]
  while true:
    let (ok, m) = peerChan.tryRecv()
    if not ok:
      break
    result.add(m)

proc run(code: string): string =
  exec(code, "test_udp", true, false)

suite "Stdlib - std/udp bound client against a powpow server":
  test "sendTo, echo, done":
    discard drainPeer()
    var th: Thread[int]
    createThread(th, udpEchoServerThread, 19141)
    check peerChan.recv() == "ready"
    let outp = run("""
import "std/udp"
import "std/strings"

var sock = udpBind("127.0.0.1", 19142)

fn onData(sender: string, data: string) =
  assert startsWith(sender, "127.0.0.1:19141")
  if data == "echo:hello udp":
    discard udpSendTo(sock, "done", "127.0.0.1", 19141)
  elif data == "echo:done":
    udpStop(sock)

udpOnData(sock, onData)
discard udpSendTo(sock, "hello udp", "127.0.0.1", 19141)
udpRun(sock)
"ok"
""")
    check outp == "ok"
    joinThread(th)
    let ev = drainPeer()
    check "msg:hello udp" in ev
    check "msg:done" in ev
    check "stopped" in ev

suite "Stdlib - std/udp connected client against a powpow server":
  test "udpConnect + udpSend round trip":
    discard drainPeer()
    var th: Thread[int]
    createThread(th, udpEchoServerThread, 19143)
    check peerChan.recv() == "ready"
    let outp = run("""
import "std/udp"

var sock = udpConnect("127.0.0.1", 19143)

fn onData(sender: string, data: string) =
  if data == "echo:hello udp":
    discard udpSend(sock, "done")
  elif data == "echo:done":
    udpStop(sock)

udpOnData(sock, onData)
discard udpSend(sock, "hello udp")
udpRun(sock)
"ok"
""")
    check outp == "ok"
    joinThread(th)
    let ev = drainPeer()
    check "msg:hello udp" in ev
    check "msg:done" in ev
    check "stopped" in ev

suite "Stdlib - std/udp server against a powpow client":
  test "echo replies go to the parsed sender endpoint":
    discard drainPeer()
    var th: Thread[int]
    createThread(th, udpPeerClientThread, 19144)
    let outp = run("""
import "std/udp"
import "std/strings"

var srv = udpBind("127.0.0.1", 19144)

fn onData(sender: string, data: string) =
  let parts = split(sender, ":")
  assert parts[0] == "127.0.0.1"
  let port = parseInt(parts[len(parts) - 1])
  discard udpSendTo(srv, "echo:" & data, "127.0.0.1", port)
  if data == "bye":
    udpStop(srv)

udpOnData(srv, onData)
udpRun(srv)
"served"
""")
    check outp == "served"
    joinThread(th)
    let ev = drainPeer()
    check "got:echo:ping-x" in ev
    check "got:echo:bye" in ev
    check "client-done" in ev
