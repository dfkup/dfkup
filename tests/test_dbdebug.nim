import std/[unittest, syncio]
import ../src/dfkup

proc run(code: string): string =
  exec(code, "test_dbdebug", true, false)

const pre = """
import "std/db"
let s = connectSync("sqlite::memory:")
execSync(s, "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)", [])
"""

test "step1 table":
  stderr.writeLine("DBDEBUG step1 start")
  check run(pre & """
let b = s.table("users")
"tbl=" & b.table
""") == "tbl=users"
  stderr.writeLine("DBDEBUG step1 ok")

test "step2 insert sync":
  stderr.writeLine("DBDEBUG step2 start")
  check run(pre & """
s.table("users").insert({name: "ana", age: 30}).runSync()
"inserted"
""") == "inserted"
  stderr.writeLine("DBDEBUG step2 ok")

test "step3 all sync":
  stderr.writeLine("DBDEBUG step3 start")
  check run(pre & """
s.table("users").insert([{name: "ana", age: 30}, {name: "bo", age: 17}]).runSync()
$len(s.table("users").allSync())
""") == "2"
  stderr.writeLine("DBDEBUG step3 ok")

test "step4 insert async":
  stderr.writeLine("DBDEBUG step4 start")
  check run(pre & """
await s.table("users").insert({name: "ana", age: 30}).run()
"inserted"
""") == "inserted"
  stderr.writeLine("DBDEBUG step4 ok")

test "step5 all async":
  stderr.writeLine("DBDEBUG step5 start")
  check run(pre & """
await s.table("users").insert([{name: "ana", age: 30}, {name: "bo", age: 17}]).run()
$len(await s.table("users").all())
""") == "2"
  stderr.writeLine("DBDEBUG step5 ok")

test "step6 where first async":
  stderr.writeLine("DBDEBUG step6 start")
  check run(pre & """
await s.table("users").insert([{name: "ana", age: 30}, {name: "bo", age: 17}]).run()
let r = await s.table("users").where({name: "bo"}).first()
r.name & ":" & $r.age
""") == "bo:17"
  stderr.writeLine("DBDEBUG step6 ok")

test "step7 model sync":
  stderr.writeLine("DBDEBUG step7 start")
  check run("""
import "std/db"
let s = connectSync("sqlite::memory:")
let User = defineModel(s, "User", {table: "users", columns: {
  id: {type: "integer", primaryKey: true, autoIncrement: true},
  name: {type: "text", notNull: true},
  age: {type: "integer", default: 0}}})
User.createTableSync()
let a = User.createSync({name: "ana", age: 30})
$len(User.allSync()) & ":" & $a.id
""") == "1:1"
  stderr.writeLine("DBDEBUG step7 ok")
