# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Dfkup extends VanCode at compile time through Voodoo. This module is
# the wires file: it must be imported FIRST by anything that pulls in
# the vancode frontend (registration order is load-bearing) and it
# imports no vancode modules itself.
#
# Registered here:
# - `enum` AST node kinds (`nkEnumDef`/`nkEnumField`); the lowering
#   guards for enums land with the typed-frontend work (Phase 3 of
#   plans/vanjit-migration-spikes.md).
# - Coroutine extension opcodes and guard lowering for `yield`,
#   `await`, and `then` on the backend async-segment contract.
# - The `&` binary guard (string concat vs bitwise and) and the
#   prefix `not` guard, neither of which the generic frontend lowers.
# - `iterator` declarations rewritten to coroutines: the statement
#   guard flips the kind so generic `nkCoroutine` handling compiles
#   them, and `for` desugars iterator calls to createCoro/resume loops
#   in the parser.

import pkg/voodoo/extensibles

const
  VanCodeCodegenModule = "vancode/frontend/codegen.nim"

block extendVanCodeForDfkup:

  extendEnum NodeKind:
    # `type Name = enum` declaration, and one of its fields.
    nkEnumDef
    nkEnumField

  extendObject do:
    type Ast = ref object        # required by `extendCase`
      forwardDecl*: seq[Node]

  extendModule VanCodeCodegenModule:

    type
      DfGenericInfo* = object
        typeParams*: seq[tuple[name: string, constraint: Node]]
        paramTypes*: seq[Node]
        retTy*: Node

    var
      dfGenericProcs*: Table[string, DfGenericInfo] =
        initTable[string, DfGenericInfo]()
        ## Generic proc declarations by normName (filled by the
        ## parser; read by the call guard for inference/checks).
      dfAwaitDepth*: int = 0
      dfAsyncFns*: Table[string, bool] = initTable[string, bool]()
      dfProcDefaults*: Table[string, seq[Node]] =
        initTable[string, seq[Node]]()
        ## Script-proc param default expressions by
        ## "<moduleId>/<normName>" (one entry per param, nil = none).
      dfObjDefaults*: Table[string, Table[string, Node]] =
        initTable[string, Table[string, Node]]()
        ## Object field default expressions by type key.
        ## Module-level async fn names ("<moduleId>/<normName>") for
        ## the direct-call guard (coroutine syms register as skProc).
        ## >0 while compiling an `await` operand (direct async calls
        ## are only legal there; see the call guard).
      dfEnumTypes*: Table[string, Sym] = initTable[string, Sym]()
        ## Enum types by "<moduleId>/<normName>" (populated by the
        ## nkTypeDef statement guard; read by the enum dot guard).
      dfEnumValues*: Table[string, string] = initTable[string, string]()
        ## Enum field values by "<enumKey>/<normFieldName>".

    import std/os

    const
      dfOpYield* = OpcodeId(2200)
        ## dst = slot receiving the resumer's argument on resume;
        ## a = yielded value slot. Parks the current coroutine ctx.
      dfOpAwaitStep* = OpcodeId(2201)
        ## dst = status slot (0 = completed, result in b slot;
        ## 1 = forwarded yield, value in imm slot; flags = scratch slot
        ## carrying the resumer argument for the next inner segment).
      dfOpAmp* = OpcodeId(2202)
      dfOpMethodCall* = OpcodeId(2203)
        ## Runtime method dispatch: dst=result, a=receiver slot,
        ## b=arg block base, imm=argc, key=member name. Field-first
        ## (object field proc called without receiver), else UFCS
        ## host-proc fallback.
        ## Runtime-typed `&`: string concat or bitwise and by operand
        ## kinds (host extension hook decides).


    proc dfMatchTypePattern*(pattern: Node, actual: Sym, anySym: Sym,
        typeParamNames: seq[string],
        bindings: var Table[string, Sym]): bool =
      if pattern == nil or pattern.kind == nkEmpty:
        return true
      if pattern.kind == nkIdent:
        for tp in typeParamNames:
          if tp == pattern.ident:
            if tp notin bindings:
              bindings[tp] = if actual != nil: actual else: anySym
            return true
        return true
      if pattern.kind == nkBracket and pattern.len > 1:
        let elem = if actual != nil: arrayElemOf(actual) else: nil
        return dfMatchTypePattern(pattern[1],
          if elem != nil: elem else: anySym, anySym,
          typeParamNames, bindings)
      true

    proc dfSubstRetType*(gen: VanCodeCodeGen, pattern: Node,
        bindings: Table[string, Sym]): Sym =
      if pattern == nil or pattern.kind == nkEmpty:
        return nil
      if pattern.kind == nkIdent:
        if pattern.ident in bindings:
          return bindings[pattern.ident]
        return nil
      if pattern.kind == nkBracket and pattern.len > 1 and
          gen.module != nil:
        let base = gen.module.sym(pattern[0].ident)
        if base != nil:
          var args: seq[Sym] = @[]
          for i in 1 ..< pattern.len:
            let a = gen.dfSubstRetType(pattern[i], bindings)
            args.add(if a != nil: a else: gen.module.sym("any"))
          return instantiateType(base, args)
      nil

    proc dfPeekType*(gen: VanCodeCodeGen, n: Node): Sym =
      ## Best-effort static type of an expression without compiling
      ## it (for overload feasibility checks in guards).
      if n == nil or gen.module == nil:
        return nil
      case n.kind
      of nkIdent:
        let k = envKey(n.ident)
        if k in gen.envTypes:
          return gen.envTypes[k]
        let s2 = gen.module.sym(n.ident)
        if s2 != nil:
          if s2.kind in skVars:
            return s2.varTy
          if s2.kind in skCallable:
            return s2.returnTy
        nil
      of nkString:
        gen.module.sym("string")
      of nkInt:
        gen.module.sym("int")
      of nkFloat:
        gen.module.sym("float")
      of nkBool:
        gen.module.sym("bool")
      of nkCall:
        if n.len > 0 and n[0].kind == nkIdent:
          let s2 = gen.module.sym(n[0].ident)
          if s2 != nil:
            if s2.kind == skChoice and s2.choices.len > 0:
              return s2.choices[0].returnTy
            return s2.returnTy
        elif n.len > 0 and n[0].kind == nkDot and n[0].len >= 2:
          # Chained method call `recv.member(args)`: peek the
          # candidate proc's return type so UFCS on the outer call
          # can stay compile-time (receiver is a call, not a name).
          # With overloads, select by the receiver's static type
          # (first parameter) so chains pick the right overload's
          # return type, not an arbitrary choice's.
          let member = keyNameOf(n[0][1])
          if member.len > 0:
            let cand = gen.module.sym(member)
            if cand != nil:
              if cand.kind == skChoice and cand.choices.len > 0:
                let recvTy = gen.dfPeekType(n[0][0])
                if recvTy != nil:
                  for ch in cand.choices:
                    if ch.kind in skCallable and ch.params.len > 0 and
                        sameType(ch.params[0].ty, recvTy):
                      return ch.returnTy
                return cand.choices[0].returnTy
              return cand.returnTy
        nil
      else:
        nil

    proc dfYieldGuard*(gen: VanCodeCodeGen, node: Node): tuple[handled: bool, slot: int] =
      var vSlot: int
      if node.len > 0:
        vSlot = gen.compileExpr(node[0])
      else:
        vSlot = gen.allocSlot()
        gen.emit(opLoadEmpty, int32(vSlot), -1, -1)
      let dst = gen.allocSlot()
      gen.emit(dfOpYield, int32(dst), int32(vSlot), -1)
      gen.freeSlot(vSlot)
      (true, dst)

    proc dfAwaitGuard*(gen: VanCodeCodeGen, node: Node): tuple[handled: bool, slot: int] =
      ## await expr: drive operand coroutine; loop forwarding yields:
      ##   L: dfOpAwaitStep(status, operand, result, imm=yieldSlot, flags=scratch)
      ##      jumpIfFalse(status) -> done
      ##      dfOpYield(scratch, yieldSlot)   # park B, yield forwarded value
      ##      jump L
      ##   done: result
      ## At top level (no async promise on the ctx) the yield hook
      ## discards forwarded values instead of parking, so a top-level
      ## await drives to completion exactly like the old semantics.
      inc dfAwaitDepth
      let operandSlot = gen.compileExpr(node[0])
      dec dfAwaitDepth
      let statusSlot = gen.allocSlot()
      let resultSlot = gen.allocSlot()
      let yieldSlot = gen.allocSlot()
      let scratchSlot = gen.allocSlot()
      let loopPc = gen.emit(dfOpAwaitStep, int32(statusSlot),
        int32(operandSlot), int32(resultSlot), int64(yieldSlot),
        KeyId(0), uint32(scratchSlot))
      let jf = gen.emit(opJumpIfFalse, -1, int32(statusSlot), -1, -1)
      gen.emit(dfOpYield, int32(scratchSlot), int32(yieldSlot), -1)
      gen.emit(opJump, -1, -1, -1, int64(loopPc))
      gen.patchJump(jf, gen.instrs.len)
      gen.freeSlot(operandSlot)
      gen.freeSlot(statusSlot)
      gen.freeSlot(yieldSlot)
      gen.freeSlot(scratchSlot)
      (true, resultSlot)

    proc dfThenGuard*(gen: VanCodeCodeGen, node: Node): tuple[handled: bool, slot: int] =
      ## nkThen [awaitNode, callNode]: the parser already inserted
      ## awaitNode as callNode[1] (first argument), so compile the
      ## await once and reuse its slot for argument 0.
      let awaitRes = gen.compileExpr(node[0])
      let call = node[1]
      let argc = call.len - 1
      let argBase = if argc > 0: gen.allocBlock(argc) else: gen.allocSlot()
      gen.emit(opMove, int32(argBase), int32(awaitRes), -1)
      gen.freeSlot(awaitRes)
      for i in 1 ..< argc:
        let a = gen.compileExpr(call[i + 1])
        gen.emit(opMove, int32(argBase + i), int32(a), -1)
        gen.freeSlot(a)
      let callee = gen.compileExpr(call[0])
      let dst = gen.allocSlot()
      gen.emit(opCall, int32(dst), int32(callee), int32(argBase), int64(argc))
      gen.freeSlot(callee)
      if argc > 0:
        gen.freeBlock(argBase, argc)
      else:
        gen.freeSlot(argBase)
      # Restore the callee's declared return type as the expression
      # type (compiling the callee left the proc type behind).
      if call[0].kind == nkIdent and gen.module != nil:
        let sym = gen.module.sym(call[0].ident)
        if sym != nil and sym.returnTy != nil:
          gen.exprType = sym.returnTy
      (true, dst)

    proc dfBracketGuard*(gen: VanCodeCodeGen, node: Node): tuple[handled: bool, slot: int] =
      ## `base["key"]` on objects/json: the generic bracket path
      ## rejects string indexes in strict mode, so lower string-keyed
      ## brackets to property access (core opGetProperty + hook).
      if node.kind != nkBracket or node.len < 2 or
          node[1].kind != nkString:
        return (false, -1)
      let base = gen.compileExpr(node[0])
      let dst = gen.allocSlot()
      gen.emit(opGetProperty, int32(dst), int32(base), -1, 0,
        gen.internName(node[1].stringVal))
      gen.freeSlot(base)
      (true, dst)

    proc dfExprGuard*(gen: VanCodeCodeGen, node: Node): tuple[handled: bool, slot: int] =
      case node.kind
      of nkDocComment:
        let slot = gen.allocSlot()
        gen.emit(opLoadEmpty, int32(slot), -1, -1)
        result = (true, slot)
      of nkYield: result = gen.dfYieldGuard(node)
      of nkAwait: result = gen.dfAwaitGuard(node)
      of nkThen: result = gen.dfThenGuard(node)
      of nkBracket: result = gen.dfBracketGuard(node)
      else: result = (false, -1)

    proc dfUnaryGuard*(gen: VanCodeCodeGen, op: string,
        operand: Node): tuple[handled: bool, slot: int] =
      if op != "not":
        return (false, -1)
      let a = gen.compileExpr(operand)
      let dst = gen.allocSlot()
      let jf = gen.emit(opJumpIfFalse, -1, int32(a), -1, -1)
      gen.emitLoadConst(dst, boolValue(false))
      let j = gen.emit(opJump, -1, -1, -1, -1)
      gen.patchJump(jf, gen.instrs.len)
      gen.emitLoadConst(dst, boolValue(true))
      gen.patchJump(j, gen.instrs.len)
      gen.freeSlot(a)
      (true, dst)

  extendCaseStmt "vancodeExprGuard":
    case true
    of true:
      if node.kind == nkDot and node.len >= 2 and gen.module != nil:
        var enumSym: Sym = nil
        var enumKey = ""
        var enumField: Node = nil
        if node[0].kind == nkIdent:
          let cand = gen.module.sym(node[0].ident)
          if cand != nil and cand.kind == skType:
            let k = $(if cand.owner != nil: cand.owner.id
              else: gen.module.id) & "/" & normName(node[0].ident)
            if dfEnumTypes.len > 0 and k in dfEnumTypes:
              enumSym = cand
              enumKey = k
              enumField = node[1]
        elif node[0].kind == nkDot and node[0].len >= 2 and
            node[0][0].kind == nkIdent and node[0][1].kind == nkIdent:
          let am = gen.moduleByAlias(node[0][0].ident)
          if am != nil:
            let cand = am.sym(node[0][1].ident)
            if cand != nil and cand.kind == skType:
              let k = $(if cand.owner != nil: cand.owner.id
                else: am.id) & "/" & normName(node[0][1].ident)
              if dfEnumTypes.len > 0 and k in dfEnumTypes:
                enumSym = cand
                enumKey = k
                enumField = node[1]
        if enumSym != nil and enumField != nil and
            enumField.kind == nkIdent:
          let fk = normName(enumField.ident)
          if fk notin enumSym.objectFields:
            raise newException(ValueError, "field '" & fk &
              "' does not exist for <" & $enumSym & ">")
          result = gen.allocSlot()
          gen.emitLoadStringConst(result, dfEnumValues[enumKey & "/" & fk])
          gen.exprType = enumSym
          handled = true
      if handled:
        discard
      else:
        let g = gen.dfExprGuard(node)
        if g.handled:
          handled = true
          result = g.slot

  extendCaseStmt "vancodeBinaryGuard":
    case true
    of true:
      # Inline at the anchor (not a helper) so the full codegen scope
      # is available for result typing. Handles: `&` (concat/bitand),
      # int arithmetic staying int (typed int32 ops), and enum-aware
      # `==`/`!=` (cross-enum comparison is a type mismatch).
      if op == "&" or op == "/" or op == "%" or op == "+" or
          op == "-" or op == "*" or op == "==" or op == "!=":
        let bgA = gen.compileExpr(left)
        let bgATy = gen.exprType
        let bgB = gen.compileExpr(right)
        let bgBTy = gen.exprType
        let bgDst = gen.allocSlot()
        let bgAStr = bgATy != nil and typeKindOf(bgATy) == ttyString
        let bgBStr = bgBTy != nil and typeKindOf(bgBTy) == ttyString
        let bgAInt = bgATy != nil and typeKindOf(bgATy) == ttyInt
        let bgBInt = bgBTy != nil and typeKindOf(bgBTy) == ttyInt
        if op == "==" or op == "!=":
          proc bgIsEnum(sym: Sym): bool =
            for v in dfEnumTypes.values:
              if cast[pointer](v) == cast[pointer](sym):
                return true
            false
          if bgATy != nil and bgBTy != nil and
              cast[pointer](bgATy) != cast[pointer](bgBTy) and
              bgIsEnum(bgATy) and bgIsEnum(bgBTy):
            raise newException(ValueError,
              "type mismatch: cannot compare <" & $bgATy & "> with <" &
              $bgBTy & ">")
          gen.emit(if op == "==": opEq else: opNe,
            int32(bgDst), int32(bgA), int32(bgB))
          gen.exprType = gen.typeSym(ttyBool)
        elif op == "&":
          if bgAStr or bgBStr:
            gen.emit(opAddNumber, int32(bgDst), int32(bgA), int32(bgB))
            gen.exprType = gen.typeSym(ttyString)
          elif bgAInt and bgBInt:
            gen.emit(opBitAnd, int32(bgDst), int32(bgA), int32(bgB))
            gen.exprType = gen.typeSym(ttyInt)
          else:
            gen.emit(dfOpAmp, int32(bgDst), int32(bgA), int32(bgB))
            gen.exprType = gen.orAny(nil)
        elif bgAInt and bgBInt and (op == "/" or op == "%"):
          # Only division/modulo keep typed int ops here: they carry
          # the truncating semantics dfkup int math expects. Bert for
          # +,-,* the number ops are used and the optimizing tier
          # re-specializes to int32 internally when it can prove the
          # operands (emitting opAddInt32 directly crashes Baseline
          # in recursive shapes like fib; see spikes doc).
          gen.emit(if op == "/": opDivInt32 else: opModInt32,
            int32(bgDst), int32(bgA), int32(bgB))
          gen.exprType = gen.typeSym(ttyInt)
        else:
          let bgNumOp = case op
            of "+": opAddNumber
            of "-": opSubNumber
            of "*": opMulNumber
            of "/": opDivNumber
            else: opModNumber
          gen.emit(bgNumOp, int32(bgDst), int32(bgA), int32(bgB))
          gen.exprType = gen.binaryResultType(op, bgATy, bgBTy)
        gen.freeSlot(bgB)
        gen.freeSlot(bgA)
        result = bgDst
        handled = true

  extendCaseStmt "vancodeUnaryGuard":
    case true
    of true:
      let g = gen.dfUnaryGuard(op, operand)
      if g.handled:
        handled = true
        result = g.slot


  extendCaseStmt "vancodeCallGuard":
    case true
    of true:
      # UFCS: `recv.member(args)` where `member` is not a field of the
      # receiver's object type falls back to the global proc
      # `member(recv, args...)`. Field-first rule: when the receiver's
      # static object type declares the field, the generic
      # property+indirect-call path handles it untouched. Alias
      # qualified calls (`alias.proc(...)`) also stay generic.
      if node.len >= 1 and node[0].kind == nkIdent and gen.module != nil and
          dfAwaitDepth == 0:
        let asyncSym = gen.module.sym(node[0].ident)
        if (asyncSym != nil and asyncSym.kind == skCoroutine) or
            (dfAsyncFns.len > 0 and dfAsyncFns.getOrDefault(
              $gen.module.id & "/" & normName(node[0].ident), false)):
          raise newException(ValueError, "'" & node[0].ident &
            "' is an async function, so it cannot be called directly: " &
            "use 'await " & node[0].ident &
            "(...)' for its result, or 'dispatch(" & node[0].ident &
            ", ...)' for the coroutine")
      if not handled and node.len >= 1 and node[0].kind == nkIdent and
          gen.module != nil:
        # Generic proc call: infer type bindings from argument types,
        # check constraints, then call the (once-compiled) generic
        # body whose type params were substituted by the parser.
        let gName = normName(node[0].ident)
        if dfGenericProcs.len > 0 and gName in dfGenericProcs and
            dfAwaitDepth >= 0:
          let gInfo = dfGenericProcs[gName]
          let gCand = procCandidate(gen.module, node[0].ident)
          if gCand != nil:
            let gArgc = node.len - 1
            let gBase = if gArgc > 0:
              gen.allocBlock(gArgc) else: gen.allocSlot()
            var gTys: seq[Sym] = @[]
            for gi in 0 ..< gArgc:
              let gA = gen.compileExpr(node[gi + 1])
              gTys.add(gen.exprType)
              gen.emit(opMove, int32(gBase + gi), int32(gA), -1)
              gen.freeSlot(gA)
            var gBindings = initTable[string, Sym]()
            var gTypeNames: seq[string] = @[]
            for tp in gInfo.typeParams:
              gTypeNames.add(tp.name)
            for gi in 0 ..< min(gArgc, gInfo.paramTypes.len):
              discard dfMatchTypePattern(gInfo.paramTypes[gi], gTys[gi],
                gen.anyType(), gTypeNames, gBindings)
            for tp in gInfo.typeParams:
              if tp.name notin gBindings:
                raise newException(ValueError,
                  "could not infer generic params for '" &
                  node[0].ident & "'")
            for tp in gInfo.typeParams:
              if tp.constraint != nil:
                let (cty, cok) = gen.resolveAnnotation(tp.constraint)
                if cok and cty != nil:
                  gen.checkAssignable(cty, gBindings[tp.name],
                    "generic constraint")
            if gCand.hostId >= 0:
              result = gen.emitHostCallArgs(gCand, gArgc, gBase)
            else:
              let gCallee = gen.allocSlot()
              gen.emitLoadSym(gCand, gCallee)
              result = gen.allocSlot()
              gen.emit(opCall, int32(result), int32(gCallee),
                int32(gBase), int64(gArgc))
              gen.freeSlot(gCallee)
            if gArgc > 0:
              gen.freeBlock(gBase, gArgc)
            else:
              gen.freeSlot(gBase)
            gen.exprType = gen.orAny(
              gen.dfSubstRetType(gInfo.retTy, gBindings))
            handled = true
      if not handled and node.len >= 1 and node[0].kind == nkIdent and
          gen.module != nil:
        # Nominal cross-module type check with file names: passing a
        # value of one module's named type to a parameter typed with
        # another module's same-named type is a type mismatch that
        # names both files (the preset frontend message does not).
        let nomCand = procCandidate(gen.module, node[0].ident)
        if nomCand != nil and nomCand.kind != skChoice:
          let nomArgc = node.len - 1
          if nomArgc == nomCand.params.len:
            var nomHasNominal = false
            for nomP in nomCand.params:
              if nomP.ty != nil and typeKindOf(nomP.ty) == ttyObject and
                  nomP.ty.stamp.path.len > 0:
                nomHasNominal = true
                break
            if nomHasNominal:
              let nomBase = if nomArgc > 0:
                gen.allocBlock(nomArgc) else: gen.allocSlot()
              var nomTys: seq[Sym] = @[]
              for nomI in 0 ..< nomArgc:
                let nomA = gen.compileExpr(node[nomI + 1])
                nomTys.add(gen.exprType)
                gen.emit(opMove, int32(nomBase + nomI), int32(nomA), -1)
                gen.freeSlot(nomA)
              for nomI in 0 ..< nomArgc:
                let nomArgTy = nomTys[nomI]
                let nomParamTy = nomCand.params[nomI].ty
                if nomArgTy != nil and nomParamTy != nil and
                    typeKindOf(nomArgTy) == ttyObject and
                    typeKindOf(nomParamTy) == ttyObject and
                    cast[pointer](nomArgTy) != cast[pointer](nomParamTy) and
                    nomArgTy.stamp.path.len > 0 and
                    nomParamTy.stamp.path.len > 0 and
                    (nomArgTy.stamp.path != nomParamTy.stamp.path or
                     nomArgTy.stamp.ordinal != nomParamTy.stamp.ordinal):
                  raise newException(ValueError,
                    "type mismatch: '" & $nomArgTy & "' from " &
                    (nomArgTy.stamp.path.splitFile().name & nomArgTy.stamp.path.splitFile().ext) &
                    " is not assignable to '" & $nomParamTy & "' from " &
                    (nomParamTy.stamp.path.splitFile().name & nomParamTy.stamp.path.splitFile().ext))
              if nomCand.hostId >= 0:
                result = gen.emitHostCallArgs(nomCand, nomArgc, nomBase)
              else:
                let nomCallee = gen.allocSlot()
                gen.emitLoadSym(nomCand, nomCallee)
                result = gen.allocSlot()
                gen.emit(opCall, int32(result), int32(nomCallee),
                  int32(nomBase), int64(nomArgc))
                gen.freeSlot(nomCallee)
              if nomArgc > 0:
                gen.freeBlock(nomBase, nomArgc)
              else:
                gen.freeSlot(nomBase)
              gen.exprType = gen.orAny(nomCand.returnTy)
              handled = true
      if not handled and node.len >= 1 and node[0].kind == nkIdent and
          gen.module != nil:
        # Default arguments: the generic frontend fills missing
        # params with undefined, so calls omitting trailing defaulted
        # params are compiled here with default exprs/values filled.
        let defCand = procCandidate(gen.module, node[0].ident)
        if defCand != nil:
          var defTargets: seq[Sym] = @[]
          if defCand.kind == skChoice:
            defTargets = defCand.choices
          else:
            defTargets = @[defCand]
          let defArgc = node.len - 1
          let defKey = $gen.module.id & "/" & normName(node[0].ident)
          let scriptDefaults = if dfProcDefaults.len > 0:
            dfProcDefaults.getOrDefault(defKey) else: @[]
          for defSym in defTargets:
            let defPc = defSym.params.len
            if defArgc >= defPc:
              continue
            var defFeasible = true
            for defAi in 0 ..< defArgc:
              let defPeek = gen.dfPeekType(node[defAi + 1])
              let defParamTy = defSym.params[defAi].ty
              if defPeek != nil and defParamTy != nil and
                  not isAssignableTo(defParamTy, defPeek):
                defFeasible = false
                break
            if not defFeasible:
              continue
            for defPi in defArgc ..< defPc:
              let pp = defSym.params[defPi]
              let hasHostDef = pp.hasDefault and
                not isEmpty(pp.defaultVal)
              let hasScriptDef = defPi < scriptDefaults.len and
                scriptDefaults[defPi] != nil
              if not hasHostDef and not hasScriptDef:
                defFeasible = false
                break
            if not defFeasible:
              continue
            let defBase = if defPc > 0:
              gen.allocBlock(defPc) else: gen.allocSlot()
            for defAi in 0 ..< defArgc:
              let defA = gen.compileExpr(node[defAi + 1])
              gen.emit(opMove, int32(defBase + defAi), int32(defA), -1)
              gen.freeSlot(defA)
            for defPi in defArgc ..< defPc:
              let defSlot = gen.allocSlot()
              if defPi < scriptDefaults.len and
                  scriptDefaults[defPi] != nil:
                let defExprSlot = gen.compileExpr(scriptDefaults[defPi])
                gen.emit(opMove, int32(defSlot), int32(defExprSlot), -1)
                gen.freeSlot(defExprSlot)
              else:
                gen.emitLoadConst(defSlot, defSym.params[defPi].defaultVal)
              gen.emit(opMove, int32(defBase + defPi), int32(defSlot), -1)
              gen.freeSlot(defSlot)
            if defSym.hostId >= 0:
              result = gen.emitHostCallArgs(defSym, defPc, defBase)
            else:
              let defCallee = gen.allocSlot()
              gen.emitLoadSym(defSym, defCallee)
              result = gen.allocSlot()
              gen.emit(opCall, int32(result), int32(defCallee),
                int32(defBase), int64(defPc))
              gen.freeSlot(defCallee)
            if defPc > 0:
              gen.freeBlock(defBase, defPc)
            else:
              gen.freeSlot(defBase)
            gen.exprType = gen.orAny(defSym.returnTy)
            handled = true
            break
      if node.len >= 1 and node[0].kind == nkIdent and gen.module != nil:
        # Typed object construction: `User(name: "x", age: 1)` where
        # User is a declared object type -> object cell with named
        # fields (positional args map by declaration order).
        let ctorSym = gen.module.sym(node[0].ident)
        if ctorSym != nil and ctorSym.kind == skType and
            typeKindOf(ctorSym) == ttyObject and
            (dfEnumTypes.len == 0 or
             ($gen.module.id & "/" & normName(node[0].ident)) notin dfEnumTypes):
          result = gen.allocSlot()
          gen.emit(opNewObject, int32(result), -1, -1)
          var ctorIdx = 0
          for argI in 1 ..< node.len:
            let argNode = node[argI]
            var fname = ""
            var fval: Node = argNode
            if argNode.kind == nkColon and argNode.len >= 2:
              fname = identOf(argNode[0])
              fval = argNode[1]
            else:
              for _, fld in ctorSym.objectFields:
                if fld.id == ctorIdx:
                  fname = fld.name
                  break
            inc ctorIdx
            if fname.len == 0 or
                normName(fname) notin ctorSym.objectFields:
              raise newException(ValueError, "field '" & fname &
                "' does not exist for <" & $ctorSym & ">")
            let valueSlot = gen.compileExpr(fval)
            let key = gen.internName(fname)
            gen.emit(opSetProperty, int32(valueSlot), int32(result), -1, 0, key)
            gen.freeSlot(valueSlot)
          block fillFieldDefaults:
            let typeKey = $gen.module.id & "/" & normName(node[0].ident)
            if dfObjDefaults.len > 0 and typeKey in dfObjDefaults:
              var provided: seq[string] = @[]
              for argI in 1 ..< node.len:
                let argNode = node[argI]
                if argNode.kind == nkColon and argNode.len >= 2:
                  provided.add(normName(identOf(argNode[0])))
              let defaults = dfObjDefaults[typeKey]
              for fk, fld in ctorSym.objectFields:
                if fk notin provided and defaults.len > 0 and
                    defaults.hasKey(fk):
                  let valueSlot = gen.compileExpr(defaults[fk])
                  let key = gen.internName(fld.name)
                  gen.emit(opSetProperty, int32(valueSlot),
                    int32(result), -1, 0, key)
                  gen.freeSlot(valueSlot)
          gen.exprType = ctorSym
          handled = true
      if not handled and node.len >= 1 and node[0].kind == nkDot and node[0].len >= 2 and
          gen.module != nil:
        let ufcsMember = keyNameOf(node[0][1])
        let ufcsCand = if ufcsMember.len > 0:
          procCandidate(gen.module, ufcsMember) else: nil
        var ufcsPeekTy: Sym = nil
        if node[0][0].kind == nkIdent:
          let rn = node[0][0].ident
          let rk = envKey(rn)
          if rk in gen.envTypes:
            ufcsPeekTy = gen.envTypes[rk]
          else:
            let vs = selectVarSym(gen.module, rn)
            if vs != nil:
              ufcsPeekTy = vs.varTy
        if ufcsPeekTy == nil:
          # Chained receivers (`b.where(x).all()`): peek the static
          # type of the receiver expression so the outer call can
          # still resolve compile-time UFCS.
          ufcsPeekTy = gen.dfPeekType(node[0][0])
        let ufcsFieldFirst = ufcsPeekTy != nil and
          typeKindOf(ufcsPeekTy) == ttyObject and
          ufcsPeekTy.objectFields.hasKey(normName(ufcsMember))
        if ufcsPeekTy != nil and typeKindOf(ufcsPeekTy) == ttyJson and
            not ufcsFieldFirst:
          # Json values have a fixed accessor set (getInt/getFloat/
          # getBool/getStr/pretty/get...); anything else is a
          # compile error, matching the old frontend's rejection.
          let jsonMethods = ["getInt", "getFloat", "getBool", "getStr",
            "pretty", "get", "keys", "values", "dumpJson", "toJson",
            "len", "length"]
          if ufcsMember notin jsonMethods and ufcsCand == nil:
            raise newException(ValueError, "type mismatch: '" &
              ufcsMember & "' does not exist for <json>")
        if ufcsCand != nil and
            gen.moduleByAlias(identOf(node[0][0])) == nil:
          let ufcsRuntime = not ufcsFieldFirst and
            (ufcsPeekTy == nil or typeKindOf(ufcsPeekTy) == ttyAny or
             (typeKindOf(ufcsPeekTy) == ttyObject and
              ufcsPeekTy.objectFields.len == 0))
          if ufcsRuntime:
            # Static type cannot decide field-vs-UFCS (untyped
            # object literal receiver): dispatch at runtime.
            let ufcsRArgc = node.len - 1
            let ufcsRBase = if ufcsRArgc > 0:
              gen.allocBlock(ufcsRArgc) else: gen.allocSlot()
            var ufcsRTys: seq[Sym] = @[]
            for ufcsRI in 0 ..< ufcsRArgc:
              let ufcsRA = gen.compileExpr(node[ufcsRI + 1])
              ufcsRTys.add(gen.exprType)
              gen.emit(opMove, int32(ufcsRBase + ufcsRI), int32(ufcsRA), -1)
              gen.freeSlot(ufcsRA)
            let ufcsRecvSlot = gen.compileExpr(node[0][0])
            result = gen.allocSlot()
            gen.emit(dfOpMethodCall, int32(result), int32(ufcsRecvSlot),
              int32(ufcsRBase), int64(ufcsRArgc), gen.internName(ufcsMember))
            gen.freeSlot(ufcsRecvSlot)
            if ufcsRArgc > 0:
              gen.freeBlock(ufcsRBase, ufcsRArgc)
            else:
              gen.freeSlot(ufcsRBase)
            gen.exprType = gen.orAny(nil)
            handled = true
          elif not ufcsFieldFirst:
            let ufcsArgc = node.len - 1
            let ufcsTotal = ufcsArgc + 1
            let ufcsBase = gen.allocBlock(ufcsTotal)
            var ufcsTys: seq[Sym] = @[]
            let ufcsRecv = gen.compileExpr(node[0][0])
            ufcsTys.add(gen.exprType)
            gen.emit(opMove, int32(ufcsBase), int32(ufcsRecv), -1)
            gen.freeSlot(ufcsRecv)
            for ufcsI in 0 ..< ufcsArgc:
              let ufcsA = gen.compileExpr(node[ufcsI + 1])
              ufcsTys.add(gen.exprType)
              gen.emit(opMove, int32(ufcsBase + ufcsI + 1), int32(ufcsA), -1)
              gen.freeSlot(ufcsA)
            let (ufcsBest, ufcsAmb) = pickOverload(ufcsCand, ufcsTys, ufcsTotal)
            if ufcsBest != nil and not ufcsAmb:
              if ufcsBest.hostId >= 0:
                result = gen.emitHostCallArgs(ufcsBest, ufcsTotal, ufcsBase)
              else:
                let ufcsCallee = gen.allocSlot()
                gen.emitLoadSym(ufcsBest, ufcsCallee)
                result = gen.allocSlot()
                gen.emit(opCall, int32(result), int32(ufcsCallee),
                  int32(ufcsBase), int64(ufcsTotal))
                gen.freeSlot(ufcsCallee)
              gen.exprType = gen.orAny(ufcsBest.returnTy)
            else:
              let ufcsMiss = gen.module.sym("__dfkupUfcsMissing")
              if ufcsMiss != nil and ufcsMiss.hostId >= 0:
                let ufcsNameSlot = gen.allocSlot()
                gen.emitLoadStringConst(ufcsNameSlot, ufcsMember)
                let ufcsMissBase = gen.allocBlock(1)
                gen.emit(opMove, int32(ufcsMissBase), int32(ufcsNameSlot), -1)
                gen.freeSlot(ufcsNameSlot)
                result = gen.emitHostCallArgs(ufcsMiss, 1, ufcsMissBase)
                gen.freeBlock(ufcsMissBase, 1)
                gen.exprType = gen.orAny(ufcsMiss.returnTy)
              else:
                result = gen.allocSlot()
                gen.emit(opLoadEmpty, int32(result), -1, -1)
                gen.exprType = gen.orAny(nil)
            gen.freeBlock(ufcsBase, ufcsTotal)
            handled = true

  extendCaseStmt "vancodeStmtGuard":
    case true
    of true:
      if node.kind == nkDocComment:
        handled = true
      elif node.kind == nkYield:
        let slot = gen.compileExpr(node)
        gen.freeSlot(slot)
        handled = true
      elif node.kind == nkTypeDef:
        for child in node.children:
          if child.kind == nkObject and gen.module != nil:
            let nameNode = child[0]
            let typeName = identOf(nameNode)
            if typeName.len == 0:
              raise newException(ValueError,
                "unsupported type declaration name")
            var fields: seq[tuple[name: string, ty: Sym]] = @[]
            if child.len > 1 and child[1].kind == nkRecFields:
              for defs in child[1].children:
                if defs.kind != nkIdentDefs or defs.len < 1:
                  continue
                let fname = identOf(defs[0])
                var fty: Sym = nil
                if defs.len > 1:
                  let (resolvedTy, ok) = gen.resolveAnnotation(defs[1])
                  gen.checkAnnotation(defs[1], ok)
                  fty = resolvedTy
                if fty == nil:
                  fty = gen.anyType()
                fields.add((name: fname, ty: fty))
            discard newObjectType(gen.module, typeName, fields,
              exportedIdent(nameNode))
            block captureFieldDefaults:
              let typeKey = $gen.module.id & "/" & normName(typeName)
              var defaults = initTable[string, Node]()
              if child.len > 1 and child[1].kind == nkRecFields:
                for defs in child[1].children:
                  if defs.kind == nkIdentDefs and defs.len > 2 and
                      defs[^1].kind != nkEmpty:
                    defaults[normName(identOf(defs[0]))] = defs[^1]
              dfObjDefaults[typeKey] = defaults
          elif child.kind == nkEnumDef and gen.module != nil:
            let nameNode = child[0]
            let typeName = identOf(nameNode)
            if typeName.len == 0:
              raise newException(ValueError,
                "unsupported enum declaration name")
            let enumSym = newObjectType(gen.module, typeName, @[],
              exportedIdent(nameNode))
            let enumKey = $gen.module.id & "/" & normName(typeName)
            dfEnumTypes[enumKey] = enumSym
            for fi in 1 ..< child.len:
              let field = child[fi]
              if field.len < 2:
                continue
              let fname = field[0].ident
              let fk = normName(fname)
              enumSym.objectFields[fk] = ObjectField(
                id: fi - 1, name: fname, ty: enumSym)
              dfEnumValues[enumKey & "/" & fk] = field[1].stringVal
        handled = true
      elif node.kind == nkCoroutine:
        if gen.module != nil and node.len > 0:
          dfAsyncFns[$gen.module.id & "/" &
            normName(identOf(node[0]))] = true
        # not handled: generic nkCoroutine compilation proceeds
      if node.kind in {nkProc, nkCoroutine} and gen.module != nil and
          node.len > 2:
        var pdefs: seq[Node] = @[]
        let fp = node[2]
        if fp != nil and fp.kind == nkFormalParams:
          for i in 1 ..< fp.len:
            let defsNode = fp[i]
            if defsNode != nil and defsNode.len > 2 and
                defsNode[^1].kind != nkEmpty:
              pdefs.add(defsNode[^1])
            else:
              pdefs.add(nil)
        dfProcDefaults[$gen.module.id & "/" &
          normName(identOf(node[0]))] = pdefs
      elif node.kind == nkIterator:
        # Iterators are coroutines the `for` desugar drives stepwise;
        # flip the kind and let generic nkCoroutine handling compile it.
        node.kind = nkCoroutine
