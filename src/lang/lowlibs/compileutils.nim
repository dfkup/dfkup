# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## Shared helper for the `llm` stdlib module.
##
## `compileCode` parses and compiles inline dfkup source at init time for
## the `llm` module's coroutine helpers. `src/lang/compileutils.nim` is the
## equivalent copy used by `libsystem`; both resolve the same host parser.

import std/options
import pkg/vancode/interpreter/[ast, codegen, chunk, sym, value]

# `parseScript` lives one level up in dfkup's `lang/parser`.
import ../parser

proc compileCode*(script: Script, module: Module, code: string) =
  ## Parse and compile inline dfkup source into the given script and module.
  var astProgram: Ast
  try:
    parseScript(astProgram, code)
  except DfkupParserError:
    return
  var gen = initCodeGen(script, module, script.mainChunk)
  gen.genScript(astProgram, none(string), emitHalt = false)
