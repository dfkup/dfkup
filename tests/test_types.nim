import std/[unittest, options, strutils, tables]
{.push warning[UnusedImport]: off.}
import ../src/lang/transformers
{.pop.}
import pkg/vancode/abi/[instr, value]
{.push warning[UnusedImport]: off.}
import pkg/vancode/backend/embed
{.pop.}
import pkg/vancode/frontend/[ast, codegen, symbols]
import pkg/vancode/ffi/loader
import ../src/lang/[parser, stdlib_loader, valuebridge, vmprocess]
import ../src/lang/lowlibs/libsystem

var lastProcess: VmProcess

proc exec(code: string): Value =
  ## Run `code` in a fresh session. The session is intentionally not
  ## closed: returned cell values must stay valid for assertions.
  dfGenericProcs.clear()
  var program: Ast
  parseScript(program, code)
  let script = newScript()
  let module = newModule("test", some"test.dfkup")
  lastProcess = newVmProcess(script)
  let systemModule = newModule("system", some"system.dfkup")
  initSystem(script, systemModule, lastProcess)
  module.importModule(systemModule, "system")
  script.stdlibLoader = loadStdlibFactory(lastProcess)
  let loaded = lastProcess.session.compileAndLoadModule(module, program)
  lastProcess.applyHostVars()
  let (res, status) = lastProcess.executeAllInits(loaded)
  if status == runUncaughtThrow:
    raise newException(ValueError,
      displayValue(lastProcess.session.rt, res))
  if status != runDone and status != runReturn:
    raise newException(ValueError,
      "execution failed (status " & $status & ")")
  result = res
  if program.nodes.len > 0 and
      program.nodes[^1].kind notin {nkEmpty, nkNil, nkBool, nkInt, nkFloat,
        nkString, nkIdent, nkPrefix, nkInfix, nkDot, nkBracket, nkCall,
        nkArray, nkObjectStorage, nkIf, nkAwait, nkYield, nkThen}:
    result = emptyValue()

proc run(code: string): string =
  ## The script's final value, rendered as a string.
  let v = exec(code)
  if not isEmpty(v) and not isNull(v):
    result = displayValue(lastProcess.session.rt, v)

proc failsWith(code, needle: string): bool =
  ## True when compiling `code` raises an error mentioning `needle`.
  try:
    discard exec(code)
    false
  except CatchableError as e:
    e.msg.contains(needle)

suite "Types - primitives":
  test "int, float, string and bool annotations":
    check run("""
      var i: int = 42
      var f: float = 1.5
      var s: string = "hi"
      var b: bool = true
      $i & "/" & $f & "/" & s & "/" & $b
      """) == "42/1.5/hi/true"

  test "types are inferred when omitted":
    check run("""
      var i = 42
      var s = "hi"
      $i & s
      """) == "42hi"

  test "const and let bindings":
    check run("""
      const Max = 100
      let name = "dfkup"
      $Max & name
      """) == "100dfkup"

  test "arithmetic keeps its types":
    check run("""
      var f: float = 1.5
      $(f * 2.0)
      """) == "3.0"

  test "strings compare and concatenate":
    check run("""
      $("a" == "a") & $("a" != "b")
      """) == "truetrue"

  test "a string does not accept an int":
    check failsWith("""
      var s: string = 5
      """, "type mismatch")

  test "an int does not accept a float":
    check failsWith("""
      var i: int = 1.5
      """, "type mismatch")

  test "an int does not accept nil":
    check failsWith("""
      var i: int = nil
      """, "type mismatch")

  test "a let binding cannot be reassigned":
    check failsWith("""
      let x = 1
      x = 2
      """, "immutable")

suite "Types - arrays, flat":
  test "a literal array reads by index":
    check run("""
      var a = [10, 20, 30]
      $a[1]
      """) == "20"

  test "an annotated array reads by index":
    check run("""
      var a: array[int] = [10, 20, 30]
      $a[0]
      """) == "10"

  test "an array without initializer starts empty":
    check run("""
      var a: array[int]
      $len(a)
      """) == "0"

  test "an index can be assigned":
    check run("""
      var a = [1, 2, 3]
      a[0] = 99
      $a[0]
      """) == "99"

  test "len is builtin":
    check run("""
      $len([1, 2, 3])
      """) == "3"

  test "a heterogeneous literal is rejected":
    check failsWith("""
      var a = [1, "hi"]
      """, "type mismatch")

  test "an annotated array rejects the wrong element type":
    check failsWith("""
      var a: array[int] = ["x"]
      """, "type mismatch")

suite "Types - arrays, nested":
  test "a doubly nested array indexes twice":
    check run("""
      var m: array[array[int]] = [[1, 2], [3, 4]]
      $m[1][0]
      """) == "3"

  test "a triply nested array indexes three times":
    check run("""
      var t: array[array[array[int]]] = [[[1], [2]]]
      $t[0][1][0]
      """) == "2"

  test "an unannotated nested literal indexes too":
    check run("""
      var m = [[1], [2, 3]]
      $m[1][1]
      """) == "3"

  test "len works at every level":
    check run("""
      var m: array[array[int]] = [[1], [2, 3]]
      $len(m) & $len(m[1])
      """) == "22"

suite "Types - arrays of user types":
  test "an array of objects indexes to field values":
    check run("""
      type User = object
        name: string
        age: int

      var users: array[User] = [User(name: "Al", age: 30)]
      users[0].name
      """) == "Al"

  test "an array of strings":
    check run("""
      var ss: array[string] = ["a", "b"]
      ss[0] & ss[1]
      """) == "ab"

  test "an array of enums":
    check run("""
      type Color = enum
        red
        green

      var cs: array[Color] = [Color.red, Color.green]
      $cs[1]
      """) == "green"

suite "Types - objects":
  test "construction and field access":
    check run("""
      type User = object
        name: string
        age: int

      var alice = User(name: "Alice", age: 30)
      alice.name
      """) == "Alice"

  test "fields can have defaults":
    check run("""
      type Box = object
        n: int = 5
        s: string

      var b = Box(s: "x")
      $b.n
      """) == "5"

  test "objects nest":
    check run("""
      type Inner = object
        v: int

      type Outer = object
        inner: Inner

      var o = Outer(inner: Inner(v: 3))
      $o.inner.v
      """) == "3"

  test "an object can hold an array field":
    check run("""
      type Team = object
        name: string
        scores: array[int]

      var t = Team(name: "a", scores: [1, 2])
      $t.scores[1]
      """) == "2"

  test "an unknown field is rejected":
    check failsWith("""
      type User = object
        name: string

      var u = User(name: "Al")
      u.age
      """, "is not a valid field")

suite "Types - any":
  test "any holds an int":
    check run("""
      var a: any = 5
      $a
      """) == "5"

  test "any holds a string":
    check run("""
      var a: any = "hi"
      a & "!"
      """) == "hi!"

  test "any holds an array":
    check run("""
      var a: any = [1, 2]
      $a[1]
      """) == "2"

suite "Types - functions":
  test "typed params and a bare return":
    check run("""
      func first(a: array[int]): int =
        return a[0]

      $first([9, 8])
      """) == "9"

  test "a generic array return type":
    check run("""
      func f(): array[int] =
        return [1, 2]

      $f()[1]
      """) == "2"

  test "a nested generic array return type":
    check run("""
      func g(): array[array[string]] =
        return [["a"], ["b", "c"]]

      var r = g()[1][0]
      r
      """) == "b"

  test "a generic function over arrays":
    check run("""
      func first[T](a: array[T]): T =
        return a[0]

      $first([7, 8])
      """) == "7"

  test "a generic identity function":
    check run("""
      func id[T](x: T): T =
        return x

      $id(42)
      """) == "42"

  test "a bare call continues with infix":
    check run("""
      func sh(x: string): string =
        return x

      sh("a") & "b"
      """) == "ab"

  test "a constrained generic function":
    check run("""
      func hello[T: string](name: T): T =
        return name

      hello("world")
      """) == "world"

  test "a constrained generic rejects the wrong type":
    check failsWith("""
      func hello[T: string](name: T): T =
        return name

      hello(42)
      """, "type mismatch")

  test "a generic constrained to array[string]":
    check run("""
      func first[T: array[string]](xs: T): string =
        return xs[0]

      first(["a", "b"])
      """) == "a"

  test "a generic constrained to array[string] rejects array[int]":
    check failsWith("""
      func first[T: array[string]](xs: T): string =
        return xs[0]

      first([1, 2])
      """, "type mismatch")

  test "multiple constrained generic params":
    check run("""
      func pair[T: string, X: int](a: T, b: X): X =
        return b

      $pair("hi", 42)
      """) == "42"

  test "multiple constrained params reject the wrong type":
    check failsWith("""
      func pair[T: string, X: int](a: T, b: X): X =
        return b

      pair("hi", "bye")
      """, "type mismatch")

  test "an uninferred generic param is rejected":
    check failsWith("""
      func f[T: string, X: int](a: T): T =
        return a

      f("hi")
      """, "could not infer generic params")

  test "parameters can have defaults":
    check run("""
      func greet(name: string = "hi"): string =
        return name

      greet()
      """) == "hi"

  test "overloads resolve by argument type":
    check run("""
      func f(x: int): string =
        return "int"

      func g(x: string): string =
        return "str"

      var r = f(1) & g("a")
      r
      """) == "intstr"

  test "a void function returns nothing":
    check run("""
      func noop(x: int) =
        discard x

      noop(1)
      """) == ""

  test "a var array param mutates the caller":
    check run("""
      func set0(a: var array[int]) =
        a[0] = 99

      var xs: array[int] = [1, 2]
      set0(xs)
      $xs[0]
      """) == "99"

  test "a wrong return type is rejected":
    check failsWith("""
      func f(): int =
        return "x"
      """, "type mismatch")

  test "a wrong argument type is rejected":
    check failsWith("""
      func f(x: int): int =
        return x

      f("a")
      """, "type mismatch")

  test "returning a value from a void function is rejected":
    check failsWith("""
      type User = object
        name: string

      func mk() =
        return User(name: "Zed")
      """, "expected <void>")

suite "Types - iterators":
  test "a typed iterator yields and is consumed":
    check run("""
      iterator count(n: int): int =
        var i = 0
        while i < n:
          yield i
          i = i + 1

      var total = 0
      for x in count(4):
        total = total + x
      $total
      """) == "6"
