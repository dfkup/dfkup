import std/[unittest, strutils, os, httpclient]
import ../src/dfkup

# dfkup std/http server (powpow HttpServer) runs on the main
# thread inside listen(); a Nim thread peer drives requests with
# std/httpclient and reports over a channel.

var peerChan: Channel[string]

proc httpPeerBody(port: int) =
  sleep(300)
  try:
    let cli = newHttpClient()
    let r1 = cli.get("http://127.0.0.1:" & $port & "/hello")
    peerChan.send("hello:" & $r1.code & ":" & r1.body)
    let r2 = cli.get("http://127.0.0.1:" & $port & "/other")
    peerChan.send("other:" & $r2.code & ":" & r2.body)
    let r3 = cli.get("http://127.0.0.1:" & $port & "/boom")
    peerChan.send("boom:" & $r3.code)
  except CatchableError as e:
    peerChan.send("err:" & e.msg)
  peerChan.send("peer-done")

proc httpPeerThread(port: int) {.thread.} =
  {.gcsafe.}:
    httpPeerBody(port)

proc drainPeer(): seq[string] =
  result = @[]
  while true:
    let (ok, m) = peerChan.tryRecv()
    if not ok:
      break
    result.add(m)

suite "Stdlib - std/http server":
  test "serve path/method callbacks, callback error stops and raises":
    open(peerChan, 32)
    defer: close(peerChan)
    var th: Thread[int]
    createThread(th, httpPeerThread, 19151)
    var errMsg = ""
    try:
      discard exec("""
import "std/http"

fn handler(path: string, method: string): string =
  if path == "/boom":
    assert false
  if path == "/hello":
    return "Hello from dfkup!"
  return "Path: " & path & " Method: " & method

let server = newWebServer()
listen(server, 19151, handler)
""", "test_http", true, false)
    except CatchableError as e:
      errMsg = e.msg
    joinThread(th)
    let ev = drainPeer()
    check "assertion failed" in errMsg
    check "hello:200 OK:Hello from dfkup!" in ev
    check "other:200 OK:Path: /other Method: GET" in ev
    check "boom:200 OK" in ev
    check "peer-done" in ev
