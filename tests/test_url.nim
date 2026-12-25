import std/[unittest, strutils]
import ../src/dfkup

proc run(code: string): string =
  exec(code, "test_url", true, false)

proc runFails(code, want: string) =
  try:
    let got = run(code)
    doAssert false, "expected failure containing '" & want &
      "', but produced: " & got
  except DfkupError as e:
    check want in e.msg

suite "Stdlib - std/url":
  test "parseUrl splits every component and decodes the query":
    check run("""
import "std/url"

let u = parseUrl("https://user:pass@example.com:8080/a/b?q=hello%20world&page=2#frag")
assert u.scheme == "https"
assert u.kind == "pkWeb"
assert u.user == "user"
assert u.password == "pass"
assert u.host == "example.com"
assert u.port == 8080
assert u.path == "/a/b"
assert u.fragment == "frag"
assert u.query["q"] == "hello world"
assert u.query["page"] == "2"
assert u.segments[0] == "a"
assert u.segments[1] == "b"
buildUrl(u)
""") == "https://user:pass@example.com:8080/a/b?q=hello%20world&page=2#frag"

  test "absent port/user/fragment are 0 and empty":
    check run("""
import "std/url"

let u = parseUrl("http://example.com/x")
assert u.port == 0
assert u.user == ""
assert u.password == ""
assert u.fragment == ""
buildUrl(u)
""") == "http://example.com/x"

  test "buildUrl accepts a plain object literal":
    check run("""
import "std/url"

buildUrl({scheme: "https", host: "example.com", path: "x/y", query: {q: "a b"}})
""") == "https://example.com/x/y?q=a%20b"

  test "buildUrl without scheme is an error":
    runFails("""
import "std/url"

buildUrl({host: "example.com"})
""", "missing scheme")

  test "parseUrl rejects local paths":
    runFails("""
import "std/url"

parseUrl("/just/a/path")
""", "not a URL")

  test "mailto round-trips":
    check run("""
import "std/url"

let u = parseUrl("mailto:hello@example.com")
assert u.scheme == "mailto"
assert u.host == "hello@example.com"
buildUrl(u)
""") == "mailto:hello@example.com"

  test "queryParse and queryBuild":
    check run("""
import "std/url"

let q = queryParse("?a=1&b=hello+world&flag")
assert q["a"] == "1"
assert q["b"] == "hello world"
assert q["flag"] == ""
queryBuild(q)
""") == "a=1&b=hello%20world&flag="

  test "percentEncode leaves unreserved bytes alone":
    check run("""
import "std/url"

percentEncode("a b&c/d~ok-_.x")
""") == "a%20b%26c%2Fd~ok-_.x"

  test "percentDecode keeps + literal":
    check run("""
import "std/url"

percentDecode("a%20b+c%2fd")
""") == "a b+c/d"

  test "joinUrl resolves references per RFC 3986":
    check run("""
import "std/url"

assert joinUrl("https://e.com/a/b/c?x=1#f", "../d?y=2") == "https://e.com/a/d?y=2"
assert joinUrl("https://e.com/a/b/c", "/abs/path") == "https://e.com/abs/path"
assert joinUrl("https://e.com/a/b/c", "//cdn.com/x.js") == "https://cdn.com/x.js"
assert joinUrl("https://e.com/a/b/c?x=1", "?z=3") == "https://e.com/a/b/c?z=3"
assert joinUrl("https://e.com/a/b/c?x=1", "#sec") == "https://e.com/a/b/c?x=1#sec"
assert joinUrl("https://e.com/a/b/c", "https://other.com/z") == "https://other.com/z"
assert joinUrl("https://e.com/a/b/c?x=1#f", "") == "https://e.com/a/b/c?x=1"
assert joinUrl("https://e.com/a/b/", "d/e") == "https://e.com/a/b/d/e"
"done"
""") == "done"

  test "isUrl and defaultPort":
    check run("""
import "std/url"

assert isUrl("https://e.com/x")
assert isUrl("mailto:a@b.com")
assert isUrl("/local/path") == false
assert isUrl("") == false
assert defaultPort("https") == 443
assert defaultPort("http") == 80
assert defaultPort("gopher") == 0
"done"
""") == "done"

suite "Stdlib - std/path string ops":
  test "normalizePath cleans dot segments and separators":
    check run("""
import "std/path"

assert normalizePath("a//b/./c/../d") == "a/b/d"
assert normalizePath("/../a") == "/a"
assert normalizePath("../a/./b") == "../a/b"
assert normalizePath("") == "."
assert normalizePath("/") == "/"
assert normalizePath("a/b/") == "a/b"
"done"
""") == "done"

  test "relativePath computes directory-relative paths":
    check run("""
import "std/path"

assert relativePath("/a/b/c", "/a/d/e") == "../../d/e"
assert relativePath("a/b", "a/b") == "."
assert relativePath(".", "x/y") == "x/y"
assert relativePath("/a/b", "/a/b/c/d") == "c/d"
"done"
""") == "done"

  test "relativePath rejects mixed absolute and relative inputs":
    runFails("""
import "std/path"

relativePath("/a/b", "c/d")
""", "cannot mix")

  test "pathName, pathDir, pathExtOf, isAbsolutePath":
    check run("""
import "std/path"

assert pathName("/usr/local/bin/dfkup") == "dfkup"
assert pathName("/a/b/") == "b"
assert pathName("/") == "/"
assert pathDir("/usr/local/bin/dfkup") == "/usr/local/bin"
assert pathDir("file.txt") == "."
assert pathDir("/file.txt") == "/"
assert pathExtOf("archive.tar.gz") == "gz"
assert pathExtOf(".gitignore") == ""
assert pathExtOf("/a/b") == ""
assert isAbsolutePath("/x")
assert isAbsolutePath("C:/x")
assert isAbsolutePath("rel/x") == false
"done"
""") == "done"

  test "splitPath and pathParts return segment arrays":
    check run("""
import "std/path"

let parts = splitPath("/a/b/c.txt")
assert len(parts) == 3
assert parts[0] == "a"
assert parts[2] == "c.txt"
let p = parsePath("https://e.com/x/y?q=1")
let pp = pathParts(p)
assert len(pp) == 2
assert pp[1] == "y"
"done"
""") == "done"
