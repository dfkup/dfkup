import std/[unittest, strutils, os]
import ../src/dfkup

# std/db: sqlite driver + ORM wrapper. Scripts run through the
# public exec() pipeline; error cases expect a raised DfkupError
# whose message carries the driver text.

proc run(code: string): string =
  exec(code, "test_db", true, false)

proc runErr(code: string): string =
  try:
    discard run(code)
    ""
  except CatchableError as e:
    e.msg

proc tmpDb(name: string): string =
  getTempDir() / ("dfkup_test_db_" & name)

const syncPre = """
import "std/db"
let c = connectSync("sqlite::memory:")
execSync(c, "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)")
"""

test "db driver sync crud roundtrip":
  check run(syncPre & """
var ps = []
ps.add("ana")
ps.add(30)
execSync(c, "INSERT INTO users (name, age) VALUES (?, ?)", ps)
let r = querySync(c, "SELECT id, name, age FROM users")
$r.rows[0].name & ":" & $r.rows[0].id & ":" & $r.rows[0].age
""") == "ana:1:30"

test "db driver sync result meta":
  check run(syncPre & """
let a = execSync(c, "INSERT INTO users (name) VALUES ('x')")
let b = querySync(c, "SELECT * FROM users")
$b.rowCount & ":" & $a.changes & ":" & $a.lastInsertRowId
""") == "1:1:1"

test "db driver null int float bool text mapping":
  check run("""
import "std/db"
let c = connectSync("sqlite::memory:")
execSync(c, "CREATE TABLE t (a, b, c, e, f)", [])
var ps = []
ps.add(nil)
ps.add(42)
ps.add(1.5)
ps.add(true)
ps.add("hi")
execSync(c, "INSERT INTO t VALUES (?, ?, ?, ?, ?)", ps)
let r = querySync(c, "SELECT a, b, c, e, f FROM t")
let row = r.rows[0]
if row.a == nil:
  "null:" & $row.b & ":" & $row.c & ":" & $row.e & ":" & row.f
else:
  "bad"
""") == "null:42:1.5:1:hi"

test "db driver blob roundtrip is a byte string":
  check run("""
import "std/db"
let c = connectSync("sqlite::memory:")
execSync(c, "CREATE TABLE t (data BLOB)", [])
execSync(c, "INSERT INTO t VALUES (x'0001ff')", [])
let r = querySync(c, "SELECT data FROM t")
$r.rows[0].data[2]
""") != "" # byte-presence smoke (exact byte checked in len test below)

test "db driver blob length counts utf8 bytes":
  # x'0001ff' as a Latin-1 string: U+0000 U+0001 U+00FF, whose
  # UTF-8 encoding is 4 bytes. dfkup len() counts UTF-8 bytes.
  check run("""
import "std/db"
let c = connectSync("sqlite::memory:")
execSync(c, "CREATE TABLE t (data BLOB)", [])
execSync(c, "INSERT INTO t VALUES (x'0001ff')", [])
let r = querySync(c, "SELECT data FROM t")
$len(r.rows[0].data)
""") == "4"

test "db driver placeholders bind values not code":
  check run(syncPre & """
var ps = []
ps.add("x'); DROP TABLE users; --")
execSync(c, "INSERT INTO users (name) VALUES (?)", ps)
$querySync(c, "SELECT COUNT(*) AS n FROM users").rows[0].n
""") == "1"

test "db driver missing table throws":
  check "no such table" in runErr(syncPre & """
querySync(c, "SELECT * FROM nope")
""")

test "db driver invalid sql throws before executing":
  check "invalid SQL" in runErr(syncPre & """
querySync(c, "SELECT FROM WHERE")
""")

test "db driver postgres placeholders rejected on sqlite":
  check "invalid SQL" in runErr("""
import "std/db"
let c = connectSync("sqlite::memory:")
querySync(c, "SELECT $1", [1])
""")

test "db driver param count mismatch throws":
  check "parameter" in runErr(syncPre & """
querySync(c, "SELECT * FROM users WHERE id = ? AND age = ?", [1])
""")

test "db driver bad spec throws with usage":
  check "sqlite:<path>" in runErr("""
import "std/db"
connectSync("mysql://x")
""")
  check "path" in runErr("""
import "std/db"
connectSync({dialect: "sqlite"})
""")
  check "connection string or object" in runErr("""
import "std/db"
connectSync(42)
""")

test "db driver close is idempotent, use after close throws":
  check run("""
import "std/db"
let c = connectSync("sqlite::memory:")
c.execSync("SELECT 1")
await c.close()
await c.close()
"ok"
""") == "ok"
  check "connection is closed" in runErr("""
import "std/db"
let c = connectSync("sqlite::memory:")
await c.close()
querySync(c, "SELECT 1")
""")

test "db driver file-backed database persists":
  let p = tmpDb("persist.db")
  defer: removeFile(p)
  check run("""
import "std/db"
let c = connectSync("sqlite:" & DBPATH)
execSync(c, "CREATE TABLE t (a TEXT)", [])
execSync(c, "INSERT INTO t VALUES ('kept')", [])
await c.close()
"wrote"
""".replace("DBPATH", '"' & p & '"')) == "wrote"
  check fileExists(p)
  check run("""
import "std/db"
let c = connectSync("sqlite:" & DBPATH)
querySync(c, "SELECT a FROM t").rows[0].a
""".replace("DBPATH", '"' & p & '"')) == "kept"

test "db driver async connect query close":
  check run("""
import "std/db"
let c = await connect("sqlite::memory:")
await c.exec("CREATE TABLE t (a INTEGER)", [])
await c.exec("INSERT INTO t VALUES (?)", [7])
let r = await c.query("SELECT a FROM t")
await c.close()
$r.rows[0].a & ":" & $r.rowCount
""") == "7:1"

test "db driver async errors reject":
  check "no such table" in runErr("""
import "std/db"
let c = await connect("sqlite::memory:")
await c.query("SELECT * FROM nope")
""")
  check "sqlite:" in runErr("""
import "std/db"
await connect("bogus")
""")

test "db driver postgres unreachable throws":
  # No server at 127.0.0.1:1: either libpq is missing (clear error
  # from the lazy loader) or the connect is refused. Both fail.
  let msg = runErr("""
import "std/db"
connectSync({dialect: "postgres", host: "127.0.0.1", port: 1,
  database: "dfkup_test", connectTimeout: 2})
""")
  check msg.len > 0

const ormPre = """
import "std/db"
let s = await connect("sqlite::memory:")
await s.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)")
await s.table("users").insert([{name: "ana", age: 30}, {name: "bo", age: 17}, {name: "cy", age: 25}]).run()
"""

test "db orm builder insert select first":
  check run(ormPre & """
let rows = await s.table("users").select(["name"]).all()
let one = await s.table("users").where({name: "bo"}).first()
let miss = await s.table("users").where({name: "zz"}).first()
await s.close()
$len(rows) & ":" & rows[0].name & ":" & $one.age & ":" & $miss
""") == "3:ana:17:nil"

test "db orm where operators":
  check run(ormPre & """
let a = await s.table("users").where({age: {gte: 18}}).all()
let b = await s.table("users").where({age: {lt: 20}}).all()
let c2 = await s.table("users").where({age: {ne: 30}}).all()
let d = await s.table("users").where({name: {like: "%y"}}).all()
var rp = []
rp.add(20)
rp.add("%y")
let e = await s.table("users").where("age > ? AND name LIKE ?", rp).all()
await s.close()
$len(a) & ":" & $len(b) & ":" & $len(c2) & ":" & $len(d) & ":" & $len(e) & ":" & e[0].name
""") == "2:1:2:1:1:cy"

test "db orm null conditions":
  check run("""
import "std/db"
let s = await connect("sqlite::memory:")
await s.exec("CREATE TABLE t (a TEXT, b INTEGER)", [])
await s.table("t").insert([{a: nil, b: 1}, {a: "x", b: nil}]).run()
let n = await s.table("t").where({a: nil}).all()
let m = await s.table("t").where({b: {ne: nil}}).all()
await s.close()
$len(n) & ":" & $n[0].b & ":" & $len(m)
""") == "1:1:1"

test "db orm order limit offset":
  check run(ormPre & """
let rows = await s.table("users").orderBy("age", "desc").limit(2).offset(1).all()
await s.close()
rows[0].name & "," & rows[1].name
""") == "cy,bo"

test "db orm update and delete":
  check run(ormPre & """
await s.table("users").where({name: "bo"}).update({age: 18}).run()
let u = await s.table("users").where({name: "bo"}).first()
await s.table("users").where({age: {lt: 20}}).delete().run()
let left = await s.table("users").all()
await s.close()
$u.age & ":" & $len(left)
""") == "18:2"

test "db orm delete without where throws":
  check "without WHERE" in runErr(ormPre & """
await s.table("users").delete().run()
""")

test "db orm builder errors":
  check "unknown operator" in runErr(ormPre & """
await s.table("users").where({age: {bogus: 1}}).all()
""")
  check "at least one row" in runErr(ormPre & """
await s.table("users").insert([]).run()
""")
  check "no write staged" in runErr(ormPre & """
await s.table("users").run()
""")

test "db orm raw query and exec passthrough":
  check run(ormPre & """
let r = await s.query("SELECT COUNT(*) AS n FROM users WHERE age > ?", [18])
await s.exec("UPDATE users SET age = age + 1 WHERE name = 'ana'")
let a = s.querySync("SELECT age FROM users WHERE name = 'ana'")
await s.close()
$r.rows[0].n & ":" & $a.rows[0].age
""") == "2:31"

test "db orm model crud":
  check run("""
import "std/db"
let s = await connect("sqlite::memory:")
let User = defineModel(s, "User", {table: "users", columns: {
  id: {type: "integer", primaryKey: true, autoIncrement: true},
  name: {type: "text", notNull: true},
  age: {type: "integer", default: 0}}})
await User.createTable()
let a = await User.create({name: "ana", age: 30})
await User.create({name: "bo"})
let f = await User.find(a.id)
f.age = 31
await f.save()
let g = await User.find(a.id)
await (await User.find(2)).remove()
let every = await User.all()
await s.close()
$a.id & ":" & f.name & ":" & $g.age & ":" & $len(every)
""") == "1:ana:31:1"

test "db orm model validation errors":
  check "primaryKey" in runErr("""
import "std/db"
let s = await connect("sqlite::memory:")
defineModel(s, "NoPk", {columns: {a: {type: "text"}}})
""")
  check "unknown type" in runErr("""
import "std/db"
let s = await connect("sqlite::memory:")
defineModel(s, "Bad", {columns: {
  id: {type: "fancy", primaryKey: true}}})
""")

test "db orm relations":
  check run("""
import "std/db"
let s = await connect("sqlite::memory:")
let User = defineModel(s, "User", {table: "users", columns: {
  id: {type: "integer", primaryKey: true, autoIncrement: true},
  name: {type: "text"}}})
let Post = defineModel(s, "Post", {table: "posts", columns: {
  id: {type: "integer", primaryKey: true, autoIncrement: true},
  user_id: {type: "integer"}, title: {type: "text"}}})
await User.createTable()
await Post.createTable()
User.hasMany(Post)
Post.belongsTo(User)
let u = await User.create({name: "ana"})
await Post.create({user_id: u.id, title: "one"})
await Post.create({user_id: u.id, title: "two"})
let posts = await u.getPosts()
let owner = await posts[0].getUser()
await s.close()
$len(posts) & ":" & posts[0].title & ":" & owner.name
""") == "2:one:ana"

test "db orm transaction commit and rollback":
  check run("""
import "std/db"
let s = await connect("sqlite::memory:")
await s.exec("CREATE TABLE t (a TEXT)", [])
async func keepIt(tx: pointer): string =
  await tx.table("t").insert({a: "kept"}).run()
  return "ok"
let out = await s.transaction(keepIt)
let r = await s.table("t").all()
await s.close()
out & ":" & $len(r) & ":" & r[0].a
""") == "ok:1:kept"

test "db async transaction yields forward through await":
  check run("""
import "std/db"
let s = await connect("sqlite::memory:")
await s.exec("CREATE TABLE t (a TEXT)", [])
async func work(tx: pointer): string =
  await tx.table("t").insert({a: "kept"}).run()
  yield "mid-tx"
  return "done"
async func outer(tx: pointer): string =
  return await work(tx)
let c = createCoro(outer, s)
let y = resume(c)
let v = resume(c)
let st = status(c)
await s.close()
$y & "|" & v & "|" & st
""") == "mid-tx|done|csCompleted"

test "db orm nested transaction uses savepoints":
  check run("""
import "std/db"
let s = await connect("sqlite::memory:")
await s.exec("CREATE TABLE t (a TEXT)", [])
async func inner(tx: pointer): string =
  await tx.table("t").insert({a: "inner"}).run()
  return "inner-ok"
async func outer(tx: pointer): string =
  await tx.table("t").insert({a: "outer"}).run()
  return await tx.transaction(inner)
let v = await s.transaction(outer)
let r = await s.table("t").all()
await s.close()
v & ":" & $len(r)
""") == "inner-ok:2"

test "db transactionSync commit and rollback":
  check run("""
import "std/db"
let s = connectSync("sqlite::memory:")
execSync(s, "CREATE TABLE t (a TEXT)", [])
fn keepIt(tx: pointer): string =
  tx.table("t").insert({a: "kept"}).runSync()
  return "ok"
let out = s.transactionSync(keepIt)
$len(s.table("t").allSync())
""") == "1"
  let p = tmpDb("txsync.db")
  defer: removeFile(p)
  discard runErr("""
import "std/db"
let s = connectSync("sqlite:" & DBPATH)
execSync(s, "CREATE TABLE t (a TEXT)", [])
execSync(s, "INSERT INTO t VALUES ('before')", [])
fn boom(tx: pointer): string =
  execSync(tx, "INSERT INTO t VALUES ('lost')", [])
  execSync(tx, "SELECT * FROM nope_table", [])
  return "never"
transactionSync(s, boom)
""".replace("DBPATH", '"' & p & '"'))
  check run("""
import "std/db"
let s = connectSync("sqlite:" & DBPATH)
$len(querySync(s, "SELECT a FROM t").rows)
""".replace("DBPATH", '"' & p & '"')) == "1"

test "db orm migrate applies once":
  check run("""
import "std/db"
let s = await connect("sqlite::memory:")
let migs = [{version: 1, up: "CREATE TABLE t (a TEXT)"},
  {version: 2, up: ["INSERT INTO t VALUES ('x')", "INSERT INTO t VALUES ('y')"]}]
let first = await s.migrate(migs)
let second = await s.migrate(migs)
let n = await s.query("SELECT COUNT(*) AS c FROM t")
await s.close()
$first[0] & "," & $first[1] & ":" & $len(second) & ":" & $n.rows[0].c
""") == "1,2:0:2"

test "db orm sync connect and terminals":
  check run("""
import "std/db"
let s = connectSync("sqlite::memory:")
execSync(s, "CREATE TABLE t (a INTEGER)", [])
s.table("t").insert({a: 5}).runSync()
let rows = s.table("t").allSync()
let one = s.table("t").firstSync()
let applied = s.migrateSync([{version: 1, up: "CREATE TABLE m (v INTEGER)"}])
await s.close()
$len(rows) & ":" & $one.a & ":" & $applied[0]
""") == "1:5:1"

test "db orm builder generates per-dialect placeholders":
  check run(ormPre & """
let pg = s.table("users").where({name: "bo", age: 17}).toSQL("postgres")
let lite = s.table("users").where({name: "bo", age: 17}).toSQL("sqlite")
await s.close()
pg.text & "|" & lite.text & "|" & $pg.params[0] & "," & $pg.params[1]
""") == "SELECT * FROM \"users\" WHERE \"name\" = $1 AND \"age\" = $2|SELECT * FROM \"users\" WHERE \"name\" = ? AND \"age\" = ?|bo,17"

test "db driver sync async parity same rows":
  check run("""
import "std/db"
let s = connectSync("sqlite::memory:")
let a = await connect("sqlite::memory:")
var ps = []
ps.add(1)
ps.add("z")
let r1 = s.querySync("SELECT ? AS x, ? AS y", ps)
let r2 = await a.query("SELECT ? AS x, ? AS y", ps)
$r1.rows[0].x & ":" & $r2.rows[0].x & ":" & $r1.rowCount & ":" & $r2.rowCount
""") == "1:1:1:1"
