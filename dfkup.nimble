# Package

import std/[os, strutils]

version       = "0.1.1"
author        = "OpenPeeps"
description   = "A tiny scripting language. Enjoyable, easy to learn and work with so you don't f*ck up"
license       = "MIT"
srcDir        = "src"
bin           = @["dfkup"]
binDir        = "bin"


# Dependencies

requires "nim >= 2.2.0"
requires "vancode >= 0.5.2"
requires "datpkgr >= 0.1.9"
requires "semver >= 1.2.3"
requires "dynasm >= 0.1.0"
requires "openparser >= 0.3.10"
requires "voodoo >= 0.2.3"
# Vendored stdkups stdlib wrappers under src/lang/lowlibs need these:
requires "marvdown >= 0.2.4"
requires "supranim"
requires "blackpaper >= 0.2.0"
requires "nimcypher >= 0.2.5"
requires "twofa >= 0.1.0"
requires "powpow >= 0.2.2"
requires "db_connector >= 0.1.0"
requires "chopchop >= 0.1.0"
requires "chachachat >= 0.1.0"
requires "bigints >= 1.0.0"
# The full stdlib (vendored `src/lang/lowlibs/lib*` modules) is compiled
# into the dfkup binary via `src/lang/stdlib_all.nim` and registered lazily
# on first `import "std/<name>"` (see `src/lang/stdlib_loader.nim`).
# `~/.dfkup/libraries` stays reserved for user-built native libraries.
# See "Build Standard Library" in the README.

# Pinned: flysystem 0.2.1 rewired the local driver onto POSIX-only
# securejoin with no Windows fallback (undeclared `sandboxPassthrough`
# on windows). 0.2.0 was the last version that compiled there, but it is
# gone from the registry (only 0.2.2 is published now), so the floor
# moves to 0.2.2 — re-pin if the Windows fallback regresses again.
requires "flysystem >= 0.2.2"

task wasm, "build dfkup for browsers (wasm32-standalone, no backend needed)":
  exec "clue build -d:release -d:wasm -o:build/dfkup.wasm src/lang/wasm.nim && cp build/dfkup.wasm examples/wasm/dfkup.wasm && cp bindings/wasm/dfkup.wasm.js examples/wasm/dfkup.wasm.js"
