import std/json
import pkg/openparser/regex
import pkg/vancode/interpreter/[chunk, sym, value]
import pkg/vancode/interpreter/stdlib/[syslib, utils]

proc matchToJson(m: MatchResult, input: string): JsonNode =
  result = newJObject()
  result["matched"] = %(m.matched)
  result["start"] = %(m.start)
  result["stop"] = %(m.stop)
  var groups = newJArray()
  for i in 1 .. m.groupCount():
    groups.add(%(m.group(i).str(input)))
  result["groups"] = groups
  result["groupCount"] = %(m.groupCount())

proc initRegex*(script: Script, module: Module) =

  script.addProc(module, "match", @[paramDef("input", ttyString), paramDef("pattern", ttyString)], ttyJson,
    proc (args: StackView, argc: int): Value =
      let input = strFlat(args[0])
      result = initValue(matchToJson(match(strFlat(args[1]), input), input)))

  script.addProc(module, "find", @[paramDef("input", ttyString), paramDef("pattern", ttyString)], ttyJson,
    proc (args: StackView, argc: int): Value =
      let input = strFlat(args[0])
      result = initValue(matchToJson(find(strFlat(args[1]), input), input)))

  script.addProc(module, "findAll", @[paramDef("input", ttyString), paramDef("pattern", ttyString)], ttyJson,
    proc (args: StackView, argc: int): Value =
      let input = strFlat(args[0])
      let matches = findAll(strFlat(args[1]), input)
      var arr = newJArray()
      for m in matches:
        arr.add(matchToJson(m, input))
      result = initValue(arr))
