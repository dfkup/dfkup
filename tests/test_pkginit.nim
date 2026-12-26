import std/[os, tempfiles, unittest]
import pkg/openparser/json
# Must precede everything dfkup-side: voodoo registers the NodeKind
# extension (nkEnumDef...) for modules compiled after this import.
{.push warning[UnusedImport]: off.}
import ../src/lang/transformers
{.pop.}
import ../src/pkg/[pkginit, pkgman, pkgmanifest]
import ../src/dfkup

suite "pkg init - scaffolding":
  test "valid package names":
    check validPkgName("hello")
    check validPkgName("_x1")
    check validPkgName("My_Pkg2")
    check not validPkgName("")
    check not validPkgName("1abc")
    check not validPkgName("has-dash")
    check not validPkgName("has space")

  test "yes-mode scaffold with a name":
    let base = createTempDir("dfkup_init_", "")
    defer: removeDir(base)
    let prev = getCurrentDir()
    setCurrentDir(base)
    try:
      check pkgInit("hello", true)
      check fileExists(base / "hello" / "package.kup")
      check fileExists(base / "hello" / "src" / "hello.kup")
      check fileExists(base / "hello" / "tests" / "hello.test.kup")
      let m = parsePackageManifest(
        readFile(base / "hello" / "package.kup"),
        base / "hello" / "package.kup")
      check m.name == "hello"
      check m.version == "0.1.0"
      check m.description == "A new awesome kup package"
      check m.license == "MIT"
      check m.extra["main"].getStr == "src/hello.kup"
    finally:
      setCurrentDir(prev)

  test "yes-mode scaffold without a name uses the directory":
    let base = createTempDir("dfkup_init_", "")
    defer: removeDir(base)
    let root = base / "coolpkg"
    createDir(root)
    let prev = getCurrentDir()
    setCurrentDir(root)
    try:
      check pkgInit("", true)
      check fileExists(root / "package.kup")
      check fileExists(root / "src" / "coolpkg.kup")
      let m = parsePackageManifest(readFile(root / "package.kup"),
        root / "package.kup")
      check m.name == "coolpkg"
    finally:
      setCurrentDir(prev)

  test "scaffolded package resolves as a pkg import":
    let base = createTempDir("dfkup_init_", "")
    defer: removeDir(base)
    let prev = getCurrentDir()
    setCurrentDir(base)
    let home = createTempDir("dfkup_init_home_", "")
    defer: removeDir(home)
    try:
      check pkgInit("hello", true)
      let cfg = newDfkupPkgConfig(home)
      cfg.callbacks.log = proc(lvl: LogLevel, msg: string) {.gcsafe.} =
        discard
      check cfg.pkgDevelop(base / "hello")
      let entry = cfg.packageEntryPoint(
        cfg.resolveInstalledPath("hello", ""), "hello")
      check entry == base / "hello" / "src" / "hello.kup"
      putEnv("DFKUP_HOME", home)
      try:
        let outp = exec("import \"pkg/hello\"\ngreet(\"kup\")",
          "pkg_init_e2e", true, false)
        check outp == "Hello, kup"
      finally:
        delEnv("DFKUP_HOME")
    finally:
      setCurrentDir(prev)

  test "refuses a non-empty directory without a name":
    let base = createTempDir("dfkup_init_", "")
    defer: removeDir(base)
    writeFile(base / "existing.txt", "x")
    let prev = getCurrentDir()
    setCurrentDir(base)
    try:
      expect PkgInitError:
        discard pkgInit("", true)
    finally:
      setCurrentDir(prev)

  test "refuses an invalid name in yes mode":
    let base = createTempDir("dfkup_init_", "")
    defer: removeDir(base)
    let prev = getCurrentDir()
    setCurrentDir(base)
    try:
      expect PkgInitError:
        discard pkgInit("has-dash", true)
    finally:
      setCurrentDir(prev)
