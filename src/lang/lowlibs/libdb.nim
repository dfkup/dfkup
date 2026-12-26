# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/db` - async ORM over sqlite and postgres, mirroring carne's
# std/db (native driver + script wrapper). The driver layer here is
# synchronous host procs (`__dbQuerySync`/`__dbExecSync`); the ORM
# wrapper (builder, models, migrations) is dfkup source compiled into
# a side module at init, like libllm's coroutine drivers. Async
# terminals are wrapper `async func`s over the sync driver; the one
# genuinely asynchronous piece is `transaction`, a host proc that
# returns a coroutine box whose settle hook COMMITs or ROLLBACKs, so
# yields inside the callback forward through `await` normally.
#
# Statements are validated with the openparser/sql dialect grammars
# before executing; values always bind as parameters (sqlite `?`,
# postgres `$1..$n`), never interpolated. BLOB cells surface as
# dfkup byte strings.

import ../transformers
import std/[math, options, strutils]
import pkg/db_connector/sqlite3
import pkg/openparser/sql
import ./libdbpg
import pkg/vancode/abi/value
import pkg/vancode/ffi/client
import pkg/vancode/ffi/loader
import pkg/vancode/frontend/[ast, script, symbols]

import ../parser
import ../valuebridge
import ../vmprocess

type
  DbDialect = enum
    ddSqlite, ddPostgres

  DbBox = ref object
    p: VmProcess
    rt: Runtime
    dialect: DbDialect
    dialectName: string
    sqliteDb: PSqlite3
    pgConn: PPGconn
    txDepth: int
    closed: bool
    handle: Value

  DbParamKind = enum
    dpkNull, dpkInt, dpkFloat, dpkText, dpkBool, dpkBlob

  DbParam = object
    case kind: DbParamKind
    of dpkNull: discard
    of dpkInt: i: int64
    of dpkFloat: f: float
    of dpkText, dpkBlob: s: string
    of dpkBool: b: bool

  DbCellKind = enum
    dckNull, dckInt, dckFloat, dckText, dckBlob, dckBool

  DbCell = object
    case kind: DbCellKind
    of dckNull: discard
    of dckInt: i: int64
    of dckFloat: f: float
    of dckText: s: string
    of dckBlob: b: string
    of dckBool: bl: bool

  DbResult = object
    cols: seq[string]
    rows: seq[seq[DbCell]]
    changes: int64
    lastId: int64
    hasLastId: bool

proc dbErr(msg: string): ref ValueError =
  newException(ValueError, msg)

proc getDb(p: VmProcess, rt: Runtime, v: Value): DbBox =
  let box = unwrapForeign[DbBox](p, rt, v)
  if box == nil:
    raise dbErr("expected a db connection")
  box

proc dbTypeName(v: Value): string =
  if isNilVal(v):
    "null"
  elif isBoolVal(v):
    "boolean"
  elif isStringVal(v):
    "string"
  elif isNumberVal(v):
    "number"
  elif isArrayVal(v):
    "array"
  elif isObjectVal(v):
    "object"
  elif isFunctionVal(v):
    "function"
  else:
    "value"

proc escConnVal(v: string): string =
  ## libpq keyword/value escaping for built conninfo strings.
  if v.len == 0:
    return "''"
  var needsQuote = false
  for c in v:
    if c in {' ', '\'', '\\', '='}:
      needsQuote = true
      break
  if not needsQuote:
    return v
  result = "'"
  for c in v:
    if c in {'\'', '\\'}:
      result.add('\\')
    result.add(c)
  result.add('\'')

proc specStr(rt: Runtime, obj: Value, key: string): Value =
  ## Object field or empty (undefined) when absent or not an object.
  if not isObjectVal(obj):
    return emptyValue()
  let (v, found) = objGet(rt, obj, key)
  if found: v else: emptyValue()

proc specInt(v: Value): int =
  ## Integer spec field (port/connectTimeout); raises on anything
  ## non-integral (callers rephrase).
  if isNumberVal(v):
    let f = floatVal64(v)
    if f == trunc(f) and f >= float64(low(int)) and
        f <= float64(high(int)):
      return int(f)
  raise dbErr("not an integer")

proc parseSpec(rt: Runtime, v: Value): tuple[dialect: DbDialect, path,
    conninfo: string] =
  ## Connection spec -> dialect + sqlite path or pg conninfo. Raises
  ## with usage examples on anything else.
  if isStringVal(v):
    let s = strVal(v)
    if s.startsWith("sqlite:"):
      let p = s["sqlite:".len .. ^1]
      if p.len == 0:
        raise dbErr(
          "connect: sqlite path is empty (try \"sqlite::memory:\")")
      return (ddSqlite, p, "")
    if s.startsWith("postgres://") or s.startsWith("postgresql://"):
      return (ddPostgres, "", s)
    raise dbErr(
      "connect: expected \"sqlite:<path>\" or \"postgres://...\", got \"" &
      s & "\"")
  if not isObjectVal(v):
    raise dbErr(
      "connect: expected a connection string or object, got " &
      dbTypeName(v))
  let d = specStr(rt, v, "dialect")
  if not isStringVal(d) or (strVal(d) != "sqlite" and
      strVal(d) != "postgres"):
    raise dbErr(
      "connect: object spec needs {dialect: \"sqlite\" | \"postgres\"}")
  if strVal(d) == "sqlite":
    let p = specStr(rt, v, "path")
    if not isStringVal(p) or strVal(p).len == 0:
      raise dbErr(
        "connect: sqlite object spec needs {dialect: \"sqlite\", path}")
    return (ddSqlite, strVal(p), "")
  let host = specStr(rt, v, "host")
  let user = specStr(rt, v, "user")
  let password = specStr(rt, v, "password")
  let database = specStr(rt, v, "database")
  if (not isEmpty(host) and not isStringVal(host)) or
      (not isEmpty(user) and not isStringVal(user)) or
      (not isEmpty(password) and not isStringVal(password)):
    raise dbErr("connect: postgres host/user/password must be strings")
  if not isStringVal(database) or strVal(database).len == 0:
    raise dbErr("connect: postgres object spec needs {database}")
  let portV = specStr(rt, v, "port")
  let timeoutV = specStr(rt, v, "connectTimeout")
  var portNum = 5432
  var timeoutNum = 10
  try:
    if not isEmpty(portV):
      portNum = specInt(portV)
    if not isEmpty(timeoutV):
      timeoutNum = specInt(timeoutV)
  except ValueError:
    raise dbErr("connect: postgres port/connectTimeout must be integers")
  if portNum < 1 or portNum > 65535:
    raise dbErr("connect: postgres port must be 1..65535")
  if timeoutNum < 1:
    raise dbErr("connect: postgres connectTimeout must be >= 1 (seconds)")
  let hostS = if isStringVal(host): strVal(host) else: "127.0.0.1"
  let userS = if isStringVal(user): strVal(user) else: ""
  let passwordS = if isStringVal(password): strVal(password) else: ""
  let info = "host=" & escConnVal(hostS) & " port=" & $portNum &
    " dbname=" & escConnVal(strVal(database)) &
    " connect_timeout=" & $timeoutNum &
    (if userS.len > 0: " user=" & escConnVal(userS) else: "") &
    (if passwordS.len > 0:
      " password=" & escConnVal(passwordS) else: "")
  (ddPostgres, "", info)

proc isTxControl(text: string): bool =
  ## Transaction verbs the std/sql grammars don't cover (BEGIN, COMMIT,
  ## ROLLBACK, SAVEPOINT ...): fixed shapes emitted by transaction
  ## only, with identifier-only names.
  let u = text.strip().toUpperAscii()
  if u == "BEGIN" or u == "COMMIT" or u == "ROLLBACK":
    return true
  for verb in ["SAVEPOINT ", "RELEASE SAVEPOINT ",
      "ROLLBACK TO SAVEPOINT "]:
    if u.startsWith(verb):
      let name = text.strip()[verb.len .. ^1].strip()
      if name.len == 0 or name[0] in {'0' .. '9'}:
        return false
      for c in name:
        if c notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_'}:
          return false
      return true
  false

proc validateSql(text: string; dialect: DbDialect; fname: string) =
  ## openparser/sql dialect grammar over the raw statement
  ## (placeholders are grammar-native: ? for sqlite, $N for
  ## postgres). Raises with the dialect error on invalid SQL.
  if isTxControl(text):
    return
  let driver = if dialect == ddSqlite: sqlite else: pgsql
  try:
    discard parseSql(text, driver)
  except CatchableError as e:
    raise dbErr(fname & ": invalid SQL (" &
      (if dialect == ddSqlite: "sqlite" else: "postgres") & "): " & e.msg)

proc sqliteErr(db: PSqlite3): string =
  try:
    ($sqlite3.errmsg(db)).strip()
  except CatchableError:
    "unknown error"

proc runSqlite(db: PSqlite3; text: string; params: seq[DbParam];
    fname: string): DbResult =
  var stmt: PStmt = nil
  if prepare_v2(db, text.cstring, text.len.cint, stmt, nil) != SQLITE_OK:
    raise dbErr(fname & ": " & sqliteErr(db))
  try:
    if int(bind_parameter_count(stmt)) != params.len:
      raise dbErr(fname & ": expected " & $int(bind_parameter_count(stmt)) &
        " parameter(s), got " & $params.len)
    for i, p in params:
      let idx = int32(i + 1)
      let brc =
        case p.kind
        of dpkNull: bind_null(stmt, idx)
        of dpkInt: bind_int64(stmt, idx, p.i)
        of dpkFloat: bind_double(stmt, idx, p.f)
        of dpkText:
          if p.s.len == 0:
            bind_text(stmt, idx, "".cstring, 0, SQLITE_TRANSIENT)
          else:
            bind_text(stmt, idx, p.s.cstring, p.s.len.int32,
              SQLITE_TRANSIENT)
        of dpkBool: bind_int(stmt, idx, if p.b: 1 else: 0)
        of dpkBlob:
          bind_blob(stmt, idx,
            if p.s.len == 0: nil else: cast[pointer](addr p.s[0]),
            int32(p.s.len), SQLITE_TRANSIENT)
      if brc != SQLITE_OK:
        raise dbErr(fname & ": could not bind parameter " & $(i + 1) &
          ": " & sqliteErr(db))
    let ncol = int(column_count(stmt))
    for c in 0 ..< ncol:
      let n = column_name(stmt, int32(c))
      result.cols.add(if n == nil: "col" & $c else: $n)
    var rc = step(stmt)
    while rc == SQLITE_ROW:
      var row: seq[DbCell] = @[]
      for c in 0 ..< ncol:
        let ci = int32(c)
        case column_type(stmt, ci)
        of SQLITE_INTEGER:
          row.add(DbCell(kind: dckInt, i: column_int64(stmt, ci)))
        of SQLITE_FLOAT:
          row.add(DbCell(kind: dckFloat, f: column_double(stmt, ci)))
        of SQLITE_TEXT:
          let n = int(column_bytes(stmt, ci))
          var s = newString(n)
          if n > 0:
            copyMem(addr s[0], column_text(stmt, ci), n)
          row.add(DbCell(kind: dckText, s: s))
        of SQLITE_BLOB:
          let n = int(column_bytes(stmt, ci))
          var s = newString(n)
          if n > 0:
            copyMem(addr s[0], column_blob(stmt, ci), n)
          row.add(DbCell(kind: dckBlob, b: s))
        else:
          row.add(DbCell(kind: dckNull))
      result.rows.add(row)
      rc = step(stmt)
    if rc != SQLITE_DONE:
      raise dbErr(fname & ": " & sqliteErr(db))
    result.changes = int64(changes(db))
    result.lastId = last_insert_rowid(db)
    result.hasLastId = true
  finally:
    discard finalize(stmt)

proc pgCellText(res: PPGresult; r, c: int32): string =
  let n = int(pqgetlength(res, r, c))
  result = newString(n)
  if n > 0:
    copyMem(addr result[0], pqgetvalue(res, r, c), n)

proc pgHexByte(p: char): int =
  case p
  of '0' .. '9': ord(p) - ord('0')
  of 'a' .. 'f': ord(p) - ord('a') + 10
  of 'A' .. 'F': ord(p) - ord('A') + 10
  else: -1

proc runPg(conn: PPGconn; text: string; params: seq[DbParam];
    fname: string): DbResult =
  var held: seq[string] = @[]
  var isNull: seq[bool] = @[]
  for p in params:
    case p.kind
    of dpkNull:
      held.add("")
      isNull.add(true)
    of dpkInt:
      held.add($p.i)
      isNull.add(false)
    of dpkFloat:
      held.add($p.f)
      isNull.add(false)
    of dpkText:
      held.add(p.s)
      isNull.add(false)
    of dpkBool:
      held.add(if p.b: "TRUE" else: "FALSE")
      isNull.add(false)
    of dpkBlob:
      var hx = "\\x"
      for ch in p.s:
        hx.add(toHex(uint8(ch), 2).toLowerAscii())
      held.add(hx)
      isNull.add(false)
  var arr: cstringArray = nil
  if params.len > 0:
    arr = cast[cstringArray](alloc(params.len * sizeof(cstring)))
    let p = cast[ptr UncheckedArray[cstring]](arr)
    for i in 0 ..< params.len:
      p[i] = if isNull[i]: nil else: held[i].cstring
  let res =
    try:
      pqexecParams(conn, text.cstring, params.len.int32, nil, arr,
        nil, nil, 0)
    finally:
      if arr != nil:
        dealloc(arr)
  if res == nil:
    var msg = ""
    try:
      msg = ($pqerrorMessage(conn)).strip()
    except CatchableError:
      discard
    if msg.len == 0:
      msg = "connection lost"
    raise dbErr(fname & ": " & msg)
  try:
    case pqresultStatus(res)
    of PGRES_TUPLES_OK:
      let nfields = pqnfields(res)
      let ntuples = pqntuples(res)
      for c in 0 ..< nfields:
        let n = pqfname(res, c)
        result.cols.add(if n == nil: "col" & $c else: $n)
      for r in 0 ..< ntuples:
        var row: seq[DbCell] = @[]
        for c in 0 ..< nfields:
          if pqgetisnull(res, r, c) != 0:
            row.add(DbCell(kind: dckNull))
            continue
          let ft = int(pqftype(res, c))
          let s = pgCellText(res, r, c)
          case ft
          of 16:
            row.add(DbCell(kind: dckBool, bl: s == "t"))
          of 20, 21, 23:
            try:
              row.add(DbCell(kind: dckInt, i: parseBiggestInt(s)))
            except ValueError:
              raise dbErr(
                fname & ": unparseable integer \"" & s & "\"")
          of 700, 701:
            try:
              row.add(DbCell(kind: dckFloat, f: parseFloat(s)))
            except ValueError:
              raise dbErr(fname & ": unparseable float \"" & s & "\"")
          of 1700:
            try:
              let f = parseFloat(s)
              if f == trunc(f) and abs(f) < 9007199254740991.0:
                row.add(DbCell(kind: dckInt, i: int64(f)))
              else:
                row.add(DbCell(kind: dckFloat, f: f))
            except ValueError:
              row.add(DbCell(kind: dckText, s: s))
          of 17:
            if not s.startsWith("\\x"):
              raise dbErr(fname & ": unparseable bytea value")
            let hx = s[2 .. ^1]
            if hx.len mod 2 != 0:
              raise dbErr(fname & ": unparseable bytea value")
            var raw = newString(hx.len div 2)
            for i in 0 ..< raw.len:
              let hi = pgHexByte(hx[2 * i])
              let lo = pgHexByte(hx[2 * i + 1])
              if hi < 0 or lo < 0:
                raise dbErr(fname & ": unparseable bytea value")
              raw[i] = char(hi * 16 + lo)
            row.add(DbCell(kind: dckBlob, b: raw))
          else:
            row.add(DbCell(kind: dckText, s: s))
        result.rows.add(row)
    of PGRES_COMMAND_OK:
      var n = ""
      try:
        n = ($pqcmdTuples(res)).strip()
      except CatchableError:
        discard
      if n.len > 0:
        try:
          result.changes = parseBiggestInt(n)
        except ValueError:
          discard
    else:
      var msg = ""
      try:
        msg = ($pqresultErrorMessage(res)).strip()
      except CatchableError:
        discard
      if msg.len == 0:
        msg = "query failed"
      raise dbErr(fname & ": " & msg)
  finally:
    pqclear(res)

proc runDb(box: DbBox, text: string; params: seq[DbParam];
    fname: string): DbResult =
  if box.closed:
    raise dbErr(fname & ": connection is closed")
  validateSql(text, box.dialect, fname)
  case box.dialect
  of ddSqlite:
    runSqlite(box.sqliteDb, text, params, fname)
  of ddPostgres:
    runPg(box.pgConn, text, params, fname)

proc toParams(v: Value; fname: string): seq[DbParam] =
  ## Script array -> bind params. Raises on non-arrays or exotic
  ## items (objects, functions): pass null explicitly.
  if isEmpty(v) or isNilVal(v):
    return @[]
  if not isArrayVal(v):
    raise dbErr(fname & ": params must be an array, got " &
      dbTypeName(v))
  result = @[]
  for i in 0 ..< arrLen(v):
    let item = arrElem(v, i)
    if isNilVal(item) or isEmpty(item):
      result.add(DbParam(kind: dpkNull))
    elif isBoolVal(item):
      result.add(DbParam(kind: dpkBool, b: boolValB(item)))
    elif isStringVal(item):
      result.add(DbParam(kind: dpkText, s: strVal(item)))
    elif isNumberVal(item):
      let f = floatVal64(item)
      if f == trunc(f) and f >= float64(low(int64)) and
          f < float64(high(int64)):
        result.add(DbParam(kind: dpkInt, i: int64(f)))
      else:
        result.add(DbParam(kind: dpkFloat, f: f))
    else:
      raise dbErr(
        fname & ": params must be strings, numbers, booleans or null" &
        " (got " & dbTypeName(item) & ")")

proc resultToValue(rt: Runtime, r: DbResult): Value =
  ## DbResult -> {rows, rowCount, changes, lastInsertRowId?} object.
  ## BLOB cells become byte strings. The graph under construction
  ## is rooted throughout: backend GC does not scan host locals,
  ## and allocations during objSet can trigger a collection that
  ## frees the partial graph (observed as GC marking freed cells
  ## on arm64 CI).
  var rows = newArr(rt)
  discard pushRoot(rt, rows)
  for row in r.rows:
    var o = newObj(rt)
    var depth = 0
    discard pushRoot(rt, o)
    inc depth
    for i, c in row:
      let cv =
        case c.kind
        of dckNull: valuebridge.newNil()
        of dckInt: newInt(c.i)
        of dckFloat: newFloat(c.f)
        of dckText: newStr(rt, c.s)
        of dckBool: newBool(c.bl)
        of dckBlob:
          # Raw bytes, not newStr: hostStringValue rune-decodes
          # UTF-8 and mangles high bytes.
          if c.b.len > 0:
            newStringValue(rt,
              cast[ptr UncheckedArray[char]](unsafeAddr c.b[0]),
              c.b.len)
          else:
            newStr(rt, "")
      discard pushRoot(rt, cv)
      o = objSet(rt, o, r.cols[i], cv)
      discard popRoot(rt)
      discard pushRoot(rt, o)
      inc depth
    arrayPush(rows, o)
    while depth > 0:
      discard popRoot(rt)
      dec depth
  result = newObj(rt)
  var rdepth = 1
  discard pushRoot(rt, result)
  result = objSet(rt, result, "rows", rows)
  discard pushRoot(rt, result)
  inc rdepth
  result = objSet(rt, result, "rowCount", newInt(int64(r.rows.len)))
  discard pushRoot(rt, result)
  inc rdepth
  result = objSet(rt, result, "changes", newInt(r.changes))
  discard pushRoot(rt, result)
  inc rdepth
  if r.hasLastId:
    result = objSet(rt, result, "lastInsertRowId", newInt(r.lastId))
    discard pushRoot(rt, result)
    inc rdepth
  while rdepth > 0:
    discard popRoot(rt)
    dec rdepth
  discard popRoot(rt)

proc closeNative(box: DbBox) =
  case box.dialect
  of ddSqlite:
    if box.sqliteDb != nil:
      discard sqlite3.close(box.sqliteDb)
      box.sqliteDb = nil
  of ddPostgres:
    if box.pgConn != nil:
      pqfinish(box.pgConn)
      box.pgConn = nil

proc beginTx(box: DbBox): tuple[nested: bool, sp: string] =
  ## Opens a transaction (or a savepoint when one is already open).
  ## Raises on failure; txDepth only advances on success.
  let nested = box.txDepth > 0
  let sp = "dfkup_sp_" & $box.txDepth
  discard runDb(box, if nested: "SAVEPOINT " & sp else: "BEGIN", @[],
    "transaction")
  inc box.txDepth
  (nested, sp)

proc endTx(box: DbBox, nested: bool, sp: string, ok: bool): string =
  ## COMMIT/RELEASE on success, ROLLBACK on failure. Returns "" on
  ## success or the error message (callers decide whether it wins:
  ## a rollback error never masks the original rejection).
  result = ""
  try:
    if ok:
      discard runDb(box,
        if nested: "RELEASE SAVEPOINT " & sp else: "COMMIT", @[],
        "transaction")
    elif nested:
      try:
        discard runDb(box, "ROLLBACK TO SAVEPOINT " & sp, @[],
          "transaction")
      except CatchableError:
        discard
      try:
        discard runDb(box, "RELEASE SAVEPOINT " & sp, @[], "transaction")
      except CatchableError:
        discard
    else:
      discard runDb(box, "ROLLBACK", @[], "transaction")
  except CatchableError as e:
    result = e.msg
  dec box.txDepth
  if box.txDepth < 0:
    box.txDepth = 0

proc closeBox(box: DbBox) =
  ## Idempotent close; rolls back any dangling transaction first.
  if box.closed:
    return
  if box.txDepth > 0:
    try:
      discard runDb(box, "ROLLBACK", @[], "close")
    except CatchableError:
      discard
    box.txDepth = 0
  closeNative(box)
  box.closed = true

proc openBox(p: VmProcess, rt: Runtime, spec: Value,
    fname: string): DbBox =
  ## Opens the native connection. Raises on bad specs or failures.
  let (dialect, path, conninfo) = parseSpec(rt, spec)
  result = DbBox(p: p, rt: rt, dialect: dialect)
  case dialect
  of ddSqlite:
    result.dialectName = "sqlite"
    var db: PSqlite3 = nil
    let rc = sqlite3.open(path.cstring, db)
    if rc != SQLITE_OK or db == nil:
      raise dbErr(
        fname & ": could not open sqlite database \"" & path & "\"")
    result.sqliteDb = db
  of ddPostgres:
    result.dialectName = "postgres"
    let conn = pqconnectdb(conninfo.cstring)
    if conn == nil:
      raise dbErr(fname & ": postgres connect failed (out of memory?)")
    if pqstatus(conn) != CONNECTION_OK:
      var msg = ""
      try:
        msg = ($pqerrorMessage(conn)).strip()
      except CatchableError:
        discard
      pqfinish(conn)
      if msg.len == 0:
        msg = "connection refused"
      raise dbErr(fname & ": postgres connect failed: " & msg)
    result.pgConn = conn

# ------------------------------------------------------------ ORM wrapper --
# dfkup source, compiled into a side module at init (libllm drivers
# precedent). Method-style terminals on builders/models/instances are
# fields holding named-inner-fn closures installed by factories;
# database-level fns are top-level so `s.table(...)` etc. resolve by
# UFCS. Anonymous fn literals are avoided (factory pattern instead).

const OrmSrc* = """
import "std/strings"
import "std/sequtils"

fn __dbIdent(name: string): string =
  if len(name) == 0:
    __dbFail("db: identifier must not be empty")
  var out = "\""
  var i = 0
  while i < len(name):
    let c = name[i]
    if c == "\"":
      out = out & "\"\""
    else:
      out = out & c
    i = i + 1
  return out & "\""

fn __dbPlaceholder(dialect: string, n: int): string =
  if dialect == "postgres":
    return "$" & $n
  return "?"

fn __dbOpSql(op: string): string =
  if op == "eq": return "="
  if op == "ne": return "<>"
  if op == "gt": return ">"
  if op == "gte": return ">="
  if op == "lt": return "<"
  if op == "lte": return "<="
  if op == "like": return "LIKE"
  if op == "ilike": return "LIKE"
  return ""

fn __dbCompileCond(dialect: string, col: string, cond, params): string =
  let c = __dbIdent(col)
  if cond == nil:
    return c & " IS NULL"
  if not __dbIsObject(cond):
    add(params, cond)
    return c & " = " & __dbPlaceholder(dialect, len(params))
  let keys = __dbObjKeys(cond)
  if len(keys) == 0:
    __dbFail("db.table: empty operator object for `" & col & "`")
  var parts = ""
  var i = 0
  while i < len(keys):
    let op = keys[i]
    let v = __dbObjGet(cond, op)
    var frag = ""
    if op == "in" or op == "notIn":
      if not __dbIsArray(v) or len(v) == 0:
        __dbFail("db.table: `" & op & "` needs a non-empty array")
      if len(v) == 1:
        add(params, v[0])
        if op == "in":
          frag = c & " IN (" & __dbPlaceholder(dialect, len(params)) & ")"
        else:
          frag = c & " NOT IN (" & __dbPlaceholder(dialect, len(params)) & ")"
      else:
        var ors = ""
        var j = 0
        while j < len(v):
          add(params, v[j])
          if j > 0:
            ors = ors & " OR "
          ors = ors & c & " = " & __dbPlaceholder(dialect, len(params))
          j = j + 1
        if op == "in":
          frag = "(" & ors & ")"
        else:
          frag = "NOT (" & ors & ")"
    elif op == "eq" and v == nil:
      frag = c & " IS NULL"
    elif op == "ne" and v == nil:
      frag = c & " IS NOT NULL"
    else:
      let sqlOp = __dbOpSql(op)
      if len(sqlOp) == 0:
        __dbFail("db.table: unknown operator `" & op & "` (eq, ne, gt, gte, lt, lte, like, ilike, in, notIn)")
      add(params, v)
      frag = c & " " & sqlOp & " " & __dbPlaceholder(dialect, len(params))
    if i > 0:
      parts = parts & " AND "
    parts = parts & frag
    i = i + 1
  return parts

fn __dbWhereClause(b: DbBuilder, dialect: string, params): string =
  var frags = ""
  var first = true
  var wi = 0
  while wi < len(b.wheres):
    let w = b.wheres[wi]
    var frag = ""
    if __dbObjHas(w, "raw"):
      let ps = __dbObjGet(w, "params")
      var pi = 0
      while pi < len(ps):
        add(params, ps[pi])
        pi = pi + 1
      frag = "(" & __dbObjGet(w, "raw") & ")"
    else:
      let obj = __dbObjGet(w, "obj")
      let keys = __dbObjKeys(obj)
      var ki = 0
      while ki < len(keys):
        let k = keys[ki]
        let cf = __dbCompileCond(dialect, k, __dbObjGet(obj, k), params)
        if len(frag) > 0:
          frag = frag & " AND "
        frag = frag & cf
        ki = ki + 1
    if len(frag) > 0:
      if not first:
        frags = frags & " AND "
      frags = frags & frag
      first = false
    wi = wi + 1
  if len(frags) == 0:
    return ""
  return " WHERE " & frags

fn __dbBuilderToSQL(b: DbBuilder, dialectIn: string): any =
  var dialect = dialectIn
  if len(dialect) == 0:
    dialect = __dbDialect(b.db)
  var params = []
  let t = __dbIdent(b.table)
  if b.kind == "insert":
    let rows = b.values
    let cols = __dbObjKeys(rows[0])
    if len(cols) == 0:
      __dbFail("db.table.insert: row must not be empty")
    var colSql = ""
    var ci0 = 0
    while ci0 < len(cols):
      if ci0 > 0:
        colSql = colSql & ", "
      colSql = colSql & __dbIdent(cols[ci0])
      ci0 = ci0 + 1
    var groups = ""
    var r = 0
    while r < len(rows):
      if r > 0:
        groups = groups & ", "
      groups = groups & "("
      var ci = 0
      while ci < len(cols):
        let cn = cols[ci]
        if not __dbObjHas(rows[r], cn):
          __dbFail("db.table.insert: row " & $r & " misses `" & cn & "`")
        add(params, __dbObjGet(rows[r], cn))
        if ci > 0:
          groups = groups & ", "
        groups = groups & __dbPlaceholder(dialect, len(params))
        ci = ci + 1
      groups = groups & ")"
      r = r + 1
    return {text: "INSERT INTO " & t & " (" & colSql & ") VALUES " & groups, params: params}
  if b.kind == "update":
    let patch = b.values
    let keys = __dbObjKeys(patch)
    if len(keys) == 0:
      __dbFail("db.table.update: patch must not be empty")
    var sets = ""
    var si = 0
    while si < len(keys):
      let k = keys[si]
      add(params, __dbObjGet(patch, k))
      if si > 0:
        sets = sets & ", "
      sets = sets & __dbIdent(k) & " = " & __dbPlaceholder(dialect, len(params))
      si = si + 1
    return {text: "UPDATE " & t & " SET " & sets & __dbWhereClause(b, dialect, params), params: params}
  if b.kind == "delete":
    let wc = __dbWhereClause(b, dialect, params)
    if len(wc) == 0:
      __dbFail("db.table.delete: refusing to delete without WHERE (use a raw exec for full-table deletes)")
    return {text: "DELETE FROM " & t & wc, params: params}
  var sel = "*"
  if not (len(b.cols) == 1 and b.cols[0] == "*"):
    sel = ""
    var ci = 0
    while ci < len(b.cols):
      if ci > 0:
        sel = sel & ", "
      let quoted = __dbIdent(b.cols[ci])
      sel = sel & quoted
      ci = ci + 1
  var sql = "SELECT " & sel & " FROM " & t
  var ji = 0
  while ji < len(b.joins):
    let j = b.joins[ji]
    sql = sql & " " & toUpper(__dbObjGet(j, "kind")) & " JOIN " & __dbIdent(__dbObjGet(j, "table")) & " ON " & __dbObjGet(j, "on")
    ji = ji + 1
  sql = sql & __dbWhereClause(b, dialect, params)
  if len(b.orders) > 0:
    sql = sql & " ORDER BY "
    var oi = 0
    while oi < len(b.orders):
      let o = b.orders[oi]
      if oi > 0:
        sql = sql & ", "
      sql = sql & __dbIdent(__dbObjGet(o, "col")) & " " & toUpper(__dbObjGet(o, "dir"))
      oi = oi + 1
  if b.limitN >= 0:
    sql = sql & " LIMIT " & $b.limitN
  if b.offsetN >= 0:
    sql = sql & " OFFSET " & $b.offsetN
  return {text: sql, params: params}

fn __dbSingular(table: string): string =
  if len(table) > 1 and table[len(table) - 1] == "s":
    var out = ""
    var i = 0
    while i < len(table) - 1:
      out = out & table[i]
      i = i + 1
    return out
  return table

fn __dbColumnDDL(dialect: string, name: string, def): string =
  if not __dbIsObject(def):
    __dbFail("db.defineModel: type mismatch parameter: `columns." & name & "`. Got `" & __dbTypeName(def) & "`, expected `object`")
  let ty = __dbObjGet(def, "type")
  if ty != "integer" and ty != "real" and ty != "text" and ty != "blob" and ty != "boolean" and ty != "datetime":
    __dbFail("db.defineModel: unknown type `" & $ty & "` for `" & name & "` (integer, real, text, blob, boolean, datetime)")
  var sqlType = ""
  if ty == "boolean":
    if dialect == "postgres":
      sqlType = "BOOLEAN"
    else:
      sqlType = "INTEGER"
    return __dbColumnDDLFinish(dialect, name, def, sqlType)
  if ty == "datetime":
    if dialect == "postgres":
      sqlType = "TIMESTAMPTZ"
    else:
      sqlType = "TEXT"
    return __dbColumnDDLFinish(dialect, name, def, sqlType)
  if ty == "real":
    if dialect == "postgres":
      sqlType = "DOUBLE PRECISION"
    else:
      sqlType = "REAL"
    return __dbColumnDDLFinish(dialect, name, def, sqlType)
  if ty == "blob":
    if dialect == "postgres":
      sqlType = "BYTEA"
    else:
      sqlType = "BLOB"
    return __dbColumnDDLFinish(dialect, name, def, sqlType)
  if ty == "integer":
    sqlType = "INTEGER"
  else:
    sqlType = "TEXT"
  return __dbColumnDDLFinish(dialect, name, def, sqlType)

fn __dbColumnDDLFinish(dialect: string, name: string, def, sqlType: string): string =
  if __dbObjGet(def, "autoIncrement") == true:
    if dialect == "postgres":
      return __dbIdent(name) & " SERIAL PRIMARY KEY"
    return __dbIdent(name) & " INTEGER PRIMARY KEY"
  var frag = __dbIdent(name) & " " & sqlType
  if __dbObjGet(def, "primaryKey") == true:
    frag = frag & " PRIMARY KEY"
  if __dbObjGet(def, "notNull") == true:
    frag = frag & " NOT NULL"
  if __dbObjGet(def, "unique") == true:
    frag = frag & " UNIQUE"
  if __dbObjHas(def, "default"):
    let dv = __dbObjGet(def, "default")
    if dv == nil:
      frag = frag & " DEFAULT NULL"
    elif __dbIsBool(dv):
      if dialect == "postgres":
        if dv:
          frag = frag & " DEFAULT TRUE"
        else:
          frag = frag & " DEFAULT FALSE"
      else:
        if dv:
          frag = frag & " DEFAULT 1"
        else:
          frag = frag & " DEFAULT 0"
    elif __dbIsNumber(dv):
      frag = frag & " DEFAULT " & $dv
    elif __dbIsString(dv):
      var esc = ""
      var i = 0
      while i < len(dv):
        let c = dv[i]
        if c == "'":
          esc = esc & "''"
        else:
          esc = esc & c
        i = i + 1
      frag = frag & " DEFAULT '" & esc & "'"
    else:
      __dbFail("db.defineModel: bad default for `" & name & "`")
  return frag

fn __dbMakeBuilder(db: pointer, table: string): DbBuilder =
  return DbBuilder(db: db, table: table, kind: "select", cols: ["*"], wheres: [], orders: [], limitN: -1, offsetN: -1, joins: [], values: nil)

fn where*(b: DbBuilder, cond: any, params: array[any] = []): DbBuilder =
  if __dbIsString(cond):
    if not __dbIsArray(params):
      __dbFail("db.table.where: type mismatch parameter: `params`. Got `" & __dbTypeName(params) & "`, expected `array`")
    var w = __dbNewObj()
    w = __dbObjSet(w, "raw", cond)
    w = __dbObjSet(w, "params", params)
    add(b.wheres, w)
    return b
  if not __dbIsObject(cond):
    __dbFail("db.table.where: type mismatch parameter: `cond`. Got `" & __dbTypeName(cond) & "`, expected `object`")
  var w2 = __dbNewObj()
  w2 = __dbObjSet(w2, "obj", cond)
  add(b.wheres, w2)
  return b

fn select*(b: DbBuilder, cols): DbBuilder =
  if cols == nil:
    b.cols = ["*"]
  elif __dbIsArray(cols):
    if len(cols) == 0:
      __dbFail("db.table.select: needs at least one column")
    b.cols = cols
  elif __dbIsString(cols):
    b.cols = [cols]
  else:
    __dbFail("db.table.select: type mismatch parameter: `cols`. Got `" & __dbTypeName(cols) & "`, expected `array` or `string`")
  b.kind = "select"
  return b

fn orderBy*(b: DbBuilder, col: string, dir: string = "asc"): DbBuilder =
  var d = dir
  if len(d) == 0:
    d = "asc"
  if d != "asc" and d != "desc":
    __dbFail("db.table.orderBy: dir must be \"asc\" or \"desc\", got \"" & d & "\"")
  var o = __dbNewObj()
  o = __dbObjSet(o, "col", col)
  o = __dbObjSet(o, "dir", d)
  add(b.orders, o)
  return b

fn limit*(b: DbBuilder, n): DbBuilder =
  if not __dbIsInt(n) or n < 0:
    __dbFail("db.table.limit: type mismatch parameter: `n`. Got `" & __dbTypeName(n) & "`, expected non-negative `integer`")
  b.limitN = n
  return b

fn offset*(b: DbBuilder, n): DbBuilder =
  if not __dbIsInt(n) or n < 0:
    __dbFail("db.table.offset: type mismatch parameter: `n`. Got `" & __dbTypeName(n) & "`, expected non-negative `integer`")
  b.offsetN = n
  return b

fn join*(b: DbBuilder, kind: string, table: string, on: string): DbBuilder =
  if kind != "inner" and kind != "left" and kind != "right":
    __dbFail("db.table.join: kind must be inner, left or right, got \"" & kind & "\"")
  var j = __dbNewObj()
  j = __dbObjSet(j, "kind", kind)
  j = __dbObjSet(j, "table", table)
  j = __dbObjSet(j, "on", on)
  add(b.joins, j)
  return b

fn insert*(b: DbBuilder, row): DbBuilder =
  var rows = row
  if not __dbIsArray(rows):
    rows = [row]
  if len(rows) == 0:
    __dbFail("db.table.insert: needs at least one row")
  var i = 0
  while i < len(rows):
    if not __dbIsObject(rows[i]):
      __dbFail("db.table.insert: type mismatch parameter: `row`. Got `" & __dbTypeName(rows[i]) & "`, expected `object`")
    i = i + 1
  b.kind = "insert"
  b.values = rows
  return b

fn update*(b: DbBuilder, patch): DbBuilder =
  if not __dbIsObject(patch):
    __dbFail("db.table.update: type mismatch parameter: `patch`. Got `" & __dbTypeName(patch) & "`, expected `object`")
  b.kind = "update"
  b.values = patch
  return b

fn delete*(b: DbBuilder): DbBuilder =
  b.kind = "delete"
  return b

fn toSQL*(b: DbBuilder, dialect: string = ""): any =
  return __dbBuilderToSQL(b, dialect)

fn allSync*(b: DbBuilder): any =
  let q = __dbBuilderToSQL(b, "")
  let r = __dbQuerySync(b.db, q.text, q.params)
  return r.rows

fn firstSync*(b: DbBuilder): any =
  b.limitN = 1
  let q = __dbBuilderToSQL(b, "")
  let r = __dbQuerySync(b.db, q.text, q.params)
  if len(r.rows) == 0:
    return nil
  return r.rows[0]

fn runSync*(b: DbBuilder): any =
  if b.kind == "select":
    __dbFail("db.table.runSync: no write staged (insert/update/delete first, or use allSync() for reads)")
  let q = __dbBuilderToSQL(b, "")
  return __dbExecSync(b.db, q.text, q.params)

async func all*(b: DbBuilder): any =
  let q = __dbBuilderToSQL(b, "")
  let r = __dbQuerySync(b.db, q.text, q.params)
  return r.rows

async func first*(b: DbBuilder): any =
  b.limitN = 1
  let q = __dbBuilderToSQL(b, "")
  let r = __dbQuerySync(b.db, q.text, q.params)
  if len(r.rows) == 0:
    return nil
  return r.rows[0]

async func run*(b: DbBuilder): any =
  if b.kind == "select":
    __dbFail("db.table.run: no write staged (insert/update/delete first, or use all() for reads)")
  let q = __dbBuilderToSQL(b, "")
  return __dbExecSync(b.db, q.text, q.params)

fn __dbMakeGetter(inst, rel): any =
  async fn getterImpl(): any =
    let other = __dbObjGet(rel, "model")
    let otherDb = __dbObjGet(other, "db")
    if __dbObjGet(rel, "kind") == "many":
      let m = inst.__dbModel
      let pk = __dbObjGet(m, "pk")
      let fk = __dbObjGet(rel, "fk")
      var eq = __dbNewObj()
      eq = __dbObjSet(eq, fk, __dbObjGet(inst, pk))
      let bb = __dbMakeBuilder(otherDb, __dbObjGet(other, "table"))
      discard bb.where(eq)
      let q = __dbBuilderToSQL(bb, "")
      let r = __dbQuerySync(otherDb, q.text, q.params)
      var out = []
      var i = 0
      while i < len(r.rows):
        add(out, __dbWrapInstance(other, r.rows[i]))
        i = i + 1
      return out
    let fk2 = __dbObjGet(rel, "fk")
    let pk2 = __dbObjGet(other, "pk")
    var eq2 = __dbNewObj()
    eq2 = __dbObjSet(eq2, pk2, __dbObjGet(inst, fk2))
    let bb2 = __dbMakeBuilder(otherDb, __dbObjGet(other, "table"))
    discard bb2.where(eq2)
    let q2 = __dbBuilderToSQL(bb2, "")
    let r2 = __dbQuerySync(otherDb, q2.text, q2.params)
    if len(r2.rows) == 0:
      return nil
    return __dbWrapInstance(other, r2.rows[0])
  return getterImpl

fn __dbWrapInstance(m: DbModel, row): any =
  var inst = row
  inst.__dbModel = m
  async fn saveImpl(): any =
    let pk = m.pk
    var patch = __dbNewObj()
    let keys = __dbObjKeys(inst)
    var i = 0
    while i < len(keys):
      let k = keys[i]
      if k != pk and not startsWith(k, "__db"):
        let v = __dbObjGet(inst, k)
        if not __dbIsFunction(v):
          patch = __dbObjSet(patch, k, v)
      i = i + 1
    var eq = __dbNewObj()
    eq = __dbObjSet(eq, pk, __dbObjGet(inst, pk))
    let bb = __dbMakeBuilder(m.db, m.table)
    discard bb.where(eq)
    discard bb.update(patch)
    let q = __dbBuilderToSQL(bb, "")
    return __dbExecSync(m.db, q.text, q.params)
  inst.save = saveImpl
  async fn removeImpl(): any =
    let pk = m.pk
    var eq = __dbNewObj()
    eq = __dbObjSet(eq, pk, __dbObjGet(inst, pk))
    let bb = __dbMakeBuilder(m.db, m.table)
    discard bb.where(eq)
    discard bb.delete()
    let q = __dbBuilderToSQL(bb, "")
    return __dbExecSync(m.db, q.text, q.params)
  inst.remove = removeImpl
  var ri = 0
  while ri < len(m.relations):
    let rel = m.relations[ri]
    inst = __dbObjSet(inst, __dbObjGet(rel, "getter"), __dbMakeGetter(inst, rel))
    ri = ri + 1
  return inst

fn __dbModelCreateTableSQL(m: DbModel): string =
  let dialect = __dbDialect(m.db)
  var frags = ""
  let colNames = __dbObjKeys(m.columns)
  var ci = 0
  while ci < len(colNames):
    if ci > 0:
      frags = frags & ", "
    frags = frags & __dbColumnDDL(dialect, colNames[ci], __dbObjGet(m.columns, colNames[ci]))
    ci = ci + 1
  return "CREATE TABLE IF NOT EXISTS " & __dbIdent(m.table) & " (" & frags & ")"

fn createTableSync*(m: DbModel): any =
  let sql = __dbModelCreateTableSQL(m)
  return __dbExecSync(m.db, sql, [])

async func createTable*(m: DbModel): any =
  return createTableSync(m)

fn createSync*(m: DbModel, data): any =
  if not __dbIsObject(data):
    __dbFail("db.create: type mismatch parameter: `data`. Got `" & __dbTypeName(data) & "`, expected `object`")
  let bb = __dbMakeBuilder(m.db, m.table)
  discard bb.insert(data)
  let q = __dbBuilderToSQL(bb, "")
  let r = __dbExecSync(m.db, q.text, q.params)
  var out = data
  if not __dbObjHas(out, m.pk):
    let lid = __dbObjGet(r, "lastInsertRowId")
    if lid != nil:
      out = __dbObjSet(out, m.pk, lid)
  return __dbWrapInstance(m, out)

async func create*(m: DbModel, data): any =
  return createSync(m, data)

fn findSync*(m: DbModel, id): any =
  var eq = __dbNewObj()
  eq = __dbObjSet(eq, m.pk, id)
  let bb = __dbMakeBuilder(m.db, m.table)
  discard bb.where(eq)
  bb.limitN = 1
  let q = __dbBuilderToSQL(bb, "")
  let r = __dbQuerySync(m.db, q.text, q.params)
  if len(r.rows) == 0:
    return nil
  return __dbWrapInstance(m, r.rows[0])

async func find*(m: DbModel, id): any =
  return findSync(m, id)

fn allSync*(m: DbModel): any =
  let bb = __dbMakeBuilder(m.db, m.table)
  let q = __dbBuilderToSQL(bb, "")
  let r = __dbQuerySync(m.db, q.text, q.params)
  var out = []
  var ai = 0
  while ai < len(r.rows):
    add(out, __dbWrapInstance(m, r.rows[ai]))
    ai = ai + 1
  return out

async func all*(m: DbModel): any =
  return allSync(m)

fn firstSync*(m: DbModel): any =
  let bb = __dbMakeBuilder(m.db, m.table)
  bb.limitN = 1
  let q = __dbBuilderToSQL(bb, "")
  let r = __dbQuerySync(m.db, q.text, q.params)
  if len(r.rows) == 0:
    return nil
  return __dbWrapInstance(m, r.rows[0])

async func first*(m: DbModel): any =
  return firstSync(m)

fn where*(m: DbModel, cond: any, params: array[any] = []): DbModelWhere =
  return DbModelWhere(model: m, cond: cond, params: params)

fn get*(m: DbModel): DbBuilder =
  return __dbMakeBuilder(m.db, m.table)

fn firstSync*(w: DbModelWhere): any =
  let bb = __dbMakeBuilder(w.model.db, w.model.table)
  discard bb.where(w.cond, w.params)
  bb.limitN = 1
  let q = __dbBuilderToSQL(bb, "")
  let r = __dbQuerySync(w.model.db, q.text, q.params)
  if len(r.rows) == 0:
    return nil
  return __dbWrapInstance(w.model, r.rows[0])

async func first*(w: DbModelWhere): any =
  return firstSync(w)

fn allSync*(w: DbModelWhere): any =
  let bb = __dbMakeBuilder(w.model.db, w.model.table)
  discard bb.where(w.cond, w.params)
  let q = __dbBuilderToSQL(bb, "")
  let r = __dbQuerySync(w.model.db, q.text, q.params)
  var out = []
  var ai = 0
  while ai < len(r.rows):
    add(out, __dbWrapInstance(w.model, r.rows[ai]))
    ai = ai + 1
  return out

async func all*(w: DbModelWhere): any =
  return allSync(w)

fn hasMany*(m: DbModel, other: DbModel, opts = nil): DbModel =
  var fk = __dbSingular(m.table) & "_id"
  if opts != nil and __dbIsObject(opts) and __dbObjHas(opts, "foreignKey"):
    fk = __dbObjGet(opts, "foreignKey")
  let getter = "get" & capitalize(other.table)
  var rel = __dbNewObj()
  rel = __dbObjSet(rel, "kind", "many")
  rel = __dbObjSet(rel, "name", other.name)
  rel = __dbObjSet(rel, "model", other)
  rel = __dbObjSet(rel, "fk", fk)
  rel = __dbObjSet(rel, "getter", getter)
  add(m.relations, rel)
  return m

fn belongsTo*(m: DbModel, other: DbModel, opts = nil): DbModel =
  var fk = __dbSingular(other.table) & "_id"
  if opts != nil and __dbIsObject(opts) and __dbObjHas(opts, "foreignKey"):
    fk = __dbObjGet(opts, "foreignKey")
  let getter = "get" & other.name
  var rel = __dbNewObj()
  rel = __dbObjSet(rel, "kind", "one")
  rel = __dbObjSet(rel, "name", other.name)
  rel = __dbObjSet(rel, "model", other)
  rel = __dbObjSet(rel, "fk", fk)
  rel = __dbObjSet(rel, "getter", getter)
  add(m.relations, rel)
  return m

fn defineModel*(db: pointer, name: string, opts): DbModel =
  if not __dbIsObject(opts):
    __dbFail("db.defineModel: type mismatch parameter: `opts`. Got `" & __dbTypeName(opts) & "`, expected `object`")
  let columns = __dbObjGet(opts, "columns")
  if not __dbIsObject(columns):
    __dbFail("db.defineModel: type mismatch parameter: `opts.columns`. Got `" & __dbTypeName(columns) & "`, expected `object`")
  var table = name
  if __dbObjHas(opts, "table"):
    table = __dbObjGet(opts, "table")
  if not __dbIsString(table):
    __dbFail("db.defineModel: type mismatch parameter: `opts.table`. Got `" & __dbTypeName(table) & "`, expected `string`")
  let colNames = __dbObjKeys(columns)
  var pk = ""
  var i = 0
  while i < len(colNames):
    let cdef = __dbObjGet(columns, colNames[i])
    if __dbIsObject(cdef) and __dbObjGet(cdef, "primaryKey") == true:
      pk = colNames[i]
      break
    i = i + 1
  if len(pk) == 0:
    __dbFail("db.defineModel: `" & name & "` needs a primaryKey column")
  let dialect = __dbDialect(db)
  var vi = 0
  while vi < len(colNames):
    discard __dbColumnDDL(dialect, colNames[vi], __dbObjGet(columns, colNames[vi]))
    vi = vi + 1
  return DbModel(name: name, table: table, columns: columns, pk: pk, db: db, relations: [])

async func connect*(spec): pointer =
  return __dbConnectSync(spec)

fn connectSync*(spec): pointer =
  return __dbConnectSync(spec)

fn table*(db: pointer, name: string): DbBuilder =
  return __dbMakeBuilder(db, name)

async func query*(db: pointer, text: string, params: array[any] = []): any =
  return __dbQuerySync(db, text, params)

async func exec*(db: pointer, text: string, params: array[any] = []): any =
  return __dbExecSync(db, text, params)

fn querySync*(db: pointer, text: string, params: array[any] = []): any =
  return __dbQuerySync(db, text, params)

fn execSync*(db: pointer, text: string, params: array[any] = []): any =
  return __dbExecSync(db, text, params)

async func close*(db: pointer): bool =
  __dbClose(db)
  return true

fn __dbMigrateSyncImpl(db: pointer, migrations): any =
  if not __dbIsArray(migrations):
    __dbFail("db.migrate: type mismatch parameter: `migrations`. Got `" & __dbTypeName(migrations) & "`, expected `array`")
  discard __dbExecSync(db, "CREATE TABLE IF NOT EXISTS _dfkup_migrations (version INTEGER PRIMARY KEY)", [])
  let r = __dbQuerySync(db, "SELECT version FROM _dfkup_migrations", [])
  var done = []
  var i = 0
  while i < len(r.rows):
    add(done, r.rows[i].version)
    i = i + 1
  var ordered = []
  var mi = 0
  while mi < len(migrations):
    add(ordered, migrations[mi])
    mi = mi + 1
  var a = 1
  while a < len(ordered):
    let cur = ordered[a]
    var bIdx = a - 1
    while bIdx >= 0 and __dbObjGet(ordered[bIdx], "version") > __dbObjGet(cur, "version"):
      ordered[bIdx + 1] = ordered[bIdx]
      bIdx = bIdx - 1
    ordered[bIdx + 1] = cur
    a = a + 1
  var applied = []
  var k = 0
  while k < len(ordered):
    let mig = ordered[k]
    let ver = __dbObjGet(mig, "version")
    if not __dbIsInt(ver) or ver < 1:
      __dbFail("db.migrate: bad version `" & $ver & "`")
    var seen = false
    var di = 0
    while di < len(done):
      if done[di] == ver:
        seen = true
      di = di + 1
    if not seen:
      let up = __dbObjGet(mig, "up")
      var steps = up
      if not __dbIsArray(steps):
        steps = [up]
      var si = 0
      while si < len(steps):
        discard __dbExecSync(db, steps[si], [])
        si = si + 1
      discard __dbExecSync(db, "INSERT INTO _dfkup_migrations (version) VALUES (" & __dbPlaceholder(__dbDialect(db), 1) & ")", [ver])
      add(applied, ver)
    k = k + 1
  return applied

fn migrateSync*(db: pointer, migrations): any =
  return __dbMigrateSyncImpl(db, migrations)

async func migrate*(db: pointer, migrations): any =
  return __dbMigrateSyncImpl(db, migrations)
"""

proc initDb*(script: Script, module: Module, p: VmProcess) =
  block:
    let sysMod = module.systemModule()
    let ptrTarget = if sysMod != nil: sysMod.sym("pointer") else: nil
    discard newPointerType(module, "DbHandle", ptrTarget)
  let handleTy = module.sym"DbHandle"

  # ORM object types live on the db module itself (single creation
  # site, exported): declaring them in the wrapper side module
  # breaks nominal identity across the merge (param types and
  # return types end up as distinct syms, so overload scoring
  # rejects exact matches).
  block:
    let sysMod = module.systemModule()
    proc tyOf(name: string): Sym =
      result = module.sym(name)
      if result == nil and sysMod != nil:
        result = sysMod.sym(name)
    let ptrTy = tyOf("pointer")
    let strTy = tyOf("string")
    let intTy = tyOf("int")
    let arrTy = tyOf("array")
    let anyTy = tyOf("any")
    let arrAnyTy = if arrTy != nil and anyTy != nil:
      instantiateType(arrTy, @[anyTy]) else: anyTy
    discard newObjectType(module, "DbBuilder", @[
      ("db", ptrTy), ("table", strTy), ("kind", strTy),
      ("cols", arrAnyTy), ("wheres", arrAnyTy), ("orders", arrAnyTy),
      ("limitN", intTy), ("offsetN", intTy), ("joins", arrAnyTy),
      ("values", anyTy)])
    let modelTy = newObjectType(module, "DbModel", @[
      ("name", strTy), ("table", strTy), ("columns", anyTy),
      ("pk", strTy), ("db", ptrTy), ("relations", arrAnyTy)])
    discard newObjectType(module, "DbModelWhere", @[
      ("model", modelTy), ("cond", anyTy), ("params", arrAnyTy)])

  add("__dbConnectSync", @[paramDef("spec", ttyAny)],
    ttyPointer, returnTySym = handleTy,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = openBox(p, rt, args[0], "connectSync")
      box.handle = p.wrapForeign(rt, box)
      box.handle)

  add("__dbQuerySync", @[paramDef("db", ttyPointer),
      paramDef("text", ttyString), paramDef("params", ttyAny)],
    ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getDb(rt, args[0])
      let ps = if argc > 2: toParams(args[2], "querySync") else: @[]
      resultToValue(rt, runDb(box, strVal(args[1]), ps, "querySync")))

  add("__dbExecSync", @[paramDef("db", ttyPointer),
      paramDef("text", ttyString), paramDef("params", ttyAny)],
    ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getDb(rt, args[0])
      let ps = if argc > 2: toParams(args[2], "execSync") else: @[]
      resultToValue(rt, runDb(box, strVal(args[1]), ps, "execSync")))

  add("__dbClose", @[paramDef("db", ttyPointer)], ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      closeBox(p.getDb(rt, args[0]))
      emptyValue())

  add("__dbDialect", @[paramDef("db", ttyPointer)], ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getDb(rt, args[0]).dialectName))

  add("__dbFail", @[paramDef("msg", ttyString)], ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      raise dbErr(strVal(args[0])))

  add("__dbTypeName", @[paramDef("v", ttyAny)], ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, dbTypeName(args[0])))

  add("__dbIsObject", @[paramDef("v", ttyAny)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isObjectVal(args[0])))

  add("__dbIsArray", @[paramDef("v", ttyAny)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isArrayVal(args[0])))

  add("__dbIsString", @[paramDef("v", ttyAny)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isStringVal(args[0])))

  add("__dbIsNumber", @[paramDef("v", ttyAny)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isNumberVal(args[0])))

  add("__dbIsBool", @[paramDef("v", ttyAny)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isBoolVal(args[0])))

  add("__dbIsInt", @[paramDef("v", ttyAny)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      var ok = false
      if isNumberVal(args[0]):
        let f = floatVal64(args[0])
        ok = f == trunc(f) and f >= float64(low(int64)) and
          f < float64(high(int64))
      newBool(ok))

  add("__dbIsFunction", @[paramDef("v", ttyAny)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isFunctionVal(args[0])))

  add("__dbNewObj", @[], ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newObj(rt))

  add("__dbObjKeys", @[paramDef("obj", ttyAny)], ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newArr(rt)
      discard pushRoot(rt, result)
      if isObjectVal(args[0]):
        for k in objKeys(rt, args[0]):
          let sv = newStr(rt, k)
          discard pushRoot(rt, sv)
          arrayPush(result, sv)
          discard popRoot(rt)
      discard popRoot(rt))

  add("__dbObjGet", @[paramDef("obj", ttyAny),
      paramDef("key", ttyString)], ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      if isObjectVal(args[0]):
        let (v, found) = objGet(rt, args[0], strVal(args[1]))
        if found:
          return v
      valuebridge.newNil())

  add("__dbObjHas", @[paramDef("obj", ttyAny),
      paramDef("key", ttyString)], ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isObjectVal(args[0]) and
        objHasKey(rt, args[0], strVal(args[1]))))

  add("__dbObjSet", @[paramDef("obj", ttyAny),
      paramDef("key", ttyString), paramDef("val", ttyAny)], ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      if not isObjectVal(args[0]):
        raise dbErr("__dbObjSet: expected an object, got " &
          dbTypeName(args[0]))
      objSet(rt, args[0], strVal(args[1]), args[2]))

  add("transaction", @[paramDef("db", ttyPointer),
      paramDef("fn", ttyProc)], ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getDb(rt, args[0])
      if box.closed:
        raise dbErr("transaction: connection is closed")
      let fn = args[1]
      if not isAsyncFnValue(fn):
        raise dbErr("transaction: fn must be an async function " &
          "(use transactionSync for plain functions)")
      let (nested, sp) = beginTx(box)
      p.rootValue(rt, fn)
      p.rootValue(rt, box.handle)
      let hook: CoroSettleHook = proc (rejected: bool): string =
        endTx(box, nested, sp, not rejected)
      p.newCoroBox(rt, fn, @[box.handle], false, hook))

  add("transactionSync", @[paramDef("db", ttyPointer),
      paramDef("fn", ttyProc)], ttyAny,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let box = p.getDb(rt, args[0])
      if box.closed:
        raise dbErr("transactionSync: connection is closed")
      let fn = args[1]
      if isAsyncFnValue(fn):
        raise dbErr("transactionSync: fn must be a plain function " &
          "(use transaction for async functions)")
      let (nested, sp) = beginTx(box)
      var res: Value
      try:
        res = p.callScript(fn, [box.handle])
      except CatchableError as e:
        discard endTx(box, nested, sp, false)
        raise e
      let err = endTx(box, nested, sp, true)
      if err.len > 0:
        raise dbErr("transactionSync: " & err)
      res)

  block:
    # Compile the ORM wrapper into a side module and merge its
    # exports (connect/table/defineModel/...) into this module.
    var driverProgram: Ast
    parseScript(driverProgram, OrmSrc)
    let driverModule = newModule("dborm", some"dborm.dfkup")
    discard registerModule(script, driverModule)
    let sysMod2 = module.systemModule()
    if sysMod2 != nil:
      driverModule.importModule(sysMod2, "system")
    driverModule.importModule(module, "db")
    let loadedDriver = p.session.compileAndLoadModule(driverModule,
      driverProgram)
    discard p.session.executeModule(loadedDriver)
    discard module.load(driverModule, true)
