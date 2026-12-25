# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import pkg/openparser/regex
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc matchToValue(p: VmProcess, rt: Runtime, m: MatchResult,
    input: string): Value =
  var groups = newArr(rt, m.groupCount())
  var roots = 0
  discard pushRoot(rt, groups); inc roots
  for i in 1 .. m.groupCount():
    let gv = newStr(rt, m.group(i).str(input))
    discard pushRoot(rt, gv); inc roots
    arrayPush(groups, gv)
    discard popRoot(rt); dec roots
  var obj = newObj(rt)
  discard pushRoot(rt, obj); inc roots
  template setF(name: string, val: Value) =
    obj = objSet(rt, obj, name, val)
    discard pushRoot(rt, obj); inc roots
  setF("matched", newBool(m.matched))
  setF("start", newInt(int64(m.start)))
  setF("stop", newInt(int64(m.stop)))
  discard pushRoot(rt, groups); inc roots
  setF("groups", groups)
  setF("groupCount", newInt(int64(m.groupCount())))
  p.rootValue(rt, obj)
  for _ in 0 ..< roots:
    discard popRoot(rt)
  obj

proc initRegex*(script: Script, module: Module, p: VmProcess) =

  script.addProc(module, "match", @[paramDef("input", ttyString),
      paramDef("pattern", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let input = strVal(args[0])
      p.matchToValue(rt, match(strVal(args[1]), input), input))

  script.addProc(module, "find", @[paramDef("input", ttyString),
      paramDef("pattern", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let input = strVal(args[0])
      p.matchToValue(rt, find(strVal(args[1]), input), input))

  script.addProc(module, "findAll", @[paramDef("input", ttyString),
      paramDef("pattern", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let input = strVal(args[0])
      let matches = findAll(strVal(args[1]), input)
      result = newArr(rt, matches.len)
      discard pushRoot(rt, result)
      for m in matches:
        let mv = p.matchToValue(rt, m, input)
        discard pushRoot(rt, mv)
        arrayPush(result, mv)
        discard popRoot(rt)
      discard popRoot(rt))
