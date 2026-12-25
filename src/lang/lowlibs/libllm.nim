# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/llm` binds `chachachat`, which is async Nim, over a synchronous VM.
##
## Rather than hide `waitFor` behind every proc, the client is split into a
## start/step/result trio so a dfkup `async func` can drive one request at a
## time and yield in between:
##
##   async func chat(client, prompt): string =
##     let job = llmStart(client, prompt)
##     while not llmDone(job):
##       llmStep(job)
##       yield "thinking"
##     return llmText(job)
##
## `llmChat` and `llmChatChunks` are the blocking convenience forms, and both
## are written in dfkup so they compose with `await` like any other coroutine.

import std/[strutils, asyncdispatch, sequtils, options]
import ../transformers
import pkg/chachachat/[llmclient]
import pkg/openparser/json
import pkg/vancode/abi/value
import pkg/vancode/frontend/[ast, script, symbols]
import pkg/vancode/ffi/loader

import ../parser
import ../valuebridge
import ../vmprocess

type
  LlmBindError* = object of ValueError

  LlmSession = ref object
    ## One chachachat client plus the conversation state dfkup scripts drive.
    inner: LLMClient
    conv: Conversation

  LlmRequest = ref object
    ## One in-flight request. Chachachat hands back a `Future`, so the request
    ## holds that plus whatever the stream callback has collected so far.
    future: Future[LLMResponse]
    client: LLMClient
    chunks: seq[string]
    reasoning: seq[string]

# Clients live for the life of the VM, so a global registry keyed by an integer
# is simpler than threading `ref` counts through foreign values. Requests are
# keyed the same way and released explicitly with `llmRelease`.
var
  sessions = newSeq[LlmSession]()
  requests = newSeq[LlmRequest]()

# The stream callback runs on the event loop thread while `llmDone` pumps, so
# it only appends to buffers. Nothing here touches the VM.
proc makeStreamCb(j: LlmRequest): ResponseStreamCb =
  result = proc (chunk: ResponseChunk) =
    case chunk.chunkType
    of chunkContent:
      if chunk.text.len > 0: j.chunks.add chunk.text
    of chunkReasoning:
      if chunk.text.len > 0: j.reasoning.add chunk.text
    else:
      discard

# The registry index travels to dfkup inside a foreign box, so the
# value stays opaque and releasing a request just clears its slot.
type LlmHandle = ref object
  idx: int
  isRequest: bool

proc sessionValue(p: VmProcess, rt: Runtime, c: LlmSession): Value =
  sessions.add c
  p.wrapForeign(rt, LlmHandle(idx: sessions.high))

proc requestValue(p: VmProcess, rt: Runtime, j: LlmRequest): Value =
  requests.add j
  p.wrapForeign(rt, LlmHandle(idx: requests.high, isRequest: true))

proc handleIdx(p: VmProcess, rt: Runtime, v: Value,
    isRequest: bool): int =
  let box = unwrapForeign[LlmHandle](p, rt, v)
  if box == nil or box.isRequest != isRequest:
    raise newException(LlmBindError, "llm handle expected")
  box.idx

proc sessionAt(p: VmProcess, rt: Runtime, args: StackView,
    i: int): LlmSession =
  let id = p.handleIdx(rt, args[i], false)
  if id < 0 or id >= sessions.len or sessions[id].isNil:
    raise newException(LlmBindError,
      "llm client " & $id & " is no longer valid")
  result = sessions[id]

proc requestAt(p: VmProcess, rt: Runtime, args: StackView,
    i: int): LlmRequest =
  let id = p.handleIdx(rt, args[i], true)
  if id < 0 or id >= requests.len or requests[id].isNil:
    raise newException(LlmBindError,
      "llm job " & $id & " is no longer valid")
  result = requests[id]

# Options ──

proc parseOpts(node: JsonNode): LLMOptions =
  ## Read a dfkup json options object into chachachat's `LLMOptions`. Anything
  ## absent keeps the chachachat default.
  result = defaultOpts
  if node.isNil or node.kind != JObject:
    return
  if node.hasKey("maxTokens"):
    result.maxTokens = node["maxTokens"].getInt()
  if node.hasKey("temperature"):
    result.temperature = node["temperature"].getFloat()
  if node.hasKey("topP"):
    result.topP = node["topP"].getFloat()
  if node.hasKey("stream"):
    result.stream = node["stream"].getBool()
  if node.hasKey("timeout"):
    result.timeout = node["timeout"].getInt()
  if node.hasKey("toolChoice"):
    result.toolChoice = node["toolChoice"].getStr()

proc responseJson(r: LLMResponse): JsonNode =
  ## Expose the fields a dfkup script can reasonably use.
  result = newJObject()
  result["id"] = %r.id
  result["finishReason"] = %r.finishReason
  result["text"] = %r.chunks.filterIt(it.chunkType == chunkContent)
    .mapIt(it.text).join()
  result["reasoning"] = %r.chunks.filterIt(it.chunkType == chunkReasoning)
    .mapIt(it.text).join()
  var calls = newJArray()
  for tc in r.toolCalls:
    var entry = newJObject()
    entry["id"] = %tc.id
    entry["name"] = %tc.name
    entry["arguments"] = tc.argumentsJson()
    calls.add entry
  result["toolCalls"] = calls
  var usage = newJObject()
  usage["promptTokens"] = %r.usage.promptTokens
  usage["completionTokens"] = %r.usage.completionTokens
  usage["totalTokens"] = %r.usage.totalTokens
  result["usage"] = usage

# dfkup coroutine drivers, so `await` drives them like any other coroutine.
const
  ChatCoroSrc* = """
async func llmChat*(client: pointer, prompt: string, opts: json): string =
  let job = llmStart(client, prompt, opts)
  while not llmDone(job):
    llmStep(job)
    yield "llm: waiting"
  if llmFailed(job):
    return llmError(job)
  return llmText(job)
"""

  ChatChunksCoroSrc* = """
async func llmChatChunks*(client: pointer, prompt: string, opts: json): array =
  let job = llmStart(client, prompt, opts)
  var out: array = []
  while not llmDone(job):
    let cs = llmTakeChunks(job)
    var i = 0
    while i < len(cs):
      out.add(cs[i])
      i = i + 1
    llmStep(job)
    yield "llm: waiting"
  let tail = llmTakeChunks(job)
  var k = 0
  while k < len(tail):
    out.add(tail[k])
    k = k + 1
  return out
"""

proc initLlm*(script: Script, module: Module, p: VmProcess) =
  block:
    let sysMod = module.systemModule()
    let ptrTarget = if sysMod != nil: sysMod.sym("pointer") else: nil
    discard newPointerType(module, "LlmSession", ptrTarget)
    discard newPointerType(module, "LlmRequest", ptrTarget)
  let sessionTy = module.sym"LlmSession"
  let requestTy = module.sym"LlmRequest"

  #
  # Clients
  #

  add("llmNewClient",
    params = @[paramDef("baseUrl", ttyString), paramDef("apiKey", ttyString),
               paramDef("model", ttyString)],
    returnTy = ttyPointer, returnTySym = sessionTy,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let
        baseUrl = strVal(args[0])
        apiKey = strVal(args[1])
        model = strVal(args[2])
      if baseUrl.len == 0:
        raise newException(LlmBindError, "llmNewClient needs a baseUrl")
      if model.len == 0:
        raise newException(LlmBindError, "llmNewClient needs a model")
      result = p.sessionValue(rt, LlmSession(
        inner: newLlmClient(baseUrl, apiKey, model))))

  add("llmOpenRouterClient",
    params = @[paramDef("apiKey", ttyString), paramDef("model", ttyString)],
    returnTy = ttyPointer, returnTySym = sessionTy,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.sessionValue(rt, LlmSession(inner: newOpenRouterClient(
        strVal(args[0]), strVal(args[1])))))

  add("llmOpenCodeClient",
    params = @[paramDef("apiKey", ttyString), paramDef("model", ttyString)],
    returnTy = ttyPointer, returnTySym = sessionTy,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.sessionValue(rt, LlmSession(inner: newOpenCodeClient(
        strVal(args[0]), strVal(args[1])))))

  add("llmModel",
    params = @[paramDef("client", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.sessionAt(rt, args, 0).inner.model))

  add("llmBaseUrl",
    params = @[paramDef("client", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.sessionAt(rt, args, 0).inner.baseUrl))

  add("llmUserAgent",
    params = @[paramDef("client", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getUserAgent(p.sessionAt(rt, args, 0).inner)))

  #
  # Requests: start, step, then read the result
  #

  add("llmStart",
    params = @[paramDef("client", ttyPointer), paramDef("prompt", ttyString),
               paramDef("opts", ttyJson, newObj(p.session.rt))],
    returnTy = ttyPointer, returnTySym = requestTy,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.sessionAt(rt, args, 0)
      let j = LlmRequest(client: c.inner)
      let opts = parseOpts(if argc > 2: valueToJson(rt, args[2]) else: newJObject())
      j.future = c.inner.chat(strVal(args[1]), opts, j.makeStreamCb())
      result = p.requestValue(rt, j))

  add("llmStep",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Poll point for the request. `llmDone` does the actual event loop pass,
      ## so this is a no-op kept for symmetry with the dfkup driver.
      discard p.requestAt(rt, args, 0))

  add("llmDone",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let j = p.requestAt(rt, args, 0)
      if not j.future.finished:
        # one non-blocking pass over the event loop, so the VM stays responsive
        try:
          poll(0)
        except ValueError:
          discard # nothing registered yet
      result = initValue(j.future.finished))

  add("llmFailed",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.requestAt(rt, args, 0).future.failed))

  add("llmError",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let j = p.requestAt(rt, args, 0)
      result = initValue(if j.future.failed: j.future.error.msg else: ""))

  add("llmText",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let j = p.requestAt(rt, args, 0)
      if not j.future.finished:
        raise newException(LlmBindError,
          "llmText called before the request finished, check llmDone first")
      if j.future.failed:
        raise newException(LlmBindError, j.future.error.msg)
      result = initValue(j.chunks.join()))

  add("llmReasoning",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(p.requestAt(rt, args, 0).reasoning.join()))

  add("llmTakeChunks",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyJson,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Drain the chunks buffered since the last call, so a coroutine can
      ## stream them out incrementally.
      let j = p.requestAt(rt, args, 0)
      var drained = newJArray()
      for c in j.chunks:
        drained.add %c
      j.chunks = @[]
      result = jsonToValue(rt, drained))

  add("llmResponse",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyJson,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let j = p.requestAt(rt, args, 0)
      if not j.future.finished:
        raise newException(LlmBindError,
          "llmResponse called before the request finished")
      if j.future.failed:
        raise newException(LlmBindError, j.future.error.msg)
      result = jsonToValue(rt, j.future.read.responseJson()))

  add("llmRelease",
    params = @[paramDef("job", ttyPointer)], returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      requests[p.handleIdx(rt, args[0], true)] = nil)

  #
  # Conversations
  #

  add("llmNewConversation",
    params = @[paramDef("client", ttyPointer),
               paramDef("title", ttyString, newStr(p.session.rt, "New Conversation"))],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.sessionAt(rt, args, 0)
      c.conv = newConversation(c.inner, nil,
        (if argc > 1: strVal(args[1]) else: "New Conversation")))

  add("llmAddMessage",
    params = @[paramDef("client", ttyPointer), paramDef("role", ttyString),
               paramDef("content", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.sessionAt(rt, args, 0)
      if c.conv.isNil:
        raise newException(LlmBindError,
          "call llmNewConversation before llmAddMessage")
      let role =
        case strVal(args[1])
        of "user": UserMessageRole.user
        of "assistant": UserMessageRole.assistant
        of "system": UserMessageRole.system
        else: raise newException(LlmBindError,
          "unknown role: " & strVal(args[1]) &
          " (expected user, assistant or system)")
      c.conv.addMessage(role, strVal(args[2])))

  add("llmHistory",
    params = @[paramDef("client", ttyPointer)], returnTy = ttyJson,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.sessionAt(rt, args, 0)
      if c.conv.isNil:
        raise newException(LlmBindError, "no conversation has been started")
      var msgs = newJArray()
      for m in c.conv.getHistory():
        var entry = newJObject()
        entry["role"] = %($m.role)
        entry["content"] = %m.content
        msgs.add entry
      result = jsonToValue(rt, msgs))

  add("llmConversationTitle",
    params = @[paramDef("client", ttyPointer)], returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let c = p.sessionAt(rt, args, 0)
      if c.conv.isNil:
        raise newException(LlmBindError, "no conversation has been started")
      result = initValue(c.conv.getTitle()))

  block:
    # Compile the dfkup coroutine drivers into a side module and
    # merge their exports (llmChat/llmChatChunks) into this module.
    var driverProgram: Ast
    parseScript(driverProgram, ChatCoroSrc & ChatChunksCoroSrc)
    let driverModule = newModule("llmdrivers", some"llmdrivers.dfkup")
    discard registerModule(script, driverModule)
    driverModule.importModule(module, "llm")
    let loadedDriver = p.session.compileAndLoadModule(driverModule,
      driverProgram)
    discard p.session.executeModule(loadedDriver)
    discard module.load(driverModule, true)
