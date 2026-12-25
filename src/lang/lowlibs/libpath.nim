# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `std/path` - local path parsing and pure path string operations
## for dfkup. The parsePath/accessor group below is the unified
## local+URL entry point over `openparser/path`, kept for
## compatibility; scripts that want a URL-shaped API (object
## results, percent-encoding, query objects, RFC 3986 joining)
## should use `std/url` (liburl.nim) instead. The string helpers at
## the end (normalizePath, relativePath, pathName, pathDir,
## pathExtOf, isAbsolutePath, splitPath) are pure string ops: no
## filesystem access, which stays in `system`.

import ../transformers
import std/[strutils, options]
import pkg/openparser/path
import pkg/openparser/json
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type PathBox = ref object
  p: ref Path

proc getPath(p: VmProcess, rt: Runtime, v: Value): Path =
  let box = unwrapForeign[PathBox](p, rt, v)
  if box == nil:
    raise newException(ValueError, "expected a path value")
  box.p[]

# ---------------------------------------------------------- string helpers

proc normalizePathStr(p: string): string =
  ## Go filepath.Clean semantics over /-separated paths (backslash
  ## is treated as a separator, like openparser's local parser):
  ## collapse repeated separators and "." segments, resolve ".."
  ## against preceding segments, keep leading ".." on relative
  ## paths, drop ".." at the root of absolute paths. Empty input
  ## and a bare "." both normalize to ".".
  let s = p.replace('\\', '/')
  if s.len == 0:
    return "."
  let absolute = s[0] == '/'
  var segs: seq[string] = @[]
  for part in s.split('/'):
    if part.len == 0 or part == ".":
      continue
    if part == "..":
      if segs.len > 0 and segs[^1] != "..":
        discard segs.pop()
      elif not absolute:
        segs.add(part)
    else:
      segs.add(part)
  if segs.len == 0:
    return if absolute: "/" else: "."
  (if absolute: "/" else: "") & segs.join("/")

proc pathNameStr(p: string): string =
  ## Final segment of a path string (trailing separators ignored).
  var t = p.replace('\\', '/')
  while t.len > 1 and t[^1] == '/':
    t.setLen(t.len - 1)
  if t.len == 0:
    return "."
  if t == "/":
    return "/"
  let idx = t.rfind('/')
  if idx >= 0: t[idx + 1 .. ^1] else: t

proc pathDirStr(p: string): string =
  ## Everything before the final segment, as a string op (unlike
  ## system parentDir this never touches the filesystem and has no
  ## trailing-separator surprises).
  var t = p.replace('\\', '/')
  while t.len > 1 and t[^1] == '/':
    t.setLen(t.len - 1)
  if t.len == 0:
    return "."
  let idx = t.rfind('/')
  if idx < 0:
    "."
  elif idx == 0:
    "/"
  else:
    t[0 ..< idx]

proc pathExtOfStr(p: string): string =
  ## Extension of the final segment, without the dot; "" when the
  ## name has none (a leading dot, as in .gitignore, is not one).
  let name = pathNameStr(p)
  let dot = name.rfind('.')
  if dot > 0 and dot < name.len - 1:
    name[dot + 1 .. ^1]
  else:
    ""

proc isAbsolutePathStr(p: string): bool =
  let s = p.replace('\\', '/')
  s.startsWith('/') or
    (s.len >= 2 and s[1] == ':' and s[0].isAlphaAscii())

proc normSegs(p: string): seq[string] =
  result = @[]
  for part in normalizePathStr(p).split('/'):
    if part.len > 0 and part != ".":
      result.add(part)

proc relativePathStr(fromDir, toPath: string): string =
  ## Path of `toPath` relative to directory `fromDir`. Both inputs
  ## must be absolute or both relative.
  let nf = normalizePathStr(fromDir)
  let nt = normalizePathStr(toPath)
  if nf.startsWith('/') != nt.startsWith('/'):
    raise newException(ValueError,
      "relativePath: cannot mix absolute and relative paths")
  let fSegs = normSegs(nf)
  let tSegs = normSegs(nt)
  var common = 0
  while common < fSegs.len and common < tSegs.len and
      fSegs[common] == tSegs[common]:
    inc common
  var parts: seq[string] = @[]
  for i in common ..< fSegs.len:
    parts.add("..")
  for i in common ..< tSegs.len:
    parts.add(tSegs[i])
  if parts.len == 0: "." else: parts.join("/")

proc segsToValue(rt: Runtime, segs: seq[string]): Value =
  var arr = newJArray()
  for s in segs:
    arr.add(newJString(s))
  jsonToValue(rt, arr)

proc initPath*(script: Script, module: Module, p: VmProcess) =


  add("parsePath", @[paramDef("s", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = parsePath(strVal(args[0]))
      let r = new Path
      r[] = pp
      p.wrapForeign(rt, PathBox(p: r)))

  add("pathToString", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $p.getPath(rt, args[0])))

  add("pathKind", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, $p.getPath(rt, args[0]).kind))

  add("pathIsAbsolute", @[paramDef("p", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      newBool(pp.isLocal and pp.isAbsolute))

  add("pathSegments", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, pp.segments.join("/"))
      else:
        newStr(rt, pp.pathSegments.join("/")))

  add("pathHost", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, "")
      else:
        newStr(rt, pp.host))

  add("pathPort", @[paramDef("p", ttyPointer)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal or pp.port.isNone:
        newInt(0'i64)
      else:
        newInt(int64(pp.port.get)))

  add("pathQuery", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, "")
      else:
        var parts: seq[string]
        for q in pp.query: parts.add(q.key & "=" & q.value)
        newStr(rt, parts.join("&")))

  add("pathFragment", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal or pp.fragment.isNone:
        newStr(rt, "")
      else:
        newStr(rt, pp.fragment.get))

  add("pathExt", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        if pp.localExt.isSome: newStr(rt, pp.localExt.get)
        else: newStr(rt, "")
      else:
        if pp.ext.isSome: newStr(rt, pp.ext.get)
        else: newStr(rt, ""))

  add("pathScheme", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      if pp.isLocal:
        newStr(rt, "")
      else:
        newStr(rt, pp.scheme))

  add("pathRaw", @[paramDef("p", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, p.getPath(rt, args[0]).raw))

  add("pathParts", @[paramDef("p", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let pp = p.getPath(rt, args[0])
      segsToValue(rt, if pp.isLocal: pp.segments else: pp.pathSegments))

  add("splitPath", @[paramDef("s", ttyString)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      try:
        let pp = parsePath(strVal(args[0]))
        segsToValue(rt,
          if pp.isLocal: pp.segments else: pp.pathSegments)
      except OpenParserPathError:
        segsToValue(rt, @[]))

  add("normalizePath", @[paramDef("p", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, normalizePathStr(strVal(args[0]))))

  add("relativePath", @[paramDef("fromDir", ttyString),
      paramDef("toPath", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, relativePathStr(strVal(args[0]), strVal(args[1]))))

  add("pathName", @[paramDef("p", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, pathNameStr(strVal(args[0]))))

  add("pathDir", @[paramDef("p", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, pathDirStr(strVal(args[0]))))

  add("pathExtOf", @[paramDef("p", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newStr(rt, pathExtOfStr(strVal(args[0]))))

  add("isAbsolutePath", @[paramDef("p", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      newBool(isAbsolutePathStr(strVal(args[0]))))
