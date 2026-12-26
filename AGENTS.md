# AGENTS.md — dfkup Agent Guide

This file orients coding agents working in this repo. Read it before writing or editing `.dfkup` / `.kup` scripts.

## What is dfkup?

dfkup (/diː ɛf kʌp/, "dee-ef-cup") is a fast, functional, indent-based scripting language with Nim-inspired syntax. It compiles to bytecode and runs on a register-based VM (the vanjit backend, compiled in-process) with a JIT compiler that is always on (there is no `--nojit` switch) for expressive scripting without giving up speed.

What it can do:

- Scripting with typed variables (`var` mutable, `let` immutable, `const` compile-time), functions with return types and generics, first-class calls with positional and named arguments
- Control flow: `if` / `elif` / `else`, `while`, `for` over ranges and iterators, `break` / `continue`, stackful coroutines via `async func` / `yield` / `await` / `dispatch` / `then`
- Data: ints, floats, strings (single/double/backtick, `$var` interpolation), arrays, JSON-like objects, enums, generics (`array[int]`, `array[array[int]]`)
- Standard library: `system` plus ~30 `std/*` modules compiled into the binary via `src/lang/lowlibs` and initialized lazily on first `import` (scripts that import nothing pay no per-module init work) — `json`, `strings`, `sequtils`, `regex`, `http`, `httpclient`, `cli`, `config`, `yaml`, `toml`, `csv`, `xml`, `html`, `css`, `markdown`, `feed`, `ical`, `browser`, `uuid`, `nanoid`, `dotenv`, `bson`, `colors`, `qr`, `strongpwd`, `twofa`, `fswatch`, `algos`, `bench`, `date`, `locale`, `vcard`, `plist`, `fuzzy`, `diff`, `path`, `url`, `ws`, `tcp`, `udp`, `db`
- System tasks: file/dir/path ops, env vars, processes, `sleep`, JSON parsing/dumping, string/regex/array helpers
- Packaging and config: `dfkup pkg init [name] [--yes]` scaffolds `package.kup` + `src/<name>.kup`; `dfkup pkg install/remove/update/list/develop/prune/refresh` manage packages consumed via `import "pkg/<name>"`; plus `config.kup` files via `dfkup conf`
- Testing: `dfkup test` runs `tests/**/*.test.kup` (fresh interpreter per file, `pass N/M files` summary); `std/test` provides `test(name, fn)`, `testReport()` and the `isEqual` / `isNotEqual` / `isLessThan` / `isGreaterThan` / `isLessOrEqual` / `isGreaterOrEqual` / `isTrue` / `isFalse` / `isNil` matchers (system `assert` keeps working, so `assert x == true` just works)
- Tooling: `dfkup run <script.dfkup>`, `dfkup <code>`, `dfkup <<EOF` / `dfkup - <<EOF` (code from stdin), `dfkup ast <script.dfkup>` (with `--dumptree`); bare `dfkup <script>` runs the file, bare `dfkup` with no args prints usage (`dfkup exec` was removed)

Run scripts from the repo with the built binary at `bin/dfkup`.

## Syntax

### Literals & Types

```
42         # integer
3.14       # float
"hello"    # string (double-quoted, supports \n \r \t \" \\ \0 escapes)
'hello'    # string (single-quoted, no escapes)
`cmd`      # backtick string (no escapes)
true       # boolean
false      # boolean
nil        # null value
```

### Variables

```
var x = 42                 # mutable variable
let name = "world"         # immutable variable
const max = 100            # compile-time constant
var x: int = 10            # typed declaration
var a, b: string           # multiple variables, same type
```

### Functions

```
fn add(a, b): int =        # named function with return type
  result = a + b

fn greet(name: string) =   # typed parameters
  echo "Hello " & name

fn(x: int): int = x * x    # anonymous function
```

Return type is optional. Use `result` as the implicit return variable, or `return expr`.

### Control Flow

```
if condition:
  doThing()

if a > b:
  echo "a > b"
elif a == b:
  echo "equal"
else:
  echo "a < b"

while x > 0:
  x = x - 1

for x in items(data):
  echo x

break
continue
yield value
```

### Operators

| Category | Operators |
|----------|-----------|
| Arithmetic | `+` `-` `*` `/` `%` `^` |
| Comparison | `==` `!=` `<` `>` `<=` `>=` |
| Logical | `and` `&&` `or` `\|\|` |
| String | `&` (concat) |
| Assignment | `=` |

### Arrays

```
[1, 2, 3]                  # array literal
let a = [1, 2, 3]          # array[string], array[int], array[float], array[bool]
data[0]                    # index access
```

### Generic types

Arrays and custom types take element types in brackets. Nesting
associates to the right: `array[array[int]]` is an array of
`array[int]`.

```
var scores: array[int] = [85, 92, 78]
var matrix: array[array[int]] = [[1, 2], [3, 4]]
var names: array[string] = ["a", "b"]

fn first(a: array[int]): int =
  return a[0]

fn doubled(): array[int] =
  return [1, 2]
```

### Generic functions

Type parameters go in brackets after the name, with an optional
constraint after a colon. Constraints are checked at the call site;
missing inference is an error.

```
func hello[T: string](name: T): T =
  return name

func first[T: array[string]](xs: T): string =
  return xs[0]

func pair[T: string, X: int](a: T, b: X): X =
  return b
```

### Objects

```
{a: 1, b: "hello"}         # object literal (JSON-like)
obj.field                  # dot access
```

Functions are values, so an object can hold them and they are called
with `opcCallI` (indirect call). A same-named global never hijacks an
object method — the field wins over UFCS:

```
fn greet(name: string): string =
  return "hi " & name

let o = {greet: greet}
echo o.greet("bob")        # hi bob

let f = o.greet            # proc value out of a field
echo f("bob")              # hi bob — call through a variable
```

Omitted optional params fill with their defaults on indirect calls
too, so `o.password()` works when `password(length: int = 12)`.

### Imports and namespaces

`import` merges a module's exported `func`/`let` into scope, so
`import "pkg/faker"` gives bare `username()`. For namespaced access,
bind the module under an alias — `alias.proc(...)` calls that
module's proc directly, without passing the alias as a receiver:

```
import "pkg/faker" as faker
echo faker.username()      # namespaced, no globals needed
let f = faker.username     # proc value, callable later
echo f()
```

A real variable shadows an alias, so `let faker = {...}` in the
imported file (faker itself exports one) keeps object-method
semantics under both plain and aliased imports.

### Enums

An enum gives a fixed set of named values a name. A field is always reached
through its enum, so two enums can share a field name without colliding.

```
type Fruits = enum
  apple = "Apple"          # explicit value
  strawberry               # a bare field stands for itself

type BadFruits = enum
  apple

echo Fruits.apple          # Apple
echo Fruits.strawberry     # strawberry
echo BadFruits.apple       # apple
echo apple                 # error: undeclared identifier 'apple'
```

`==` and `!=` compare fields of the same enum. Each enum is its own type, so
comparing across two different enums is a compile-time `type mismatch`.

```
echo Fruits.apple == Fruits.apple        # true
echo Fruits.apple != Fruits.strawberry   # true
echo Fruits.apple == BadFruits.apple     # error: type mismatch
```

Enums work as parameter and variable types:

```
func label(f: Fruits): string =
  if f == Fruits.apple: return "apple-ish"
  return "other"

var picked: Fruits = Fruits.strawberry
echo label(picked)         # other
```

`$` renders an enum as its value, which is how one reaches a function that
takes a string:

```
echo $Fruits.apple                    # Apple
echo "picked: " & $picked             # picked: strawberry
```

Several declarations may share one `type` keyword, each on its own line:

```
type
  Veg = enum
    carrot = "Carrot"
    leek
  Color = enum
    red
    green = "Green"
```

Names follow the same rule as the rest of dfkup: the first letter is
significant and the rest is case-insensitive. `Fruits.strawBERRY` resolves;
`Fruits.Apple` and `fruits.apple` do not.

### Iterators

```
iterator range*(min: int, max: int): int  # built-in range iterator

for i in range(0, 10):
  echo i

for item in items(data):   # items() for arrays, json arrays
  echo item
```

### Coroutines and Async

An `async func` is a stackful coroutine. `yield` suspends it, `resume` advances
it, and `status` reports `csCreated` / `csSuspended` / `csCompleted`.

There are three ways to drive one. Use `await` for the result, `dispatch` when
you want the coroutine itself, and `createCoro` only when you need one that has
not started yet.

```
async func counter(): int =
  yield 1
  yield 2
  return 3

# await: drive to completion, evaluate to the return value
echo await counter()      # 3

# dispatch: start it and hand back the coroutine. Arguments bind here and the
# first `yield` is spent by the dispatch, so `resume` continues from 2.
let c = dispatch(counter)
while status(c) != "csCompleted":
  echo resume(c)          # 2, then 3

# createCoro: build it unstarted, and drive it from the very first value
let d = createCoro(counter)
while status(d) != "csCompleted":
  echo resume(d)          # 1, 2, then 3
```

`await` drives a coroutine to completion and evaluates to its return value.
Every value the awaited coroutine yields is forwarded as a yield of the
awaiting coroutine, so streamed values pass straight through.

```
async func inner(): string =
  yield "Hel"
  return "lo"

async func outer(): string =
  return await inner()      # yields "Hel", evaluates to "lo"

echo await inner()          # "lo"; the "Hel" yield has no resumer at toplevel
```

Arguments belong to the call: `await f(x)` creates the coroutine and binds `x`
on its first resume, and `dispatch(f, x)` binds `x` up front. A later `resume`
on a dispatched coroutine takes no arguments.

`await` binds as tightly as a postfix operator: it takes a primary plus any
`.` / `[` chain and stops before every binary operator. So the concat applies
to the awaited result, not the other way round.

```
async func inner(): string =
  yield "Hel"
  return "lo"

fn go(): string =
  return await inner() & "!"        # (await inner()) & "!"  =>  "lo!"
  # return await inner() & "x" & "y" also works; it is left-associative
```

`then` is looser than `await`, so it attaches to the whole `await`. The operand
itself has to be a coroutine call or a coroutine value, so parens are not a way
to group a compound operand: `await (a & b)` awaits a non-coroutine.

An `async func` cannot be called directly. Naming one bare is a compile error
that names both sanctioned forms:

```
async func compute(): int =
  return 42

fn bad(): int =
  return compute()
# error: 'compute' is an async function, so it cannot be called directly:
#        use 'await compute(...)' for its result,
#        or 'dispatch(compute, ...)' for the coroutine
```

`then` chains a continuation onto the result. `await f() then p(args...)`
calls `p(awaitedResult, args...)`, and the whole expression is itself a
coroutine.

```
fn decorate(body: string): string =
  return "[" & body & "]"

async func outer(): string =
  return await plain() then decorate()
```

Coroutines nest: a coroutine may resume another coroutine, and the outer one is
correctly restored when the inner one finishes.

### Comments

```
// line comment
/* block comment */
```

### Built-in Functions: System

| Function | Signature | Description |
|----------|-----------|-------------|
| `echo` | `echo(x: string/int/float/bool/json/nil)` | Print value |
| `len` | `len(data: string/json/array): int` | Length |
| `high` | `high(data: json/array): int` | Last index |
| `inc` | `inc(x: int): int` | Increment |
| `fileExists` | `fileExists(path: string): bool` | Check file |
| `dirExists` | `dirExists(path: string): bool` | Check dir |
| `readFile` | `readFile(path: string): string` | Read file |
| `writeFile` | `writeFile(path, content: string)` | Write file |
| `copyFile` | `copyFile(src, dest: string)` | Copy file |
| `moveFile` | `moveFile(src, dest: string)` | Move file |
| `removeFile` | `removeFile(path: string)` | Delete file |
| `createDir` | `createDir(path: string)` | Create dir |
| `removeDir` | `removeDir(path: string)` | Remove dir |
| `listDir` | `listDir(path: string): json` | List dir |
| `getCurrentDir` | `getCurrentDir(): string` | CWD |
| `setCurrentDir` | `setCurrentDir(path: string)` | Change dir |
| `joinPath` | `joinPath(a, b: string): string` | Join paths |
| `parentDir` | `parentDir(path: string): string` | Parent dir |
| `expandFilename` | `expandFilename(path: string): string` | Expand path |
| `absolutePath` | `absolutePath(path: string): string` | Absolute path |
| `getEnv` | `getEnv(key: string): string` | Env var |
| `existsEnv` | `existsEnv(key: string): bool` | Check env var |
| `getAppDir` | `getAppDir(): string` | App directory |
| `getAppFilename` | `getAppFilename(): string` | App path |
| `sleep` | `sleep(ms: int)` | Sleep ms |
| `getCurrentProcessId` | `getCurrentProcessId(): int` | PID |
| `getFileSize` | `getFileSize(path: string): int` | File size |

### Built-in Functions: Coroutines

| Function | Signature | Description |
|----------|-----------|-------------|
| `createCoro` | `createCoro(f): coroutine` | Wrap an `async func` without starting it |
| `dispatch` | `dispatch(f, args...): coroutine` | Start it and return the coroutine |
| `resume` | `resume(c: coroutine, args?): any` | Advance, yields or returns |
| `status` | `status(c: coroutine): string` | `csCreated`/`csSuspended`/`csCompleted` |

### Keywords: async

| Keyword | Usage | Description |
|---------|-------|-------------|
| `async func` | `async func f(): T =` | Declare a coroutine |
| `yield` | `yield v` | Suspend with a value |
| `await` | `await f(args)` / `await coroValue` | Drive to completion |
| `then` | `await f() then p(args)` | Sequential continuation |

### Standard library

`system` is available automatically. Every other module loads on first
import — scripts that import nothing pay nothing:

```
import "std/json"
import "std/strings"
```

Available modules: `json`, `yaml`, `strings`, `sequtils`, `http`,
`cli`, `config`, `regex`, `browser`, `toml`, `uuid`, `dotenv`, `csv`,
`bson`, `colors`, `qr`, `nanoid`, `llm`, `httpclient`, `xml`, `feed`,
`ical`, `css`, `svg`, `markdown`, `strongpwd`, `twofa`, `fswatch`,
`algos`, `bench`, `date`, `locale`, `vcard`, `plist`, `fuzzy`, `diff`,
`html`, `path`, `url`, `ws`, `tcp`, `udp`, `db`. All of them are compiled into the binary
(`src/lang/lowlibs`, wired by `src/lang/stdlib_all.nim`) and initialize
lazily on the first `import`.

### Built-in Functions: JSON

`import "std/json"` first.

| Function | Signature | Description |
|----------|-----------|-------------|
| `parseJson` | `parseJson(s: string): json` | Parse JSON string |
| `dumpJson` | `dumpJson(v: json): string` | Serialize to JSON |
| `toJson` | `toJson(v: any): json` | Convert value to JSON |
| `pretty` | `pretty(v: json): string` | Pretty-print JSON |
| `keys` | `keys(obj: json): json` | Object keys array |
| `values` | `values(obj: json): json` | Object values array |
| `join` | `join(arr: json, sep: string): string` | Join array |
| `get` | `get(obj, key: string, default: json/string): json` | Safe access |

### Built-in Functions: Strings

`import "std/strings"` first.

| Function | Signature | Description |
|----------|-----------|-------------|
| `contains` | `contains(s, sub: string): bool` | Substring check |
| `startsWith` | `startsWith(s, prefix: string): bool` | Prefix check |
| `endsWith` | `endsWith(s, suffix: string): bool` | Suffix check |
| `find` | `find(s, sub: string, start: int = 0): int` | Substring index, -1 when absent |
| `count` | `count(s, sub: string): int` | Occurrence count |
| `toLower` | `toLower(s: string): string` | Lowercase |
| `toUpper` | `toUpper(s: string): string` | Uppercase |
| `capitalize` | `capitalize(s: string): string` | Capitalize first letter |
| `strip` | `strip(s: string): string` | Trim whitespace |
| `isEmptyOrWhitespace` | `isEmptyOrWhitespace(s: string): bool` | Blank check |
| `repeat` | `repeat(s: string, n: int): string` | Repeat n times |
| `replace` | `replace(s, from, to: string): string` | Replace all |
| `split` | `split(s, sep: string): json` | Split into JSON array |
| `join` | `join(parts: json, sep: string): string` | Join JSON array |
| `parseInt` | `parseInt(s: string): int` | Parse integer |
| `parseFloat` | `parseFloat(s: string): float` | Parse float |
| `parseBool` | `parseBool(s: string): bool` | Parse boolean |

### Built-in Functions: Sequtils

`import "std/sequtils"` first. These operate on `array` values.

| Function | Signature | Description |
|----------|-----------|-------------|
| `isEmpty` | `isEmpty(data: array): bool` | Empty check |
| `contains` | `contains(data: array, val: int): bool` | Membership |
| `count` | `count(data: array, val: int): int` | Occurrence count |
| `indexOf` | `indexOf(data: array, val: int): int` | First index, -1 when absent |
| `first` | `first(data: array): int` | First element |
| `last` | `last(data: array): int` | Last element |
| `min` | `min(data: array): int` | Smallest element |
| `max` | `max(data: array): int` | Largest element |
| `distinct` | `distinct(data: array): array` | Deduplicate |
| `concat` | `concat(a, b: array): array` | Concatenate |
| `reverse` | `reverse(data: array): array` | Reversed copy |
| `flatten` | `flatten(data: array): array` | Flatten one level |
| `sort` | `sort(data: array): array` | Sorted copy |
| `add` | `add(s: array, item: any)` | Append in place |

### Built-in Functions: Regex

`import "std/regex"` first. `match` needs a full match, `find`
locates the first occurrence, `findAll` returns every occurrence as a
JSON array. Each result is
`{matched: bool, start: int, stop: int, groups: json, groupCount: int}`.

| Function | Signature | Description |
|----------|-----------|-------------|
| `match` | `match(input, pattern: string): json` | Full-match test |
| `find` | `find(input, pattern: string): json` | First occurrence |
| `findAll` | `findAll(input, pattern: string): json` | Every occurrence |

### Built-in Functions: URL and Path

`import "std/url"` first for URLs. `parseUrl` returns a plain
object `{scheme, kind, user, password, host, port, path, query,
fragment, segments, raw}`; `port` is 0 when absent, `query` values
are percent-decoded (`+` counts as a space), and repeated query
keys keep the last value. `buildUrl` takes the same object shape
(an object literal works) and re-encodes the query. `joinUrl`
resolves a reference against a base per RFC 3986. The `ws://` and
`wss://` schemes are accepted and round-trip through `buildUrl`.

| Function | Signature | Description |
|----------|-----------|-------------|
| `parseUrl` | `parseUrl(s: string): object` | Parse a URL into an object |
| `buildUrl` | `buildUrl(u: object): string` | Serialize a URL object |
| `isUrl` | `isUrl(s: string): bool` | URL (vs local path) check |
| `defaultPort` | `defaultPort(scheme: string): int` | Well-known port, 0 if none |
| `joinUrl` | `joinUrl(base, rel: string): string` | Resolve `rel` against `base` |
| `queryParse` | `queryParse(s: string): object` | Query string to object |
| `queryBuild` | `queryBuild(obj: object): string` | Object to query string |
| `percentEncode` | `percentEncode(s: string): string` | Percent-encode unreserved set |
| `percentDecode` | `percentDecode(s: string): string` | Decode `%XX` escapes |

`import "std/path"` first for paths. `parsePath` plus the
`pathXxx(p)` accessors parse local paths and URLs uniformly
(compatibility API). The string helpers are pure string ops with
no filesystem access (`system` owns I/O-flavored path functions
like `joinPath` and `absolutePath`).

| Function | Signature | Description |
|----------|-----------|-------------|
| `parsePath` | `parsePath(s: string): pointer` | Parse a local path or URL |
| `pathKind` | `pathKind(p: pointer): string` | `pkLocal`/`pkWeb`/etc. |
| `pathScheme` | `pathScheme(p: pointer): string` | URL scheme, "" for local |
| `pathHost` | `pathHost(p: pointer): string` | URL host, "" for local |
| `pathPort` | `pathPort(p: pointer): int` | URL port, 0 if absent |
| `pathQuery` | `pathQuery(p: pointer): string` | Raw query string |
| `pathFragment` | `pathFragment(p: pointer): string` | URL fragment |
| `pathExt` | `pathExt(p: pointer): string` | Extension of last segment |
| `pathSegments` | `pathSegments(p: pointer): string` | Segments joined with `/` |
| `pathParts` | `pathParts(p: pointer): array` | Segments as an array |
| `pathRaw` | `pathRaw(p: pointer): string` | Original input string |
| `pathToString` | `pathToString(p: pointer): string` | Serialize back to a string |
| `pathIsAbsolute` | `pathIsAbsolute(p: pointer): bool` | Local-path absolute check |
| `splitPath` | `splitPath(s: string): array` | Segments of a path string |
| `normalizePath` | `normalizePath(p: string): string` | Clean `.`/`..`/separators |
| `relativePath` | `relativePath(fromDir, toPath: string): string` | Path relative to a directory |
| `pathName` | `pathName(p: string): string` | Final segment |
| `pathDir` | `pathDir(p: string): string` | Everything before final segment |
| `pathExtOf` | `pathExtOf(p: string): string` | Extension without the dot |
| `isAbsolutePath` | `isAbsolutePath(p: string): bool` | Leading `/` or drive letter |

### Built-in Functions: WebSocket

`import "std/ws"` first. Callback driven over powpow. Setters take
script functions; the blocking calls (`wsServe`, `wsClientRun`)
drive the event loop on the calling thread and re-enter script
callbacks. A callback that raises stops the loop and the error is
re-raised from the blocking call. Callback signatures:
`onOpen(fn(conn))`, `onMessage(fn(conn, kind, data))` with kind one
of `"text"`, `"binary"`, `"ping"`, `"pong"`, `"close"`,
`onClose(fn(conn, code, reason))`, `onError(fn(conn, err))`.
`conn` is an opaque pointer value passed to the `wsSend*` family.
`wsStop` is safe to call from a callback (deferred internally).

| Function | Signature | Description |
|----------|-----------|-------------|
| `newWsServer` | `newWsServer(): pointer` | Standalone WS server |
| `wsOnOpen` | `wsOnOpen(srv, fn)` | Server connect callback |
| `wsOnMessage` | `wsOnMessage(srv, fn)` | Server message callback |
| `wsOnClose` | `wsOnClose(srv, fn)` | Server close callback |
| `wsOnError` | `wsOnError(srv, fn)` | Server error callback |
| `wsListen` | `wsListen(srv, address, port)` / `wsListen(srv, port)` | Bind (port form: 0.0.0.0) |
| `wsServe` | `wsServe(srv)` | Block serving until `wsStop` |
| `wsStop` | `wsStop(srv)` | Stop serving (deferred, callback-safe) |
| `newWsClient` | `newWsClient(): pointer` | WS client, default retry policy |
| `newWsClient` | `newWsClient(maxRetries, backoffStartMs, backoffMaxMs)` | WS client with retry policy |
| `wsClientOnOpen` | `wsClientOnOpen(cli, fn)` | Client open callback |
| `wsClientOnMessage` | `wsClientOnMessage(cli, fn)` | Client message callback |
| `wsClientOnClose` | `wsClientOnClose(cli, fn)` | Client close callback |
| `wsClientOnError` | `wsClientOnError(cli, fn)` | Client error callback |
| `wsClientConnect` | `wsClientConnect(cli, url): bool` | Arm a ws:// or wss:// connect |
| `wsClientRun` | `wsClientRun(cli)` | Block until close or retries exhausted |
| `wsClientClose` | `wsClientClose(cli)` | Deliberate shutdown |
| `wsClientIsConnected` | `wsClientIsConnected(cli): bool` | Handshake done and open |
| `wsClientSend` | `wsClientSend(cli, text)` | Text frame on current session |
| `wsSend` | `wsSend(conn, text)` | Text frame (server or client conn) |
| `wsSendBinary` | `wsSendBinary(conn, data)` | Binary frame |
| `wsPing` | `wsPing(conn)` / `wsPing(conn, data)` | Ping frame |
| `wsPong` | `wsPong(conn)` / `wsPong(conn, data)` | Pong frame |
| `wsClose` | `wsClose(conn)` / `wsClose(conn, code)` / `wsClose(conn, code, reason)` | Close frame |
| `wsIsOpen` | `wsIsOpen(conn): bool` | Connection established |

### Built-in Functions: TCP

`import "std/tcp"` first. Callback driven over powpow, same
pattern as `std/ws`: `tcpServe`/`tcpClientRun` block on the
calling thread; a raising callback stops the loop and the error is
re-raised from the blocking call. `tcpStop` is deferred and safe
to call from callbacks. Callback signatures:
`onAccept(fn(conn))`, `onConnect(fn(conn))`,
`onData(fn(conn, data))`, `onClose(fn(conn))`,
`onError(fn(err))` (client only). Data arrives as strings in the
chunks powpow delivers them; there is no message framing.

| Function | Signature | Description |
|----------|-----------|-------------|
| `newTcpServer` | `newTcpServer(): pointer` | TCP server with its own loop |
| `tcpOnAccept` | `tcpOnAccept(srv, fn)` | New-connection callback |
| `tcpOnData` | `tcpOnData(srv, fn)` | Incoming-data callback |
| `tcpOnClose` | `tcpOnClose(srv, fn)` | Connection-close callback |
| `tcpListen` | `tcpListen(srv, address, port)` / `tcpListen(srv, port)` | Bind (port form: 0.0.0.0) |
| `tcpServe` | `tcpServe(srv)` | Block serving until `tcpStop` |
| `tcpStop` | `tcpStop(srv)` | Stop serving (deferred, callback-safe) |
| `newTcpClient` | `newTcpClient(): pointer` | TCP client with its own loop |
| `tcpClientOnConnect` | `tcpClientOnConnect(cli, fn)` | Connected callback |
| `tcpClientOnData` | `tcpClientOnData(cli, fn)` | Incoming-data callback |
| `tcpClientOnClose` | `tcpClientOnClose(cli, fn)` | Close callback |
| `tcpClientOnError` | `tcpClientOnError(cli, fn)` | Error callback `fn(err)` |
| `tcpClientConnect` | `tcpClientConnect(cli, address, port): bool` | Start connecting |
| `tcpClientRun` | `tcpClientRun(cli)` | Block until `tcpClientClose` |
| `tcpClientClose` | `tcpClientClose(cli)` | Close connection and stop loop |
| `tcpClientIsConnected` | `tcpClientIsConnected(cli): bool` | Connection established |
| `tcpClientSend` | `tcpClientSend(cli, data): int` | Bytes queued, 0 if not connected |
| `tcpSend` | `tcpSend(conn, data): int` | Queue bytes on a connection |
| `tcpClose` | `tcpClose(conn)` | Close a connection |
| `tcpIsOpen` | `tcpIsOpen(conn): bool` | Connection established |
| `tcpPeer` | `tcpPeer(conn): string` | Peer IP (meaningful server-side) |
| `tcpSetNoDelay` | `tcpSetNoDelay(conn, on)` | TCP_NODELAY toggle |

### Built-in Functions: UDP

`import "std/udp"` first. Callback driven over powpow, same
pattern as `std/ws`/`std/tcp`: `udpRun` blocks on the calling
thread; a raising callback stops the loop and the error is
re-raised from `udpRun`. `udpStop` is deferred and safe to call
from callbacks. Callback signature: `onData(fn(sender, data))`
with `sender` as `"ip:port"` (IPv6 bracketed). Datagram boundaries
are preserved (each callback is one datagram).

| Function | Signature | Description |
|----------|-----------|-------------|
| `udpBind` | `udpBind(address, port)` / `udpBind(port: int)` | Bound socket (port form: 0.0.0.0) |
| `udpConnect` | `udpConnect(address, port)` | Connected socket (fixed peer) |
| `udpOnData` | `udpOnData(sock, fn)` | Datagram callback |
| `udpSendTo` | `udpSendTo(sock, data, address, port): int` | Send a datagram to a peer |
| `udpSend` | `udpSend(sock, data): int` | Send on a connected socket |
| `udpRun` | `udpRun(sock)` | Block driving the socket loop |
| `udpStop` | `udpStop(sock)` | Stop loop (deferred, callback-safe) |
| `udpClose` | `udpClose(sock)` | Close immediately |

### Built-in Functions: Database

`import "std/db"` first. Async ORM over sqlite and postgres
(mirroring carne's std/db). `connect`/`connectSync` take a spec:
`"sqlite:<path>"`, `"sqlite::memory:"`, `"postgres://..."`, or an
object `{dialect: "sqlite", path}` / `{dialect: "postgres", host?,
port?, user?, password?, database, connectTimeout?}`. Postgres
loads libpq lazily on first use (sqlite-only installs never touch
it). Statements are validated against the dialect grammar before
executing and values always bind as parameters (`?` on sqlite,
`$1..$n` on postgres), never interpolated. Query/exec results are
`{rows, rowCount, changes, lastInsertRowId?}` with rows as objects;
BLOB cells are byte strings. Caveats: mixed-type array literals do
not type-check in dfkup, so build heterogeneous param lists with
pushes (`var ps = []; ps.add("ana"); ps.add(30)`); the `in`
operator key is a keyword, use a raw where fragment for IN lists.

| Function | Signature | Description |
|----------|-----------|-------------|
| `connect` | `connect(spec)` | Async connect, returns a Database handle |
| `connectSync` | `connectSync(spec)` | Blocking connect |
| `table` | `s.table(name)` | Query builder over a table |
| `query` / `exec` | `s.query(text, params?)` | Raw parameterized SQL (async) |
| `querySync` / `execSync` | `s.querySync(text, params?)` | Blocking twins |
| `close` | `await s.close()` | Close (idempotent; rolls back any open tx) |
| `transaction` | `await s.transaction(fn)` | `fn(tx)` async callback; COMMIT on success, ROLLBACK on throw, savepoints when nested; yields inside `fn` forward through `await` |
| `transactionSync` | `s.transactionSync(fn)` | Blocking twin for plain `fn(tx)` |
| `migrate` / `migrateSync` | `s.migrate([{version, up}])` | Apply pending migrations in order, return applied versions |
| `defineModel` | `s.defineModel(name, {table?, columns})` | Model with `createTable/create/find/where/all/first/get`, instances with `save()/remove()` and relation getters from `hasMany`/`belongsTo` |

Builder (`s.table("users")`): `where(cond, params?)` (object of
equality/operator values `{gte: 18}`, `{ne: nil}` for IS NOT NULL,
or a raw fragment + params), `select(cols)`, `orderBy(col, dir?)`,
`limit(n)`, `offset(n)`, `join(kind, table, on)`,
`insert(row|rows)`, `update(patch)`, `delete()` (refuses without
WHERE), `toSQL(dialect?)`. Terminals (async + Sync twins):
`all()` rows, `first()` row or nil, `run()` write result.

### CLI Usage

```
dfkup run <script.dfkup>           # Run a script (JIT always on)
dfkup ast <script.dfkup>           # Print AST
dfkup ast --dumptree <script.dfkup> # Print AST tree
```

The JIT is always on; the old `--nojit` flag was dropped with the old backend. On wasm32 the backend declines the JIT, so the browser playground runs the interpreter only.

### Examples

```
# Fibonacci
fn fib(n: int): int =
  if n < 2:
    result = n
  else:
    result = fib(n - 1) + fib(n - 2)

echo fib(30)

# Nested loops
fn nested(n: int): int =
  var total = 0
  var i = 0
  while i < n:
    var j = 0
    while j < n:
      total = total + 1
      j = j + 1
    i = i + 1
  result = total

echo nested(60)

# String concat
fn concat(n: int): string =
  var s = ""
  var i = 0
  while i < n:
    s = s & "x"
    i = i + 1
  result = s

echo len(concat(10000))

# JSON
import "std/json"

let d = parseJson("""{"a": 1, "b": "hello"}""")
echo dumpJson(d)
echo get(d, "missing", "N/A")
for k in items(keys(d)):
  echo k

# Strings, arrays, regex
import "std/strings"
import "std/sequtils"
import "std/regex"

echo toUpper("hello")
echo join(split("a,b,c", ","), " | ")

var scores = [85, 92, 78]
echo sort(scores)
echo contains(scores, 92)

let m = find("hello42world", "([a-z]+)(\\d+)")
echo m["groups"]

# File operations
if fileExists("data.txt"):
  let content = readFile("data.txt")
  echo content
```

## Benchmarks

dfkup is JIT-compiled by default, so scripts start in milliseconds and stay fast on recursion, tight loops, string building, and calls. Numbers below are `hyperfine --warmup 2 --min-runs 3` means against `bin/dfkup` on a single machine — treat them as relative, not absolute. Full multi-language comparisons live in [benchmarks/README.md](./benchmarks/README.md); re-run with `cd tests/bench && ./runall.sh`.

### dfkup Benchmark Results

| Benchmark | dfkup |
|-----------|-------|
| fib_recursive | Time (mean ± σ): 251.8 ms ± 0.8 ms |
| nested_loops | Time (mean ± σ): 24.5 ms ± 0.5 ms |
| prime_sieve | Time (mean ± σ): 11.5 ms ± 0.3 ms |
| string_concat | Time (mean ± σ): 42.6 ms ± 2.3 ms |
| tail_recursive | Time (mean ± σ): 88.3 ms ± 5.4 ms |
| range_sum | Time (mean ± σ): 74.5 ms ± 0.5 ms |
| collatz | Time (mean ± σ): 11.5 ms ± 0.3 ms |
| array_sum | Time (mean ± σ): 915.3 ms ± 3.8 ms |
| bubble_sort | Time (mean ± σ): 2.156 s ± 0.023 s |
| object_access | Time (mean ± σ): 55.8 ms ± 1.0 ms |
| float_math | Time (mean ± σ): 28.0 ms ± 1.1 ms |
| call_overhead | Time (mean ± σ): 19.4 ms ± 1.0 ms |
| fizzbuzz_count | Time (mean ± σ): 11.6 ms ± 0.4 ms |

Takeaways for agents (vanjit backend, Dec 2026): short scripts pay ~10 ms process startup; tight loops and string building (`string_concat` uses backend rope strings) complete in tens of milliseconds. Recursion-heavy and array workloads (`fib_recursive`, `array_sum`, `bubble_sort`) are interpreter/JIT-tier bound and take hundreds of milliseconds to seconds, but dfkup is still suitable for file transforms, JSON wrangling, codegen, and benchmark-style scripting directly in this repo.
