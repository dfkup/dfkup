# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/url` - URL parsing and building for dfkup, on top of
# `openparser/path` (the same unified local/network path parser that
# backs `std/path`). URLs cross the host boundary as plain object
# cells: parseUrl returns an object, buildUrl consumes one. Query
# strings decode percent-escapes into an object on parse and
# re-encode on build. Local-path counterpart lives in libpath.nim.

import std/[options, strutils]
import pkg/openparser/path
import pkg/openparser/json
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

# ------------------------------------------------------------ percent utils

proc isHexDigit(c: char): bool {.inline.} =
  (c >= '0' and c <= '9') or (c >= 'A' and c <= 'F') or
    (c >= 'a' and c <= 'f')

proc hexVal(c: char): int {.inline.} =
  if c <= '9': int(c) - int('0')
  elif c <= 'F': int(c) - int('A') + 10
  else: int(c) - int('a') + 10

proc percentEncodeStr(s: string): string =
  ## Percent-encode every byte outside the RFC 3986 unreserved set
  ## (A-Z a-z 0-9 - _ . ~). Space becomes %20, never +.
  result = newStringOfCap(s.len)
  for c in s:
    if (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
        (c >= '0' and c <= '9') or c in {'-', '_', '.', '~'}:
      result.add(c)
    else:
      result.add('%')
      result.add(toHex(ord(c), 2).toUpperAscii())

proc percentDecodeStr(s: string): string =
  ## Decode %XX escapes; a bare % or invalid escape passes through
  ## unchanged. + is a literal plus here (query decoding maps it to
  ## a space separately, see queryDecode).
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '%' and i + 2 < s.len and isHexDigit(s[i + 1]) and
        isHexDigit(s[i + 2]):
      result.add(char(hexVal(s[i + 1]) * 16 + hexVal(s[i + 2])))
      i += 3
    else:
      result.add(s[i])
      inc i

proc queryDecode(s: string): string =
  ## Query-string component decoding: + means space, then %XX.
  percentDecodeStr(s.replace('+', ' '))

# ------------------------------------------------------------ query pairs

type QueryPair = tuple[key: string, val: string]

proc parseQueryPairs(qs: string): seq[QueryPair] =
  ## Split a raw query string (leading ? optional) into decoded
  ## key/value pairs, in order. Pairs without = get an empty value.
  result = @[]
  let body = if qs.startsWith('?'): qs[1 .. ^1] else: qs
  if body.len == 0:
    return
  for pair in body.split('&'):
    if pair.len == 0:
      continue
    let eq = pair.find('=')
    if eq < 0:
      result.add((key: queryDecode(pair), val: ""))
    else:
      result.add((key: queryDecode(pair[0 ..< eq]),
        val: queryDecode(pair[eq + 1 .. ^1])))

proc rawQueryPairs(qs: string): seq[QueryParam] =
  ## Like parseQueryPairs but keeps escapes intact (for joinUrl,
  ## which preserves the reference query verbatim).
  result = @[]
  if qs.len == 0:
    return
  for pair in qs.split('&'):
    if pair.len == 0:
      continue
    let eq = pair.find('=')
    if eq < 0:
      result.add((key: pair, value: ""))
    else:
      result.add((key: pair[0 ..< eq], value: pair[eq + 1 .. ^1]))

proc encodeQueryPairs(pairs: seq[QueryPair]): string =
  var parts: seq[string] = @[]
  for p in pairs:
    parts.add(percentEncodeStr(p.key) & "=" & percentEncodeStr(p.val))
  parts.join("&")

proc pairsToNode(pairs: seq[QueryPair]): JsonNode =
  result = newJObject()
  for p in pairs:
    result[p.key] = newJString(p.val)

proc objPairs(rt: Runtime, obj: Value): seq[QueryPair] =
  ## Object cell -> ordered pairs. Values render as scalars
  ## (strings raw, numbers/bools plain); shape order is kept.
  result = @[]
  if not isObjectVal(obj):
    return
  for key in objKeys(rt, obj):
    let (val, found) = objGetOwn(rt, obj, key)
    if found:
      result.add((key: key, val: displayValue(rt, val)))

# ------------------------------------------------------------ Path helpers

proc parseUrlPath(raw: string): Path =
  ## parsePath that rejects local paths and empty input with a
  ## ValueError naming the offending string. The ws:// and wss://
  ## schemes are mapped onto http:// and https:// for the parser
  ## (openparser/path does not know them) and restored afterwards.
  var toParse = raw
  var schemeOverride = ""
  let lower = raw.toLowerAscii()
  if lower.startsWith("ws://"):
    toParse = "http://" & raw[5 .. ^1]
    schemeOverride = "ws"
  elif lower.startsWith("wss://"):
    toParse = "https://" & raw[6 .. ^1]
    schemeOverride = "wss"
  try:
    result = parsePath(toParse)
  except OpenParserPathError as e:
    raise newException(ValueError, "parseUrl: " & e.msg)
  if result.isLocal:
    raise newException(ValueError, "parseUrl: not a URL: " & raw)
  if schemeOverride.len > 0:
    result.scheme = schemeOverride
    result.kind = pkWeb
    result.raw = raw

proc optStr(o: Option[string]): string {.inline.} =
  if o.isSome: o.get else: ""

proc bracketHost(host: string): string {.inline.} =
  if ':' in host and not host.startsWith('['):
    "[" & host & "]"
  else:
    host

proc serializeUrl(pp: Path): string =
  ## Like openparser's `$` for Path, minus two quirks: the empty
  ## auth openparser stores for mailto must not print a stray @,
  ## and IPv6 hosts need their brackets back.
  result = pp.scheme & ":"
  if pp.kind == pkMail:
    result.add(pp.host)
    return
  result.add("//")
  if pp.auth.isSome and pp.auth.get.user.len > 0:
    result.add(pp.auth.get.user)
    if pp.auth.get.password.isSome:
      result.add(":" & pp.auth.get.password.get)
    result.add('@')
  result.add(bracketHost(pp.host))
  if pp.port.isSome:
    result.add(":" & $pp.port.get)
  result.add(pp.path)
  if pp.query.len > 0:
    var parts: seq[string] = @[]
    for q in pp.query:
      parts.add(q.key & "=" & q.value)
    result.add("?" & parts.join("&"))
  if pp.fragment.isSome:
    result.add("#" & pp.fragment.get)

proc pathToNode(pp: Path): JsonNode =
  ## URL Path -> script object fields. port is 0 when absent (same
  ## convention as std/path pathPort); query keys/values are
  ## percent-decoded; repeated query keys keep the last value.
  result = newJObject()
  result["scheme"] = newJString(pp.scheme)
  result["kind"] = newJString($pp.kind)
  result["user"] = newJString(
    if pp.auth.isSome: pp.auth.get.user else: "")
  result["password"] = newJString(
    if pp.auth.isSome: optStr(pp.auth.get.password) else: "")
  result["host"] = newJString(pp.host)
  result["port"] = newJInt(
    if pp.port.isSome: int64(pp.port.get) else: 0'i64)
  result["path"] = newJString(pp.path)
  var pairs: seq[QueryPair] = @[]
  for q in pp.query:
    pairs.add((key: queryDecode(q.key), val: queryDecode(q.value)))
  result["query"] = pairsToNode(pairs)
  result["fragment"] = newJString(optStr(pp.fragment))
  var segs = newJArray()
  for s in pp.pathSegments:
    segs.add(newJString(s))
  result["segments"] = segs
  result["raw"] = newJString(pp.raw)

proc removeDotSegments(p: string): string =
  ## RFC 3986 section 5.2.4 dot-segment removal over /-separated
  ## segments. Leading ../ of a relative path is preserved.
  let absolute = p.startsWith('/')
  let trailing = p.endsWith('/') or p.endsWith("/.") or p.endsWith("/..")
  var segs: seq[string] = @[]
  for part in p.split('/'):
    if part.len == 0 or part == ".":
      continue
    if part == "..":
      if segs.len > 0 and segs[^1] != "..":
        discard segs.pop()
      elif not absolute:
        segs.add(part)
    else:
      segs.add(part)
  result = (if absolute: "/" else: "") & segs.join("/")
  if result.len == 0:
    result = if absolute: "/" else: "."
  if trailing and not result.endsWith('/'):
    result.add('/')

proc splitSegments(p: string): seq[string] =
  result = @[]
  for part in p.split('/'):
    if part.len > 0:
      result.add(part)

# ------------------------------------------------------------ object fields

proc getStrField(rt: Runtime, obj: Value, name: string): string =
  if isObjectVal(obj):
    let (val, found) = objGetOwn(rt, obj, name)
    if found and isStringVal(val):
      return strVal(val)
  ""

proc getIntField(rt: Runtime, obj: Value, name: string): int64 =
  if isObjectVal(obj):
    let (val, found) = objGetOwn(rt, obj, name)
    if found:
      if isInt32(val):
        return int64(asInt32(val))
      if isDouble(val):
        return int64(asDouble(val))
      if isStringVal(val):
        try:
          return parseBiggestInt(strVal(val).strip())
        except ValueError:
          return 0
  0

proc getQueryField(rt: Runtime, obj: Value): seq[QueryPair] =
  ## The query field may be an object (from parseUrl/queryParse) or
  ## a raw query string; missing means no pairs.
  if isObjectVal(obj):
    let (val, found) = objGetOwn(rt, obj, "query")
    if found:
      if isObjectVal(val):
        return objPairs(rt, val)
      if isStringVal(val):
        return parseQueryPairs(strVal(val))
  @[]

# ------------------------------------------------------------ registration

proc initUrl*(script: Script, module: Module, p: VmProcess) =
  discard p

  add("parseUrl", @[paramDef("s", ttyString)], ttyObject,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, pathToNode(parseUrlPath(strVal(args[0])))))

  add("buildUrl", @[paramDef("u", ttyAny)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let obj = args[0]
      let scheme = getStrField(rt, obj, "scheme").toLowerAscii()
      if scheme.len == 0:
        raise newException(ValueError, "buildUrl: missing scheme")
      let kind = detectKind(scheme)
      let user = getStrField(rt, obj, "user")
      let password = getStrField(rt, obj, "password")
      var pathStr = getStrField(rt, obj, "path")
      if kind != pkMail and pathStr.len > 0 and pathStr[0] != '/':
        pathStr = "/" & pathStr
      var pp = Path(raw: "", kind: kind, isLocal: false)
      pp.scheme = scheme
      if user.len > 0:
        pp.auth = some(AuthInfo(user: user,
          password: if password.len > 0: some(password)
            else: none(string)))
      pp.host = getStrField(rt, obj, "host")
      let port = getIntField(rt, obj, "port")
      pp.port = if port > 0: some(int(port)) else: none(int)
      pp.path = pathStr
      pp.pathSegments = splitSegments(pathStr)
      for pair in getQueryField(rt, obj):
        pp.query.add((key: percentEncodeStr(pair.key),
          value: percentEncodeStr(pair.val)))
      let frag = getStrField(rt, obj, "fragment")
      pp.fragment = if frag.len > 0: some(frag) else: none(string)
      newStr(rt, serializeUrl(pp)))

  add("isUrl", @[paramDef("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      try:
        discard parseUrlPath(strVal(args[0]))
        newBool(true)
      except ValueError:
        newBool(false))

  add("defaultPort", @[paramDef("scheme", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newInt(case strVal(args[0]).toLowerAscii()
        of "http": 80
        of "https": 443
        of "ftp": 21
        of "sftp", "ssh": 22
        of "git": 9418
        else: 0))

  add("queryParse", @[paramDef("s", ttyString)], ttyObject,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      jsonToValue(rt, pairsToNode(parseQueryPairs(strVal(args[0])))))

  add("queryBuild", @[paramDef("obj", ttyAny)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pairs = if isStringVal(args[0]):
          parseQueryPairs(strVal(args[0]))
        else:
          objPairs(rt, args[0])
      newStr(rt, encodeQueryPairs(pairs)))

  add("percentEncode", @[paramDef("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, percentEncodeStr(strVal(args[0]))))

  add("percentDecode", @[paramDef("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, percentDecodeStr(strVal(args[0]))))

  add("joinUrl", @[paramDef("base", ttyString),
      paramDef("rel", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let base = parseUrlPath(strVal(args[0]))
      let rel = strVal(args[1]).strip()
      if rel.startsWith("//"):
        # Scheme-relative reference: inherit the base scheme.
        return newStr(rt,
          serializeUrl(parseUrlPath(base.scheme & ":" & rel)))
      block:
        var absRef = false
        try:
          absRef = not parsePath(rel).isLocal
        except OpenParserPathError:
          absRef = false
        if absRef:
          return newStr(rt, serializeUrl(parseUrlPath(rel)))
      if rel.len == 0:
        var same = base
        same.fragment = none(string)
        return newStr(rt, serializeUrl(same))
      # Split the reference into path / query / fragment parts.
      var rest = rel
      var frag: Option[string] = none(string)
      let hashPos = rest.find('#')
      if hashPos >= 0:
        frag = some(rest[hashPos + 1 .. ^1])
        rest = rest[0 ..< hashPos]
      var relQuery: Option[string] = none(string)
      let qPos = rest.find('?')
      if qPos >= 0:
        relQuery = some(rest[qPos + 1 .. ^1])
        rest = rest[0 ..< qPos]
      var merged = base
      merged.fragment = frag
      if rest.len == 0:
        # Query-only or fragment-only reference: keep base path,
        # inherit base query only when the reference has none.
        if relQuery.isSome:
          merged.query = rawQueryPairs(relQuery.get)
      else:
        if rest.startsWith('/'):
          merged.path = removeDotSegments(rest)
        else:
          var dir = "/"
          if base.path.len > 0:
            let slash = base.path.rfind('/')
            dir = if slash >= 0: base.path[0 .. slash] else: "/"
          merged.path = removeDotSegments(dir & rest)
        merged.query = if relQuery.isSome:
          rawQueryPairs(relQuery.get) else: @[]
      merged.pathSegments = splitSegments(merged.path)
      newStr(rt, serializeUrl(merged)))