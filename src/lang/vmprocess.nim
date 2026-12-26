# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Per-run host state for the new vancode backend: the runtime session,
# coroutine boxes (dfkup stackful `yield`/`await`/`dispatch`/`resume`/
# `status` semantics on the backend async-segment contract), the
# permanent GC-root holder, and foreign-object boxes for host payloads
# (the backend has no host-data cell kind: a foreign value is a plain
# object cell carrying a hidden id property, the payload lives in
# `foreign` for the session lifetime).
#
# Coroutine design (proven by spike, see plans/vanjit-migration-spikes.md):
# calling an async fn runs its first segment and parks at the first
# yield/await; the yield hook records the yielded value by ctx handle;
# the await-step hook drives further segments synchronously from inside
# the hook (nested segment runs on the same run state) and forwards
# yields upward through the guard's loop encoding. `dispatch` spends
# the first yield, `createCoro` leaves the box unstarted, `resume`
# returns the next yield or the completion result.

import std/[os, tables]

import ./transformers
import pkg/vancode/abi/[instr, types, value]
import pkg/vancode/backend/code
from pkg/vancode/backend/heap import functionCode
import pkg/vancode/ffi/[client, loader]
import pkg/vancode/frontend/[codegen, compiler, script, symbols]

import ./valuebridge

template add*(name: string, params: seq[TempParamDef] = @[],
    returnTy: TypeKind = ttyVoid, impl: untyped = nil,
    returnTySym: Sym = nil) =
  discard returnTySym
  ## Shared host-proc registration shorthand for lowlibs (the
  ## `script`/`module` identifiers resolve at the call site inside
  ## each module's init proc). Defined once here instead of per file.
  script.addProc(module, name, params, returnTy, impl)

type
  BoxState = enum bsCreated, bsSuspended, bsCompleted

  CoroSettleHook* = proc (rejected: bool): string {.closure.}
    ## Fired exactly once when a coroutine box settles (from
    ## coroSettle, whichever path drove the final segment). Returns
    ## "" on success; a non-empty message flips the box to rejected
    ## with that message as its result (used by std/db transactions
    ## to fail the await on COMMIT errors).

  CoroBox = ref object
    fn: Value
    args: seq[Value]
    promise: Value
    token: Value
    handle: uint64
    state: BoxState
    started: bool
    hasFresh: bool
    fresh: Value
    result: Value
    rejected: bool
    onSettle: CoroSettleHook

  ForeignBase = ref object of RootObj

  ForeignBox[T: ref] = ref object of ForeignBase
    payload*: T
      ## Host payload (kept alive by the derived-ref box itself).

  VmProcess* = ref object
    script*: Script
    session*: RuntimeSession
    holder*: Value
      ## Permanently rooted array holding long-lived script values
      ## (tokens, promises, foreign objects, yielded cell values).
    nextBox: CoroBox
      ## Pending-box hand-off for the mint hook (see driveSegment).
    byPromise: Table[uint64, CoroBox]
    byToken: Table[uint64, CoroBox]
    byHandle: Table[uint64, CoroBox]
    pendingYield: Table[uint64, Value]
    foreign*: Table[int64, ForeignBase]
      ## Foreign payloads by hidden id (reset per process/session).
    nextForeignId: int64

proc rootValue*(p: VmProcess, rt: Runtime, v: Value) =
  ## Keep `v` alive for the whole session via the holder array.
  if isEmpty(p.holder):
    p.holder = newArrayValue(rt, 0)
    discard pushRoot(rt, p.holder)
  discard pushRoot(rt, v)
  arrayPush(p.holder, v)
  discard popRoot(rt)

proc lookupBox(p: VmProcess, v: Value): CoroBox =
  let bits = bitsOf(v)
  if p.byPromise.hasKey(bits): return p.byPromise[bits]
  if p.byToken.hasKey(bits): return p.byToken[bits]
  nil

const foreignIdKey = "__dfkupForeignId"

proc wrapForeign*[T: ref](p: VmProcess, rt: Runtime, payload: T): Value =
  ## Box a host payload as a script-visible object cell.
  inc p.nextForeignId
  p.foreign[p.nextForeignId] = ForeignBox[T](payload: payload)
  result = newObjectValue(rt)
  discard pushRoot(rt, result)
  result = objectAddProperty(rt, result,
    internKeyZ(rt, foreignIdKey.cstring), initValue(p.nextForeignId))
  rootValue(p, rt, result)
  discard popRoot(rt)

proc unwrapForeign*[T: ref](p: VmProcess, rt: Runtime, v: Value): T =
  if not isObjectVal(v):
    return nil
  let (idv, found) = objectLookupOwn(rt, v, internKeyZ(rt, foreignIdKey.cstring))
  if not found:
    return nil
  let box = p.foreign.getOrDefault(intVal64(idv), nil)
  if box == nil:
    return nil
  cast[ForeignBox[T]](box).payload

proc isForeign*(p: VmProcess, rt: Runtime, v: Value): bool =
  if not isObjectVal(v):
    return false
  let (idv, found) = objectLookupOwn(rt, v, internKeyZ(rt, foreignIdKey.cstring))
  found and p.foreign.hasKey(intVal64(idv))

# ------------------------------------------------------------ segment drive --

proc driveSegment(p: VmProcess, box: CoroBox, deliver: Value): int32 =
  ## Run one segment of `box` (start it or resume it). Completion and
  ## fresh yields are recorded on the box by the async hooks. The mint
  ## hook reuses `box` itself (via nextBox) so identity is stable.
  if not box.started:
    p.nextBox = box
    let (res, status, handle) = p.session.executeFunctionSuspended(
      box.fn, box.args)
    p.nextBox = nil
    discard handle
    if status == runSuspended and isEmpty(box.promise) and not isEmpty(res):
      box.promise = res
      p.byPromise[bitsOf(res)] = box
    return status
  else:
    let r = p.session.resumeSuspended(box.handle, 0, deliver)
    return r.status

# ------------------------------------------------------------ async hooks ----

proc coroMint(ctx: pointer, rt: Runtime, outValue: ptr Value): cint {.cdecl.} =
  let p = cast[VmProcess](ctx)
  if p == nil or rt == nil:
    return 0
  let promise = newObjectValue(rt)
  var box = p.nextBox
  p.nextBox = nil
  if box == nil:
    box = CoroBox(token: emptyValue(),
      state: bsCreated, result: emptyValue(), fresh: emptyValue())
  box.promise = promise
  p.byPromise[bitsOf(promise)] = box
  rootValue(p, rt, promise)
  outValue[] = promise
  result = 1

proc coroSettle(ctx: pointer, rt: Runtime, promise: Value,
    rejected: int32, val: Value): cint {.cdecl.} =
  let p = cast[VmProcess](ctx)
  if p == nil:
    return 0
  let box = p.byPromise.getOrDefault(bitsOf(promise), nil)
  if box != nil:
    box.state = bsCompleted
    box.result = val
    box.rejected = rejected != 0
    rootValue(p, rt, val)
    if box.onSettle != nil:
      let hook = box.onSettle
      box.onSettle = nil
      var msg = ""
      try:
        msg = hook(box.rejected)
      except CatchableError as e:
        msg = e.msg
      if msg.len > 0 and not box.rejected:
        box.rejected = true
        box.result = newStringValueZ(rt, msg.cstring)
        rootValue(p, rt, box.result)
  result = 1

proc isAsyncFnValue*(v: Value): bool =
  ## True when `v` is a function cell whose code block is an async
  ## (coroutine) body. Host-function cells have no code block.
  if not isFunctionVal(v):
    return false
  let code = functionCode(v)
  if code == nil:
    return false
  isAsyncCode(cast[CodeBlock](code))

proc newCoroBox*(p: VmProcess, rt: Runtime, fn: Value,
  cargs: seq[Value], start: bool, hook: CoroSettleHook): Value

proc coroSuspended(ctx: pointer, rt: Runtime, ctxPtr: pointer): cint {.cdecl.} =
  let p = cast[VmProcess](ctx)
  if p == nil or ctxPtr == nil:
    return 0
  let handle = cast[uint64](ctxPtr)
  let promise = contextAsyncPromise(ctxPtr)
  var box = if isEmpty(promise): nil
    else: p.byPromise.getOrDefault(bitsOf(promise), nil)
  if box == nil:
    box = p.byHandle.getOrDefault(handle, nil)
  if box != nil:
    box.handle = handle
    box.started = true
    box.state = bsSuspended
    p.byHandle[handle] = box
    if p.pendingYield.hasKey(handle):
      box.fresh = p.pendingYield[handle]
      box.hasFresh = true
      p.pendingYield.del(handle)
  result = 1

# ------------------------------------------------------------ extension hook -

proc dfAmp(rt: Runtime, a, b: Value): tuple[v: Value, ok: bool] =
  ## Runtime-typed `&` (see wires dfBinaryGuard): string concat when
  ## either side is a string cell, bitwise and for numbers.
  if isStringVal(a) and isStringVal(b):
    # Backend rope concat: O(1) for large results (the JIT helpers and
    # carne take the same path). Flattening the operands through
    # `strVal` here copies both strings per operation (and `stringVal`
    # itself is per-code-unit), making `s = s & "x"` loops quadratic.
    return (stringConcat(rt, a, b), true)
  if isStringVal(a) or isStringVal(b):
    let sb = if isStringVal(b): strVal(b) else: displayValue(rt, b)
    let sa = if isStringVal(a): strVal(a) else: displayValue(rt, a)
    return (newStringValueZ(rt, (sa & sb).cstring), true)
  if isNumberVal(a) and isNumberVal(b):
    let ia = cast[int32](intVal64(a))
    let ib = cast[int32](intVal64(b))
    return (initValue(int64(ia and ib)), true)
  (emptyValue(), false)

proc coroExt(ctx: pointer, rt: Runtime, execCtx: pointer,
    instr: ptr Instr, outValue: ptr Value): cint {.cdecl.} =
  let p = cast[VmProcess](ctx)
  if p == nil or instr == nil:
    return 0
  let slots = frameSlots(execCtx)
  case instr.op
  of dfOpYield:
    let handle = cast[uint64](execCtx)
    let yielded = slots[int(instr.a)]
    if isEmpty(contextAsyncPromise(execCtx)):
      # Top level (or plain fn): no resumer; discard and continue.
      outValue[] = emptyValue()
      return 1
    rootValue(p, rt, yielded)
    p.pendingYield[handle] = yielded
    discard suspendContext(execCtx, instr.dst)
    outValue[] = emptyValue()
    result = 1
  of dfOpAwaitStep:
    ## dst=status, a=operand, b=result slot, imm=yield slot,
    ## flags=scratch slot (resumer argument for the next segment).
    let operand = slots[int(instr.a)]
    var box = lookupBox(p, operand)
    if box == nil:
      outValue[] = newStringValueZ(rt, "await: operand is not a coroutine")
      return hostCallThrow
    let scratch = slots[int(instr.flags)]
    var firstDrive = true
    while true:
      if box.state == bsCompleted:
        if box.rejected:
          outValue[] = box.result
          return hostCallThrow
        slots[int(instr.b)] = box.result
        outValue[] = int32Value(0)
        return 1
      if box.hasFresh:
        slots[int(instr.imm)] = box.fresh
        box.hasFresh = false
        outValue[] = int32Value(1)
        return 1
      # Drive one segment (nested segment run from inside this hook).
      let deliver = if firstDrive and box.started: scratch else: emptyValue()
      firstDrive = false
      discard driveSegment(p, box, deliver)
  of dfOpAmp:
    let a = slots[int(instr.a)]
    let b = slots[int(instr.b)]
    let (v, ok) = dfAmp(rt, a, b)
    if ok:
      outValue[] = v
      result = 1
    else:
      outValue[] = newStringValueZ(rt, "unsupported operands for '&'")
      return hostCallThrow
  of dfOpMethodCall:
    ## dst=result, a=receiver, b=arg block, imm=argc, key=member name.
    let recv = slots[int(instr.a)]
    let mArgc = int(instr.imm)
    var mArgs: seq[Value] = @[]
    for i in 0 ..< mArgc:
      mArgs.add(slots[int(instr.b) + i])
    if isObjectVal(recv):
      let (fv, found) = objectLookup(rt, recv, instr.key)
      if found and isFunctionVal(fv):
        if isAsyncFnValue(fv):
          # Async field fn: hand back an unstarted coroutine box;
          # the await-step hook drives it (callFunction would run
          # only the first segment and strand the box).
          outValue[] = p.newCoroBox(rt, fv, mArgs, false, nil)
          return 1
        let (res, status) = callFunction(rt, fv, mArgs)
        if status == runReturn or status == runDone:
          outValue[] = res
          result = 1
        else:
          outValue[] = res
          return hostCallThrow
        return result
    # UFCS fallback: host proc by member name with receiver prepended.
    let klen = keyLength(rt, instr.key)
    var memberName = newString(klen)
    for i in 0 ..< klen:
      memberName[i] = keyByteAt(rt, instr.key, i)
    for def in p.script.hostProcs:
      if def.name == memberName and def.paramCount == mArgc + 1 and
          def.impl != nil:
        var argv: seq[Value] = @[recv]
        for a in mArgs: argv.add(a)
        let code = def.impl(cast[pointer](rt),
          cast[ptr UncheckedArray[Value]](addr argv[0]),
          int32(argv.len), outValue)
        if code != 0:
          return code
    outValue[] = newStringValueZ(rt,
      ("no method '" & memberName &
        "' and no callable field of that name").cstring)
    return hostCallThrow
  of opEq, opNe, opLt, opLe, opGt, opGe:
    ## String comparisons: the interpreter declines to this hook
    ## first and falls back to content compare when declined, but
    ## the JIT tier path treats a decline as unhandled, so handle
    ## string cells here in all tiers.
    let a = slots[int(instr.a)]
    let b = slots[int(instr.b)]
    if isStringVal(a) and isStringVal(b):
      var cmp = 0
      if instr.op in {opEq, opNe}:
        cmp = if stringEquals(a, b): 0 else: 1
      else:
        let sa = strVal(a)
        let sb = strVal(b)
        cmp = if sa < sb: -1 elif sa > sb: 1 else: 0
      let r = case instr.op
        of opEq: cmp == 0
        of opNe: cmp != 0
        of opLt: cmp < 0
        of opLe: cmp <= 0
        of opGt: cmp > 0
        else: cmp >= 0
      outValue[] = boolValue(r)
      result = 1
    elif instr.op in {opEq, opNe}:
      # Any-typed equality (bool/nil/mixed pairs): answer here in
      # all tiers (a decline is unhandled in the JIT tier);
      # valueEquals matches the interpreter fallback semantics.
      let eq = valueEquals(a, b)
      outValue[] = boolValue(if instr.op == opEq: eq else: not eq)
      result = 1
    else:
      result = 0
  of opAddNumber:
    let a = slots[int(instr.a)]
    let b = slots[int(instr.b)]
    if isStringVal(a) or isStringVal(b):
      let (v, ok) = dfAmp(rt, a, b)
      if ok:
        outValue[] = v
        result = 1
      else:
        result = 0
    else:
      result = 0
  of opGetIndex:
    let base = slots[int(instr.a)]
    let idx = slots[int(instr.b)]
    if isStringVal(base) and isNumberVal(idx):
      outValue[] = stringCharAt(rt, base, int64(intVal64(idx)))
      result = 1
    elif isObjectVal(base) and isStringVal(idx):
      let (val, found) = objectLookup(rt, base,
        internKeyZ(rt, strVal(idx).cstring))
      outValue[] = if found: val else: nullValue()
      result = 1
    else:
      result = 0
  of opSetIndex:
    ## dst = value slot, a = base slot, b = index slot.
    let base = slots[int(instr.a)]
    let idx = slots[int(instr.b)]
    let val = slots[int(instr.dst)]
    if isObjectVal(base) and isStringVal(idx):
      rootValue(p, rt, val)
      let nb = objSet(rt, base, strVal(idx), val)
      slots[int(instr.a)] = nb
      rootValue(p, rt, nb)
      outValue[] = emptyValue()
      result = 1
    else:
      result = 0
  of opGetLength:
    let base = slots[int(instr.a)]
    if isStringVal(base):
      outValue[] = initValue(int64(stringLength(base)))
      result = 1
    elif isObjectVal(base):
      outValue[] = initValue(int64(objKeys(rt, base).len))
      result = 1
    else:
      result = 0
  of opGetProperty:
    let base = slots[int(instr.a)]
    if isStringVal(base):
      let klen = keyLength(rt, instr.key)
      var kname = newString(klen)
      for i in 0 ..< klen:
        kname[i] = keyByteAt(rt, instr.key, i)
      if kname == "length":
        outValue[] = initValue(int64(stringLength(base)))
        result = 1
      else:
        result = 0
    else:
      result = 0
  else:
    result = 0

# ------------------------------------------------------------ construction ---

proc newVmProcess*(script: Script): VmProcess =
  result = VmProcess(
    script: script,
    holder: emptyValue(),
    byPromise: initTable[uint64, CoroBox](),
    byToken: initTable[uint64, CoroBox](),
    byHandle: initTable[uint64, CoroBox](),
    pendingYield: initTable[uint64, Value](),
    foreign: initTable[int64, ForeignBase]())
  result.session = newRuntimeSession(script,
    ext = coroExt,
    asyncMint = coroMint,
    asyncSettle = coroSettle,
    asyncSuspended = coroSuspended,
    externalHookCtx = cast[pointer](result),
    stringAddConcat = true)

proc applyHostVars*(p: VmProcess) =
  ## Apply registered host-variable initializers (`addVar`) to their
  ## module global slots. The session loader does not do this (the
  ## one-shot interpret path does), so hosts must call it after
  ## compileAndLoadModule and before executing any module init.
  for hv in p.script.hostVars:
    var v: Value
    case hv.value.kind
    of ckBits: v = fromBits(hv.value.bits)
    of ckString: v = newStringValueZ(p.session.rt, hv.value.str.cstring)
    discard moduleSetGlobal(p.session.rt, uint64(hv.moduleId),
      int(hv.slot), v)

proc executeAllInits*(p: VmProcess,
    entry: SessionModule): tuple[result: Value, status: int32] =
  ## Execute every compiled module's init function in dependency
  ## order (`script.initOrder`), returning the entry module's result.
  ## `session.executeModule` alone only runs the one module passed,
  ## which leaves imported files' globals (proc decls, vars) unset.
  result = (emptyValue(), runError)
  for m in p.script.initOrder:
    if m.id in p.session.modules:
      let sm = p.session.modules[m.id]
      let r = p.session.executeModule(sm)
      if sm.moduleId == entry.moduleId:
        result = r

proc destroySuspendedTasks*(p: VmProcess) =
  ## Release parked coroutine roots before closing the session.
  for box in p.byHandle.values:
    if box.state != bsCompleted and box.handle != 0:
      p.session.destroySuspended(box.handle)
      box.state = bsCompleted

proc closeVmProcess*(p: VmProcess) =
  if p != nil:
    destroySuspendedTasks(p)
    closeRuntimeSession(p.session)

# ------------------------------------------------------------ script calls ---

proc callScript*(p: VmProcess, fn: Value, args: openArray[Value]): Value =
  ## Call a script function from host code: reentrantly (`callFunction`)
  ## when a run is active on this thread, out-of-VM
  ## (`session.executeFunction`) otherwise. Raises CatchableError on
  ## failure, carrying the thrown value's display form.
  let rt = p.session.rt
  let ctx = currentExecContext(rt)
  var res: Value
  var status: int32
  if ctx != nil:
    (res, status) = callFunction(rt, fn, args)
  else:
    (res, status) = p.session.executeFunction(fn, args)
  if status == runReturn or status == runDone:
    return res
  raise newException(CatchableError,
    "script call failed: " & displayValue(rt, res))

# ------------------------------------------------------------ builtins -------

proc newCoroBox*(p: VmProcess, rt: Runtime, fn: Value,
    cargs: seq[Value], start: bool, hook: CoroSettleHook): Value =
  ## Create a coroutine box over `fn` bound to `cargs`, returning the
  ## box token value. `start` drives the first segment immediately
  ## (dispatch semantics: the first yield is spent). `hook`, when
  ## given, fires once at settle time.
  let box = CoroBox(fn: fn, args: cargs, token: newObjectValue(rt),
    state: bsCreated, result: emptyValue(), fresh: emptyValue(),
    onSettle: hook)
  discard pushRoot(rt, box.token)
  p.byToken[bitsOf(box.token)] = box
  rootValue(p, rt, box.token)
  discard popRoot(rt)
  # The box's fn/args live only in host seqs otherwise; root them
  # for the session so a collection between creation and settling
  # cannot free cells the segments still reference.
  rootValue(p, rt, fn)
  for a in cargs:
    rootValue(p, rt, a)
  if start:
    discard driveSegment(p, box, emptyValue())
    if box.hasFresh:
      box.hasFresh = false # dispatch spends the first yield
  box.token

proc driveOnce(p: VmProcess, box: CoroBox, deliver: Value): Value =
  ## resume() core: one segment; fresh yield or completion result.
  if box.state == bsCompleted:
    raise newException(CatchableError,
      "runtime error: coroutine is already completed")
  let segStatus = driveSegment(p, box, deliver)
  if box.hasFresh:
    let v = box.fresh
    box.hasFresh = false
    return v
  if box.state == bsCompleted:
    if box.rejected:
      raise newException(CatchableError,
        "coroutine threw: " & displayValue(p.session.rt, box.result))
    return box.result
  emptyValue()

proc installCoroutineBuiltins*(p: VmProcess, module: Module) =
  ## `dispatch`/`createCoro`/`resume`/`status` host procs. Arities are
  ## registered explicitly (the frontend does not fill defaults):
  ## dispatch/createCoro take fn plus 0..2 bound arguments.
  let script = p.script

  proc coroArgs(args: StackView, argc: int, skip: int): seq[Value] =
    result = @[]
    for i in skip ..< argc:
      result.add(args[i])

  proc coroCreator(start: bool): proc (rt: Runtime, args: StackView,
      argc: int): Value {.closure.} =
    result = proc (rt: Runtime, args: StackView, argc: int): Value =
      p.newCoroBox(rt, args[0], coroArgs(args, argc, 1), start, nil)

  add("dispatch", @[paramDef("f", ttyAny)], ttyAny, coroCreator(true))
  add("dispatch", @[paramDef("f", ttyAny), paramDef("a", ttyAny)],
    ttyAny, coroCreator(true))
  add("dispatch", @[paramDef("f", ttyAny), paramDef("a", ttyAny),
      paramDef("b", ttyAny)], ttyAny, coroCreator(true))
  add("createCoro", @[paramDef("f", ttyAny)], ttyAny, coroCreator(false))
  add("createCoro", @[paramDef("f", ttyAny), paramDef("a", ttyAny)],
    ttyAny, coroCreator(false))
  add("createCoro", @[paramDef("f", ttyAny), paramDef("a", ttyAny),
      paramDef("b", ttyAny)], ttyAny, coroCreator(false))

  add("resume", @[paramDef("c", ttyAny)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = lookupBox(p, args[0])
      if box == nil:
        raise newException(CatchableError, "resume: not a coroutine")
      p.driveOnce(box, emptyValue()))

  add("resume", @[paramDef("c", ttyAny), paramDef("v", ttyAny)], ttyAny,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = lookupBox(p, args[0])
      if box == nil:
        raise newException(CatchableError, "resume: not a coroutine")
      p.driveOnce(box, args[1]))

  add("status", @[paramDef("c", ttyAny)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = lookupBox(p, args[0])
      if box == nil:
        return newStringValueZ(rt, "invalid".cstring)
      let s = case box.state
        of bsCreated: "csCreated"
        of bsSuspended: "csSuspended"
        of bsCompleted: "csCompleted"
      newStringValueZ(rt, s.cstring))
