# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import std/[json, memfiles, os, tempfiles]
import pkg/openparser/csv
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc collectCsv(mf: MemFile, options: CsvOptions): JsonNode =
  var rows = newJArray()
  parseCsv(mf, proc(fields: openArray[CsvFieldSlice], row: int): bool =
    var arr = newJArray()
    for f in fields:
      arr.add(%(f.toString()))
    rows.add(arr)
    true, options)
  result = rows

proc parseCsvString(s: string, delimiter: char): JsonNode =
  if s.len == 0:
    return newJArray()
  let (tmpFile, tmpPath) = createTempFile("dfkup_csv_", ".tmp")
  try:
    tmpFile.write(s)
    tmpFile.close()
    var mf = memfiles.open(tmpPath, mode = fmRead)
    defer: mf.close()
    var options = defaultCsvOptions()
    options.delimiter = delimiter
    result = collectCsv(mf, options)
  finally:
    removeFile(tmpPath)

proc initCsv*(script: Script, module: Module, p: VmProcess) =


  proc delimOf(args: StackView, argc: int): char =
    if argc > 1:
      let d = strVal(args[1])
      if d.len > 0:
        return d[0]
    ','

  add("parseCsv", @[paramDef("s", ttyString),
      paramDef("delimiter", ttyString, newStr(p.session.rt, ","))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, parseCsvString(strVal(args[0]), delimOf(args, argc))))

  add("parseCsvFile", @[paramDef("path", ttyString),
      paramDef("delimiter", ttyString, newStr(p.session.rt, ","))], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var options = defaultCsvOptions()
      options.delimiter = delimOf(args, argc)
      var mf = memfiles.open(strVal(args[0]), mode = fmRead)
      defer: mf.close()
      jsonToValue(rt, collectCsv(mf, options)))
