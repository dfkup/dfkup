# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/httpclient` exposes powpow's blocking HTTP/1.1 client.
##
## powpow's `HttpClient` owns a private event loop and returns the response
## directly, which is exactly what the synchronous VM wants. The async
## `AsyncHttpClient` is deliberately not bound: an await-able Nim future
## cannot be driven from a foreign VM thread without the coroutine plumbing
## `std/llm` does.
##
##   ```nim
##   import "std/httpclient"
##
##   let client = newClient()
##   let res = httpGet(client, "http://example.com")
##   echo statusCode(res), " ", body(res)
##   closeClient(client)
##   ```
##
## Known limitation: https does not work against public servers yet. The TLS
## context is created correctly, but powpow's handshake stalls or drops
## against real endpoints (its own tests only cover a powpow TLS server, which
## passes). Plain HTTP, Unix-socket requests and the keep-alive pool are all
## fine, so `tls: true` is plumbed through and left off by default.
##
## Keep-alive connections are pooled per origin by default. Because a pooled
## response is only valid until the next request reuses its connection,
## read `body`/`headers` before issuing another request on the same client.

import ../transformers
import std/[json, strutils, tables]
import std/httpcore except HttpMethod  # powpow owns the extensible HttpMethod
import pkg/powpow/proto/httpclient
import pkg/powpow/net/tls
import pkg/powpow/types
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  HttpClientBindError* = object of ValueError

  DfkupHttpClient = ref object
    inner: HttpClient

  DfkupHttpResponse = ref object
    inner: HttpClientResponse

#
# Option reading
#

proc optArg(rt: Runtime, args: StackView, argc: int, i: int): JsonNode =
  ## Read an optional options argument. An omitted one arrives as a
  ## non-object, so anything that is not an object means no options.
  if i >= 0 and i < argc and isObjectVal(args[i]):
    return valueToJson(rt, args[i])
  newJObject()

proc optStr(o: JsonNode, key: string, default: string): string =
  if o != nil and o.kind == JObject and o.hasKey(key) and
     o[key].kind == JString:
    return o[key].getStr()
  default

proc optInt(o: JsonNode, key: string, default: int): int =
  if o != nil and o.kind == JObject and o.hasKey(key):
    case o[key].kind
    of JInt: return o[key].getInt()
    of JFloat: return o[key].getFloat.int
    else: discard
  default

proc optBool(o: JsonNode, key: string, default: bool): bool =
  if o != nil and o.kind == JObject and o.hasKey(key) and
     o[key].kind == JBool:
    return o[key].getBool()
  default

proc parseMethod(raw: string): HttpMethod =
  ## Map a dfkup method name onto powpow's `HttpMethod`. The enum is extensible
  ## via pkg/voodoo, so accept the wire token too.
  case raw.toUpperAscii
  of "GET": HttpGet
  of "POST": HttpPost
  of "PUT": HttpPut
  of "DELETE": HttpDelete
  of "HEAD": HttpHead
  of "PATCH": HttpPatch
  of "OPTIONS": HttpOptions
  of "TRACE": HttpTrace
  of "CONNECT": HttpConnect
  else:
    raise newException(HttpClientBindError, "unsupported HTTP method: " & raw)

#
# Argument helpers
#

proc titleCaseHeader(key: string): string =
  ## Render a lower-cased httpcore header key as `Title-Case`, so `etag`
  ## becomes `Etag` and `x-test` becomes `X-Test`.
  result = newString(key.len)
  for i, c in key:
    result[i] = if i == 0 or key[i - 1] == '-': c.toUpperAscii else: c

proc argStr(args: StackView, i: int): string =
  ## A string argument that may be omitted or nil.
  if isStringVal(args[i]): strVal(args[i]) else: ""

proc splitBodyOpts(rt: Runtime, args: StackView, argc: int,
    bodyIdx, optsIdx: int):
    tuple[body: string, opts: JsonNode] =
  ## dfkup has no named arguments, so a call like `httpPost(client, url, o)`
  ## cannot say whether the third argument is a body or an options object.
  ## Accept either: a string is the request body, a json object is read as
  ## options (whose `body` key, if present, is the request body).
  if bodyIdx < argc and isObjectVal(args[bodyIdx]):
    let bodyObj = valueToJson(rt, args[bodyIdx])
    return (optStr(bodyObj, "body", ""), bodyObj)
  (argStr(args, bodyIdx), optArg(rt, args, argc, optsIdx))

proc optObj(o: JsonNode, key: string): JsonNode =
  ## Read a nested json object, defaulting to an empty one when the key is
  ## absent or is not an object. Direct indexing would raise a KeyError.
  if o != nil and o.kind == JObject and o.hasKey(key) and
     o[key].kind == JObject:
    return o[key]
  newJObject()

proc readHeaders(o: JsonNode): seq[(string, string)] =
  ## Headers arrive as a json object of string -> string. A repeated key is
  ## passed through as written; powpow writes each pair verbatim.
  if o == nil or o.kind != JObject:
    return @[]
  for key, val in o.pairs:
    result.add((key, (if val.isNil: "" else: val.getStr())))

proc clientAt(p: VmProcess, rt: Runtime, args: StackView,
    i: int): DfkupHttpClient =
  result = unwrapForeign[DfkupHttpClient](p, rt, args[i])
  if result == nil:
    raise newException(HttpClientBindError, "client is not valid")

proc responseAt(p: VmProcess, rt: Runtime, args: StackView,
    i: int): DfkupHttpResponse =
  result = unwrapForeign[DfkupHttpResponse](p, rt, args[i])
  if result == nil:
    raise newException(HttpClientBindError, "response is not valid")

#
# Foreign value construction
#

var liveClients: seq[DfkupHttpClient] = @[]

proc closeAllHttpClients*() =
  ## Close every client this process created (session cleanup hook;
  ## the old foreign destructor closed on collect).
  for c in liveClients:
    if c.inner != nil:
      c.inner.close()
      c.inner = nil
  liveClients = @[]

proc clientValue(p: VmProcess, rt: Runtime, c: DfkupHttpClient): Value =
  liveClients.add(c)
  p.wrapForeign(rt, c)

proc responseValue(p: VmProcess, rt: Runtime,
    r: DfkupHttpResponse): Value =
  p.wrapForeign(rt, r)

proc initHttpClient*(script: Script, module: Module, p: VmProcess) =
  block:
    let sysMod = module.systemModule()
    let ptrTarget = if sysMod != nil: sysMod.sym("pointer") else: nil
    discard newPointerType(module, "HttpClient", ptrTarget)
    discard newPointerType(module, "HttpResponse", ptrTarget)

  #
  # Clients
  #

  add("newTlsContext",
    params = @[paramDef("verifyPeer", ttyBool, initValue(true))],
    returnTy = ttyPointer,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, newClientTlsContext(verifyPeer = optBool(
        optArg(rt, args, argc, 0), "verifyPeer", true))))

  add("newClient",
    params = @[paramDef("opts", ttyJson, newObj(p.session.rt))],
    returnTy = ttyPointer,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = optArg(rt, args, argc, 0)
      let tlsCtx =
        if o.hasKey("tls"): newClientTlsContext(verifyPeer =
            optBool(o, "verifyPeer", true))
        else: nil
      let inner = newHttpClient(
        tlsCtx = tlsCtx,
        keepAlive = optBool(o, "keepAlive", true),
        timeoutMs = optInt(o, "timeoutMs", 0),
        maxBodySize = optInt(o, "maxBodySize", DefaultMaxResponseBody),
        maxIdlePerHost = optInt(o, "maxIdlePerHost", DefaultMaxIdlePerHost),
        maxIdleTotal = optInt(o, "maxIdleTotal", DefaultMaxIdleTotal),
        idleTimeoutMs = optInt(o, "idleTimeoutMs", DefaultIdleTimeoutMs))
      result = p.clientValue(rt, DfkupHttpClient(inner: inner)))

  add("closeClient",
    params = @[paramDef("client", ttyPointer)], returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.clientAt(rt, args, 0)
      if c.inner != nil:
        c.inner.close()
        c.inner = nil)

  add("idleConnections",
    params = @[paramDef("client", ttyPointer)], returnTy = ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.clientAt(rt, args, 0)
      result = initValue(if c.inner != nil: c.inner.idleConnections().int64
        else: 0))

  #
  # Requests
  #

  # The verbs are prefixed: `get`, `delete` and `status` already exist in
  # dfkup's lowlibs (json/strings) and libsystem, and since every stdlib
  # module shares one namespace an unprefixed `get(client, url)` would
  # resolve to json's `get`.
  add("httpRequest",
    params = @[paramDef("client", ttyPointer), paramDef("method", ttyString),
               paramDef("url", ttyString),
               paramDef("body", ttyAny, newStr(p.session.rt, "")),
               paramDef("opts", ttyJson, newObj(p.session.rt))],
    returnTy = ttyPointer,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.clientAt(rt, args, 0)
      if c.inner == nil:
        raise newException(HttpClientBindError, "client is closed")
      let split = splitBodyOpts(rt, args, argc, 3, 4)
      let o = split.opts
      try:
        let res = c.inner.request(parseMethod(argStr(args, 1)),
          argStr(args, 2), split.body,
          readHeaders(o.optObj("headers")),
          unixSocket = optStr(o, "unixSocket", ""),
          timeoutMs = optInt(o, "timeoutMs", -1))
        result = p.responseValue(rt, DfkupHttpResponse(inner: res))
      except HttpError as e:
        raise newException(HttpClientBindError, e.msg))

  template verb(name: string, meth: HttpMethod) =
    add(name,
      params = @[paramDef("client", ttyPointer), paramDef("url", ttyString),
                 paramDef("body", ttyAny, newStr(p.session.rt, "")),
                 paramDef("opts", ttyJson, newObj(p.session.rt))],
      returnTy = ttyPointer,
      impl = proc (rt: Runtime, args: StackView, argc: int): Value =
        let c = p.clientAt(rt, args, 0)
        if c.inner == nil:
          raise newException(HttpClientBindError, "client is closed")
        let split = splitBodyOpts(rt, args, argc, 2, 3)
        let o = split.opts
        try:
          let res = c.inner.request(meth, argStr(args, 1), split.body,
            readHeaders(o.optObj("headers")),
            unixSocket = optStr(o, "unixSocket", ""),
            timeoutMs = optInt(o, "timeoutMs", -1))
          result = p.responseValue(rt, DfkupHttpResponse(inner: res))
        except HttpError as e:
          raise newException(HttpClientBindError, e.msg))

  verb("httpGet", HttpGet)
  verb("httpPost", HttpPost)
  verb("httpPut", HttpPut)
  verb("httpDelete", HttpDelete)
  verb("httpHead", HttpHead)
  verb("httpPatch", HttpPatch)
  verb("httpOptions", HttpOptions)

  #
  # Responses
  #
  # A pooled response is only valid until the next request on its client
  # reuses the connection, so read what you need before issuing another one.
  #

  # `statusCode`, not `status`: libsystem already exports `status` for
  # coroutine state, so an unprefixed `status` here would resolve to that and
  # report "invalid" for every response.
  add("statusCode",
    params = @[paramDef("res", ttyPointer)], returnTy = ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.responseAt(rt, args, 0).inner.getStatusCode().int.int64))

  add("statusText",
    params = @[paramDef("res", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue($p.responseAt(rt, args, 0).inner.getStatusText()))

  add("isOk",
    params = @[paramDef("res", ttyPointer)], returnTy = ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.responseAt(rt, args, 0).inner.isOk()))

  add("body",
    params = @[paramDef("res", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.responseAt(rt, args, 0).inner.getBodyString()))

  # httpcore's HttpHeaders lower-cases every key, so the raw map is keyed
  # "x-test"/"content-type". Expose the conventional Title-Case spelling
  # instead: it is what a script author expects to index, and header names are
  # case-insensitive on the wire anyway.
  add("headers",
    params = @[paramDef("res", ttyPointer)], returnTy = ttyJson,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      var obj = newJObject()
      for key, val in p.responseAt(rt, args, 0).inner.getHeaders().pairs:
        obj[titleCaseHeader(key)] = %val
      result = jsonToValue(rt, obj))

  add("header",
    params = @[paramDef("res", ttyPointer), paramDef("name", ttyString)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let h = p.responseAt(rt, args, 0).inner.getHeaders()
      let name = argStr(args, 1)
      # Header names are case-insensitive, so fall back to a scan when the
      # server used a different capitalization than the caller asked for.
      if h.hasKey(name):
        return initValue(h[name])
      for key, val in h.pairs:
        if key.toLowerAscii == name.toLowerAscii:
          return initValue(val)
      result = newStr(p.session.rt, ""))

  add("contentLength",
    params = @[paramDef("res", ttyPointer)], returnTy = ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.responseAt(rt, args, 0).inner.getContentLength().int64))
