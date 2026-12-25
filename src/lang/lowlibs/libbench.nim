# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## Timing utilities for running benchmarks from scripts.
##
## Two clocks are exposed, matching their use in performance work:
## - `monoNanos` reads a monotonic nanosecond clock (`std/monotimes`).
##   It never jumps with wall-clock adjustments, so it is the right
##   clock for measuring elapsed time.
## - `cpuTime` reads process CPU seconds (`std/times`). It only
##   advances while this process runs, so it excludes time the OS
##   scheduled away (useful next to wall time to spot contention).
import std/[monotimes, times]
import ../transformers
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc initBench*(script: Script, module: Module, p: VmProcess) =
  discard p


  add("monoNanos", @[], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(getMonoTime().ticks))

  add("cpuTime", @[], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(cpuTime()))

  add("elapsedMillis", @[
      paramDef("startNs", ttyInt), paramDef("endNs", ttyInt)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(
        (intVal64(args[1]) - intVal64(args[0])).float64 / 1_000_000.0))

  add("elapsedSeconds", @[
      paramDef("startNs", ttyInt), paramDef("endNs", ttyInt)], ttyFloat,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newFloat(
        (intVal64(args[1]) - intVal64(args[0])).float64 / 1_000_000_000.0))
