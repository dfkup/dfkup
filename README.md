<p align="center">
  <img src="https://raw.githubusercontent.com/dfkup/dfkup/main/.github/dfkup_logo.svg" alt=“dfkup logo" width="140px"><br>
  A fast scripting language<br>
  Typed &bullet; Register-based VM &bullet; JIT Compiler
</p>

<p align="center">
  <code>nimble install dfkup</code> / <code>clue install dfkup --build</code>
</p>

<p align="center">
  <a href="https://marketplace.visualstudio.com/items?itemName=openpeeps.dfkup-vscode">VSCode Extension</a> | <a href="https://dfkup.github.io/dfkup/">API reference</a><br>
  <img src="https://github.com/dfkup/dfkup/workflows/test/badge.svg" alt="Github Actions">  <img src="https://github.com/dfkup/dfkup/workflows/docs/badge.svg" alt="Github Actions">
</p>

## What is this?
This is DFkup, /diː ɛf kʌp/ (or simply: "dee-ef-cup") &bullet; A functional, indent-based, scripting language, designed to be enjoyable, easy to learn and work with so you **don't f*ck up!**

## Key Features
- Statically typed: type mismatches, unknown fields and bad calls are caught before your script runs
- Compiled to bytecode and executed on a register-based Virtual Machine
- JIT compilation that is always on — scripts start in milliseconds and hot loops get faster as they run
- Pratt parser for expressive and flexible syntax
- **Compilation policy** settings to restrict features: deny std modules, `for` loops, conditionals, or any other language construct
- Control flow: `if`/`elif`/`else`, `for` loops, `while` loops, `break` / `continue`
- Stackful coroutines with `async func`, `yield`, `await`, `dispatch` and `then`, so generators and cooperative multitasking just work
- Variable declarations: `var` (mutable), `let` (immutable), `const` (compile-time)
- Function definitions with named parameters, `return` types, and **generics** (`[T]`, `[T: string]`, `[T: array[string]]`, `[T: string, X: int]`) — constraints are checked at the call site
- First-class function calls with positional and named arguments, plus UFCS (`recv.method(args)`) when it reads better
- Data literals: integers, floats, strings (single/double/triple-quoted, backtick)
- String interpolation with $var syntax, and string concatenation with `&`
- Arrays (nested ones too, like `array[array[int]]`) and JSON-like object literals, plus named object types and `enum`s
- Built-in JSON support: parse, dump, pretty-print, field access
- A standard library of 39 `std/*` modules compiled into the single `dfkup` binary and loaded lazily on first `import`
- Doc comments (`##`) and line comments (`#`)
- Built-in DFS (depth-first search) package manager (same engine used at [pkg/clue](https://github.com/openpeeps/clue))
- Powered by the register-based [VanCode backend](https://github.com/openpeeps/vancode), compiled in-process — one binary, no sidecar libraries
- Written in [Nim](https://github.com/nim-lang/nim)

### Installation
You need Nim. 

### CLI usage
```
A tiny scripting language. Enjoyable, easy to learn and work with so you don't f*ck up
  (c) OpenPeeps | MIT License
  Build Version: 0.1.0

usage: dfkup <command> [args] [options]

Scripting
  run <script>            run a .dfkup/.kup script
  <code>                  execute dfkup code inline
  <<EOF                   execute code from stdin (dfkup <<EOF, or dfkup - <<EOF)
  conf [command]          run a config.kup, optionally executing one configured command

Packages
  pkg init [name] [--yes] scaffold a new kup package (package.kup + src/<name>.kup)
  pkg install <spec>      install a package by name, git URL (--url=... pins a source URL)
  pkg remove <name> [ver] uninstall a package (one version, or all)
  pkg update [name]       update one package, or all when omitted
  pkg list                list installed packages
  pkg develop <path>      editable install from a local directory
  pkg prune               remove orphaned packages
  pkg refresh             re-download registry data

Codegen & Debugging
  ast <script>            generate AST from a DFkup script file
          --dumptree      print the AST as a tree instead of JSON

  -h, --help              show this help
  --version               show version
```

### Examples

`var` is mutable, `let` is immutable, `const` is compile-time:
```
var score = 42
score = score + 8
let name = "dfkup"
const max = 100
var total: int = 0
```

Infix expressions for arithmetic, comparison, logic and strings:
```
echo 1 + 2 * 3        # 7
echo 10 - 4           # 6
echo 42 == 42         # true
echo true and false   # false
echo "Hi, " & "you"   # Hi, you
```

Branching with `if` / `elif` / `else`:
```
var temperature = 75
if temperature > 80:
  echo "hot"
elif temperature > 60:
  echo "nice"
else:
  echo "cool"
```

`for` loops over ranges and iterators:
```
for i in 1..5:
  echo i
```

`while` loops with a mutable counter:
```
var i = 1
while i <= 5:
  echo i
  i = i + 1
```

Functions with typed parameters and a return type (`result` carries it):
```
fn add(a, b: int): int =
  result = a + b

echo add(10, 20)      # 30
```

Generic functions take type parameters in brackets, with an optional
constraint after a colon. Constraints are checked at the call site:
```
func hello[T: string](name: T): T =
  return name

func first[T: array[string]](xs: T): string =
  return xs[0]

func pair[T: string, X: int](a: T, b: X): X =
  return b

echo hello("world")     # world
echo first(["a", "b"])  # a
echo pair("hi", 42)     # 42
```

### Build Standard Library
The full standard library (`json`, `yaml`, `qr`, `http`, ... — 38 modules
under `std/*`) is compiled into the `dfkup` binary as Nim sources
(`src/lang/lowlibs/lib*.nim`, wired by `src/lang/stdlib_all.nim`). The
modules are registered lazily: a module's procs are installed into the
script only on the first `import "std/<name>"`, so scripts that import
nothing pay no per-module init work. There are no shard dylibs to build
or ship.

`~/.dfkup/libraries` (`DFKUP_HOME`-aware) stays reserved for user-built
native libraries.

### Install from a release
Each release archive holds a single self-contained `dfkup` binary; there
is no `libraries/` directory to move:
```sh
tar xzf dfkup_macos-arm64.tar.gz
```

### Testing
`dfkup test` discovers and runs `tests/**/*.test.kup` (each file runs
with a fresh interpreter, so state never leaks between files);
`dfkup test <file>` runs one test file. Files use `std/test`:

```
import "std/test"

fn checkGreet() =
  assert greet("kup") == "Hello, kup"
  isEqual(greet("kup"), "Hello, kup")

test("greet says hello", checkGreet)
```

Each `test` runs its body immediately and prints `[ok] <name>` or
`[failed] <name>` with the message. Assertion helpers: `assert` (system,
truthiness), plus `isEqual`, `isNotEqual`, `isLessThan`,
`isGreaterThan`, `isLessOrEqual`, `isGreaterOrEqual`, `isTrue`,
`isFalse`, `isNil`. At the end of each file the driver prints
`pass N/M tests` (and exits 1 on failure). `dfkup pkg init` scaffolds a
`tests/<name>.test.kup` starter.

### Packages
Powered by [datpkgr](https://github.com/openpeeps/datpkgr). Scaffold one with
`dfkup pkg init [name]` (add `--yes` to skip the prompts) — it writes
`package.kup` plus a `src/<name>.kup` starter that `import "pkg/<name>"`
loads. The first `pkg`
command creates the `~/.dfkup` home (`DFKUP_HOME` overrides it):

```
~/.dfkup/
  dfkup.db, versions.db   package-manager databases
  packages/<name>/<ver>/  installed kup packages
  develop/<name>          editable installs (symlinks)
  libraries/              shared libraries (reserved for user-built native libs)
```

A kup package is a source tree declared by `package.kup`:
```
package({
  name: "myutils",
  version: "0.1.0",
  description: "handy string helpers",
  license: "MIT",
  main: "src/myutils.kup",
  dependencies: {
    otherlib: ">= 0.2.0"
  }
})
```
Only `name` is required; `main` defaults to `src/<name>.kup`. Install by
registry name, git URL or editable directory (`dfkup pkg install <name>`,
`dfkup pkg install <url>`, `dfkup pkg develop <path>`). The registry lives
at [github.com/dfkup/pkgs](https://github.com/dfkup/pkgs) and seeds into
`~/.dfkup` on first use; `dfkup pkg refresh` re-downloads it when version
discovery goes stale. Scripts consume packages with the `pkg/` prefix, which
resolves to the installed entry point (develop checkouts win):
```
import "pkg/myutils"

echo shout("hello")
```
Exported functions carry the `*` marker (`func shout*(s: string): string`).

### Benchmarks
Multi-language benchmark results live in [benchmarks/README.md](./benchmarks/README.md).


## Roadmap
- [x] Lexer (`tests/test_lexer.nim`)
- [x] Parser with AST output (`dfkup ast`, `tests/test_parser.nim`)
- [x] VanCode wiring — bytecode compiler, register VM and JIT, always on (`tests/test_vm.nim`)
- [x] Standard library — 39 `std/*` modules compiled into the binary, initialized lazily on first import
- [x] Package manager (`pkg/` imports, `dfkup pkg` on datpkgr)
- [x] Test runner (`dfkup test` over `tests/**/*.test.kup`, `std/test` assertions)
- [x] Config files (`config.kup` via `dfkup conf`)
- [x] Node.js native addon via denim (`dfkup` on npm, lives in the [dfkup-js](https://github.com/dfkup/dfkup-js) repo)
- [ ] Add more tests
- [ ] Add more benchmarks (including languages)
- [ ] Publish a [Booyaka](https://github.com/openpeeps/booyaka) Documentation

### ❤ Contributions & Support
- 🐛 Found a bug? [Create a new Issue](https://github.com/dfkup/dfkup/issues)
- 👋 Wanna help? [Fork it!](https://github.com/dfkup/dfkup/fork)

### 🎩 License
MIT license. [Made by Humans from OpenPeeps](https://github.com/openpeeps).<br>
Copyright OpenPeeps & Contributors &mdash; All rights reserved.
