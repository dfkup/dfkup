# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

{.push warning[UnusedImport]: off.}
import std/[algorithm, options, os, osproc, strformat, strutils, tables]
{.pop.}

import ./lang/transformers
export transformers
import pkg/vancode/abi/[instr, value]
{.push warning[UnusedImport]: off.}
import pkg/vancode/backend/embed  # static-link TU for the C API
{.pop.}
import pkg/vancode/frontend/[ast, codegen, resolver, script, symbols]
import pkg/vancode/ffi/loader

# Re-exported for out-of-package embedders (the dfkup-js node addon
# builds against this module): the bridge needs exactly these three
# from dfkup's own scope. Selective on purpose — a blanket
# `export json` would drag openparser's `JsonNode`/`getStr` into every
# importer's scope and collide with `std/json`.
from pkg/vancode/frontend/ast import Ast
export Ast
from ./lang/parser import parseScript
export parseScript
from pkg/openparser/json import toJson
export toJson

import ./lang/valuebridge
import ./lang/vmprocess
import ./lang/[parser]
import ./lang/stdlib_loader
{.push warning[UnusedImport]: off.}
import ./lang/stdlib_all  # registration side effects (see below)
{.pop.}
import ./pkg/pkgman
{.push warning[UnusedImport]: off.}
import ./pkg/pkginit  # used by the CLI main block below
{.pop.}
import ./lang/lowlibs/libsystem
import ./lang/lowlibs/libconfig
## NB: `system`, `json`, `strings`, `sequtils` and `regex` plus every
## `lowlibs/lib*` module are compiled into the dfkup binary via
## `lang/stdlib_all`. The module's procs are registered only when a script
## first imports `std/<name>` (or `conf` loads `config`), so scripts that
## import nothing pay no per-module init work.

type
  DfkupError* = object of CatchableError

proc parseDfkupFile(astProgram: var Ast, path: string,
                    resolver: FileResolver) =
  ## Parses an imported dfkup source file.
  ##
  ## vancode calls this for every non-stdlib `import`. Without it `genImport`
  ## dereferences a nil callback and the compiler segfaults on the first
  ## user-file import, so multi-file dfkup programs could not be compiled at
  ## all. Reading through the resolver keeps import resolution on the same
  ## path the file resolver already tracked.
  let code =
    try:
      resolver.readFile(path)
    except CatchableError as e:
      raise newException(DfkupError, "cannot read import: " & e.msg)
  try:
    parseScript(astProgram, code)
  except DfkupParserError as e:
    raise newException(DfkupError, &"{path}({e.ln},{e.col}): {e.msg}")
  astProgram.sourcePath = path

proc dfkupImportResolver(scr: Script, importer: Module, path: string,
    alias: string, isInclude: bool): Module =
  ## Import resolution for dfkup sources: stdlib delegation to the
  ## frontend default, everything else resolved to a file (pkg/
  ## through the package resolver) and compiled as a module with the
  ## system module imported into it (dfkup sources expect builtin
  ## types/procs unqualified in every file, like the old pipeline).
  discard alias
  discard isInclude
  if path.startsWith("std/"):
    return defaultImportResolver(scr, importer, path, alias, isInclude)
  var resolvedPath = path
  if resolvedPath.startsWith("pkg/"):
    if scr.pkgResolver.isNone:
      raise newException(ValueError,
        "package resolver not configured for: " & path)
    let found = scr.pkgResolver.get()(resolvedPath)
    if found.isNone:
      raise newException(ValueError, "package module not found: " & path)
    resolvedPath = found.get()
  var baseDir = getCurrentDir()
  if importer != nil and importer.src.isSome:
    let src = importer.src.get()
    if src.len > 0:
      baseDir = parentDir(absolutePath(src))
  var resolved = if isAbsolute(resolvedPath): resolvedPath
    else: absolutePath(resolvedPath, baseDir)
  if splitFile(resolved).ext.len == 0 and
      not scr.resolver.fileExists(resolved):
    for ext in [".timl", ".dfkup", ".kup"]:
      if scr.resolver.fileExists(resolved & ext):
        resolved = resolved & ext
        break
  if not scr.resolver.fileExists(resolved):
    raise newException(ValueError, "module not found: " & path)
  let key = normalizedPath(resolved)
  if key in scr.modules:
    let existing = scr.modules[key]
    if existing.compiling:
      raise newException(ValueError, "circular module import: " & path)
    return existing
  if scr.parserCallback == nil:
    raise newException(ValueError,
      "no parser callback configured for: " & path)
  var program: Ast
  scr.parserCallback(program, key, scr.resolver)
  result = newModule(key.extractFilename, some(key))
  discard registerModule(scr, result)
  let sysMod = if importer != nil: importer.systemModule() else: nil
  if sysMod != nil:
    result.importModule(sysMod, "system")
  discard compileModule(scr, result, program)

proc exec*(code: string, sourcePath: string, allowExprResult, enableHotCodeDetection: bool,
    autoloadConfig = false): string =
  ## Core execution: parse, compile, run a DFkup script on a fresh
  ## runtime session. `enableHotCodeDetection` is accepted for source
  ## compatibility and ignored: the new backend JIT is always on and
  ## has no off switch (the CLI `--nojit` flag was dropped with it).
  discard enableHotCodeDetection
  dfGenericProcs.clear()
  var program: Ast
  try:
    parseScript(program, code)
  except DfkupParserError as e:
    raise newException(DfkupError, &"{sourcePath}({e.ln},{e.col}): {e.msg}")
  let
    script = newScript()
    module = newModule(sourcePath.extractFilename, some(sourcePath))
    process = newVmProcess(script)

  let systemModule = newModule("system", some"system.timl")
  initSystem(script, systemModule, process)
  module.importModule(systemModule, "system")

  # All ported stdlibs are compiled in through `lang/stdlib_all` and
  # register lazily: a `std/<name>` import initializes its module on
  # first request. Scripts that import nothing skip every module's
  # init work.
  script.stdlibLoader = loadStdlibFactory(process)

  if autoloadConfig:
    # `conf` mode makes `config({...})` available without an explicit
    # `import "std/config"`. Ordinary scripts still resolve `config` only
    # through that import. The module initializes here, before compilation.
    module.importModule(loadStdlibModule("config", script, systemModule,
      process), "config")

  script.parserCallback = parseDfkupFile
  script.importResolver = dfkupImportResolver

  # `pkg/<name>` imports resolve from the ~/.dfkup home: develop
  # checkouts win, otherwise the latest installed version.
  # Unresolvable specs fail in the frontend's import resolver.
  let pkgCfg = newDfkupPkgConfig(ensureSource = false)
  var pkgSourceEnsured = false
  script.pkgResolver = some(
    proc(spec: string): Option[string] {.closure.} =
      if not pkgSourceEnsured:
        pkgCfg.ensurePkgSource()
        pkgSourceEnsured = true
      pkgCfg.resolvePkgImport(spec))

  # Hand the process to stdlib hooks that re-enter it (libhttp server
  # callbacks). Factories load at compile time below, before any run.
  setStdlibVms(process)

  try:
    let loaded = process.session.compileAndLoadModule(module, program)
    process.applyHostVars()
    let (res, status) = process.executeAllInits(loaded)
    case status
    of runDone, runReturn:
      # The module result slot carries the last expression-statement
      # value from any nesting level (while bodies leak assignments);
      # only surface it when the program actually ends with an
      # expression (old allowExprResult semantics).
      let endsWithExpr = program.nodes.len > 0 and
        program.nodes[^1].kind in {nkEmpty, nkNil, nkBool, nkInt, nkFloat,
          nkString, nkIdent, nkPrefix, nkInfix, nkDot, nkBracket, nkCall,
          nkArray, nkObjectStorage, nkIf, nkAwait, nkYield, nkThen}
      if allowExprResult and endsWithExpr and
          not isEmpty(res) and not isNull(res):
        result = displayValue(process.session.rt, res)
    of runUncaughtThrow:
      raise newException(DfkupError,
        "runtime error: " & displayValue(process.session.rt, res))
    of runSuspended:
      raise newException(DfkupError,
        "runtime error: script suspended at top level")
    else:
      raise newException(DfkupError,
        "runtime error: execution failed (status " & $status & ")")
  except DfkupError:
    raise
  except CatchableError as e:
    raise newException(DfkupError, e.msg)
  finally:
    # a script that aborts, errors, or is interrupted never reaches its own
    # `close(browser)`, and a browser handle's destructor only unrefs. Without
    # this a failed run leaves headless Chrome processes behind.
    # `browser` registers its cleanup hook via `cleanupStdlibs`.
    closeVmProcess(process)
    cleanupStdlibs()

proc runScript*(code: string, sourcePath = "script.dfkup", enableHotCodeDetection: bool = true): string =
  ## Parse, compile, and execute a DFkup script from a string.
  result = exec(code, sourcePath, false, enableHotCodeDetection)

proc runFile*(path: string, enableHotCodeDetection: bool = true): string =
  ## Read a DFkup file, parse it, compile, and execute.
  result = exec(readFile(path), path, false, enableHotCodeDetection)

proc runConfigFile*(path: string, command = "",
    enableHotCodeDetection: bool = true): string =
  ## Run a config file with `std/config` loaded automatically.
  ##
  ## Without `command`, this behaves like `runFile` for a config source. With
  ## `command`, it executes the matching string from the config's `commands`
  ## object through the system shell and returns the captured output.
  ##
  ## Loader calls are unqualified here: `libconfig` is compiled into the
  ## binary via `lang/stdlib_all`, so it shares this module's heap and
  ## process-global active config directly (no dylib symbol lookup).
  clearActiveConfig()
  try:
    result = exec(readFile(path), path, false, enableHotCodeDetection,
      autoloadConfig = true)
    if command.len == 0:
      return result
    if not takeActiveConfig():
      raise newException(DfkupError, path & ": no config declaration found")
    let commandText =
      try:
        findConfigCommand(command)
      except ValueError as e:
        raise newException(DfkupError, path & ": " & e.msg)
    let shellResult = osproc.execCmdEx(commandText,
      options = {poEvalCommand, poUsePath, poStdErrToStdOut})
    if shellResult.exitCode != 0:
      raise newException(DfkupError, path & ": command '" & command &
        "' failed with exit code " & $shellResult.exitCode & "\n" &
        shellResult.output)
    result = shellResult.output
  finally:
    clearActiveConfig()

when isMainModule and not defined(napibuild):
  #
  # The CLI application
  #
  import std/[parseopt, strutils, terminal]

  const versionStr = "0.1.0"

  const
    ansiReset = "\e[0m"
    ansiBoldWhite = "\e[1;37m"
    ansiGrey = "\e[90m"
    ansiRed = "\e[31m"

  proc useColor(): bool =
    getEnv("NO_COLOR") == "" and getEnv("TERM") != "dumb"

  proc paint(s, code: string): string =
    if useColor():
      code & s & ansiReset
    else:
      s

  proc label(s: string): string =
    paint(s, ansiBoldWhite)

  proc grey(s: string): string =
    paint(s, ansiGrey)

  proc errPrefix(): string =
    paint("error:", ansiRed)

  proc printHelp() =
    echo grey("A tiny scripting language. Enjoyable, easy to learn and work with so you don't f*ck up")
    echo grey("  (c) OpenPeeps | MIT License")
    echo grey("  Build Version: " & versionStr)
    echo ""
    echo "usage: dfkup <command> [args] [options]"
    echo ""
    echo label("Scripting")
    echo "  run <script>            " & grey("run a .dfkup/.kup script")
    echo "  <code>                  " & grey("execute dfkup code inline")
    echo "  <<EOF                   " & grey("execute code from stdin (dfkup <<EOF, or dfkup - <<EOF)")
    echo "  test [file]             " & grey("run tests/**/*.test.kup, or one file")
    echo "  conf [command]          " & grey("run a config.kup, optionally executing one configured command")
    echo ""
    echo label("Packages")
    echo "  pkg init [name] [--yes]   " & grey("scaffold a new kup package in this directory")
    echo "  pkg install <spec>      " & grey("install a package by name, git URL (--url=... pins a source URL)")
    echo "  pkg remove <name> [ver] " & grey("uninstall a package (one version, or all)")
    echo "  pkg update [name]       " & grey("update one package, or all when omitted")
    echo "  pkg list                " & grey("list installed packages")
    echo "  pkg develop <path>      " & grey("editable install from a local directory")
    echo "  pkg prune               " & grey("remove orphaned packages")
    echo "  pkg refresh             " & grey("re-download registry data")
    echo ""
    echo label("Codegen & Debugging")
    echo "  ast <script>            " & grey("generate AST from a DFkup script file")
    echo "          --dumptree      " & grey("print the AST as a tree instead of JSON")
    echo ""
    echo "  -h, --help              " & grey("show this help")
    echo "  -v, --version           " & grey("show version")

  proc runScriptFile(filePath: string): int =
    ## Execute dfkup from a file
    try:
      let result = runFile(filePath)
      if result.len > 0:
        echo result
    except DfkupError as e:
      echo errPrefix() & " " & e.msg
      return 1
    except IOError as e:
      echo errPrefix() & " " & e.msg
      return 1
    return 0

  proc execCode(code: string, sourcePath = "inline"): int =
    ## Execute inline dfkup script (bare `dfkup <code>` or stdin)
    try:
      let result = exec(code, sourcePath, allowExprResult = true, enableHotCodeDetection = false)
      if result.len > 0:
        echo result
    except DfkupError as e:
      echo errPrefix() & " " & e.msg
      return 1
    return 0

  proc execStdin(): int =
    ## Execute code read from stdin (heredoc/pipe): `dfkup <<EOF` or
    ## `dfkup - <<EOF`. Empty stdin is the no-args case, which prints
    ## usage like an interactive invocation.
    let code = stdin.readAll()
    if code.strip.len == 0:
      printHelp()
      return 0
    execCode(code, "stdin")

  proc removedExec(): int =
    echo errPrefix() & " 'dfkup exec' was removed: pass code directly " &
      "('dfkup <code>') or feed it on stdin ('dfkup <<EOF' ... EOF)"
    1

  proc printAst(filePath: string, dumpTree: bool): int =
    ## Parse and print the AST representation of a dfkup source
    if not fileExists(filePath):
      echo errPrefix() & " file not found: " & filePath
      return 1
    let code = readFile(filePath)
    var program: Ast
    try:
      parseScript(program, code)
    except DfkupParserError as e:
      echo errPrefix() & " " & &"{filePath}({e.ln},{e.col}): {e.msg}"
      return 1

    # todo, write to a file when `-o:some/path.ast` is provided
    if dumpTree:
      for node in program.nodes:
        echo node.treeRepr
    else:
      echo toJson(program.nodes)
    return 0

  proc findTestFiles(root = "tests"): seq[string] =
    ## Recursive `*.test.kup` discovery under root, sorted. Empty when
    ## the directory is missing (callers report that themselves).
    result = @[]
    if not dirExists(root):
      return
    for path in walkDirRec(root, yieldFilter = {pcFile}):
      if path.endsWith(".test.kup"):
        result.add(path)
    result.sort()

  proc resolveTestArg(arg: string, root = "tests"): string =
    ## File resolution for `dfkup test <arg>`. Tries the arg as given,
    ## then under root, then `.test.kup` / `.kup` variants. Returns
    ## "" when nothing exists.
    var cands = @[arg, root / arg]
    if not arg.endsWith(".kup"):
      cands.add(root / arg & ".test.kup")
      cands.add(arg & ".test.kup")
      cands.add(root / arg & ".kup")
      cands.add(arg & ".kup")
    for c in cands:
      if fileExists(c) and not dirExists(c):
        return c
    ""

  proc runTestFile(filePath: string): int =
    ## Run one test file. Files importing `std/test` get the summary
    ## appended: `testReport` prints `pass N/M tests` and raises on
    ## failure, which surfaces here as `DfkupError` and fails the file.
    ## The summary line already names the failure, so it is not echoed
    ## again. Plain assertion scripts (no `std/test` import) run as-is
    ## and pass when nothing raises.
    try:
      let code = readFile(filePath)
      let src =
        if "std/test" in code: code & "\ntestReport()\n"
        else: code
      discard exec(src, filePath, false, true)
    except DfkupError as e:
      if "test run failed" notin e.msg:
        echo errPrefix() & " " & e.msg
      return 1
    except IOError as e:
      echo errPrefix() & " " & e.msg
      return 1
    return 0

  proc runTestFiles(files: seq[string]): int =
    ## Run each test file with a fresh interpreter state and summarize.
    var failedFiles: seq[string] = @[]
    for f in files:
      echo grey("# " & f)
      if runTestFile(f) != 0:
        failedFiles.add(f)
    if files.len > 1:
      if failedFiles.len == 0:
        echo "pass " & $files.len & "/" & $files.len & " files"
      else:
        echo errPrefix() & " fail " &
          $(files.len - failedFiles.len) & "/" & $files.len &
          " files: " & failedFiles.join(", ")
    if failedFiles.len == 0: 0 else: 1

  proc runTestCommand(args: seq[string]): int =
    ## `dfkup test` runs tests/**/*.test.kup; `dfkup test <file>`
    ## runs the given test file.
    if args.len == 0:
      let files = findTestFiles("tests")
      if files.len == 0:
        if not dirExists("tests"):
          echo errPrefix() & " no tests/ directory found"
        else:
          echo errPrefix() & " no test files found (tests/**/*.test.kup)"
        return 1
      return runTestFiles(files)
    var files: seq[string] = @[]
    for a in args:
      let f = resolveTestArg(a)
      if f == "":
        echo errPrefix() & " test file not found: `" & a & "`"
        return 1
      files.add(f)
    return runTestFiles(files)

  proc runConf(command: string): int =
    ## Run a config file, optionally executing one configured command.
    let filePath = getCurrentDir() / "config.kup"
    if not filePath.fileExists():
      echo errPrefix() & " No config.kup file at the current path"
      return 1
    try:
      let result = runConfigFile(filePath, command)
      if result.len > 0:
        echo result
    except DfkupError as e:
      echo errPrefix() & " " & e.msg
      return 1
    except IOError as e:
      echo errPrefix() & " " & e.msg
      return 1
    return 0

  proc printPkgHelp() =
    echo "usage: dfkup pkg <init|install|remove|update|list|develop|prune|refresh> [args]"
    echo ""
    echo "  init [name] [--yes]           " & grey("scaffold a package.kup + src/<name>.kup starter")
    echo "  install <spec> [--url=...]  " & grey("install by registry name, git URL, or name + source URL")
    echo "  remove <name> [version]     " & grey("uninstall one version, or all versions")
    echo "  update [name]               " & grey("update one package, or all")
    echo "  list                        " & grey("list installed packages")
    echo "  develop <path>              " & grey("editable install from a local directory")
    echo "  prune                       " & grey("remove orphaned packages")
    echo "  refresh                     " & grey("re-download registry data")

  proc runPkg(args: seq[string], pkgUrl: string, yesMode: bool): int =
    ## Package management on the ~/.dfkup home (DFKUP_HOME overrides).
    if args.len == 0:
      printPkgHelp()
      return 1
    case args[0]
    of "init":
      if args.len > 2:
        echo errPrefix() & " usage: dfkup pkg init [name] [--yes]"
        return 1
      let name = if args.len > 1: args[1] else: ""
      try:
        if pkgInit(name, yesMode):
          return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    else:
      discard
    let cfg = newDfkupPkgConfig()
    case args[0]
    of "install":
      if args.len < 2:
        echo errPrefix() & " package name or URL is required"
        printPkgHelp()
        return 1
      if args.len > 2:
        echo errPrefix() & " only one package allowed"
        return 1
      try:
        if cfg.pkgInstall(args[1], url = pkgUrl):
          return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    of "remove", "uninstall":
      if args.len < 2:
        echo errPrefix() & " package name is required"
        printPkgHelp()
        return 1
      if args.len > 3:
        echo errPrefix() & " usage: dfkup pkg remove <name> [version]"
        return 1
      let version = if args.len > 2: args[2] else: ""
      try:
        if cfg.pkgRemove(args[1], version):
          return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    of "update":
      if args.len > 2:
        echo errPrefix() & " usage: dfkup pkg update [name]"
        return 1
      let name = if args.len > 1: args[1] else: ""
      try:
        if cfg.pkgUpdate(name):
          return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    of "list":
      try:
        cfg.pkgList()
        return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    of "develop":
      if args.len != 2:
        echo errPrefix() & " directory is required (usage: dfkup pkg develop <path>)"
        return 1
      try:
        if cfg.pkgDevelop(args[1]):
          return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    of "prune":
      try:
        cfg.pkgPrune()
        return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    of "refresh":
      try:
        if cfg.refreshAllSources():
          return 0
      except CatchableError as e:
        echo errPrefix() & " " & e.msg
      return 1
    else:
      echo errPrefix() & " unknown pkg command `" & args[0] & "`"
      printPkgHelp()
      return 1

  proc main(): int =
    # Bare-invocation dispatch, decided on the raw parameters before
    # parseopt sees them (parseopt would eat leading-dash code tokens
    # like `-5` or a lone `-` as options):
    #   dfkup                  usage on a tty; code from stdin when
    #                          stdin is a heredoc/pipe (`dfkup <<EOF`)
    #   dfkup - <<EOF          code from stdin
    #   dfkup <code...>        execute inline code (not a file/subcommand)
    #   dfkup exec <code>      removed; hint at the forms above
    # Known subcommands (`run` included, unchanged), existing files,
    # and -h/--help/-v/--version forms fall through to the parseopt
    # path below.
    let params = commandLineParams()
    if params.len == 0:
      if isatty(stdin):
        printHelp()
        return 0
      return execStdin()
    var candIdx = -1
    var cand = ""
    var pre: seq[string] = @[]
    var i = 0
    while i < params.len:
      let tok = params[i]
      if tok == "--":
        if i + 1 < params.len:
          candIdx = i + 1
          cand = params[i + 1]
        break
      if tok == "-" or not tok.startsWith("-"):
        candIdx = i
        cand = tok
        break
      pre.add(tok)
      if tok == "--url" and i + 1 < params.len:
        inc i  # skip its separate value (not a pre-token)
      inc i
    var deferPre = false
    for t in pre:
      if t in ["-h", "--help", "-v", "--version"] or
          t.startsWith("--help=") or t.startsWith("--version="):
        deferPre = true  # help/version wins, handled by parseopt below
      elif t notin ["--dumptree", "--yes", "-y", "--url"] and
          not t.startsWith("--dumptree=") and not t.startsWith("--yes=") and
          not t.startsWith("--url="):
        deferPre = true  # unknown pre-option: let parseopt report it
    if candIdx >= 0 and not deferPre:
      if cand == "exec":
        return removedExec()
      if cand == "-":
        return execStdin()
      const subcommands = ["run", "ast", "conf", "test", "pkg"]
      if cand notin subcommands and not fileExists(cand):
        return execCode(params[candIdx .. ^1].join(" "))
    var command = ""
    var positionals: seq[string] = @[]
    var dumptree = false
    var showHelp = false
    var showVersion = false
    var pkgUrl = ""
    var pkgYes = false
    var p = initOptParser(params)
    for kind, key, val in p.getopt():
      case kind
      of cmdArgument:
        if command == "":
          command = key
        else:
          positionals.add(key)
      of cmdLongOption, cmdShortOption:
        case key
        of "help", "h":
          showHelp = true
        of "version", "v":
          showVersion = true
        of "dumptree":
          dumptree = val notin ["false", "0"]
        of "url":
          pkgUrl = val
        of "yes", "y":
          pkgYes = val notin ["false", "0"]
        else:
          echo errPrefix() & " unknown option --" & key
          printHelp()
          return 1
      of cmdEnd:
        discard
    if showVersion:
      echo versionStr
      return 0
    if showHelp:
      printHelp()
      return 0
    if command == "":
      printHelp()
      return 0
    case command
    of "run":
      # run a .dfkup/.kup script file
      if positionals.len == 0:
        echo errPrefix() & " script is required"
        printHelp()
        return 1
      if positionals.len > 1:
        echo errPrefix() & " only one script allowed"
        printHelp()
        return 1
      return runScriptFile(positionals[0])
    of "exec":
      # Removed; the raw-param prescan normally intercepts this first.
      return removedExec()
    of "ast":
      # generate AST from a DFkup script file
      if positionals.len == 0:
        echo errPrefix() & " script is required"
        printHelp()
        return 1
      if positionals.len > 1:
        echo errPrefix() & " only one script allowed"
        printHelp()
        return 1
      return printAst(positionals[0], dumptree)
    of "conf":
      # run a config.kup, optionally executing one configured command
      let confCommand = positionals.join(" ")
      return runConf(confCommand)
    of "test":
      # test runner over tests/**/*.test.kup
      return runTestCommand(positionals)
    of "pkg":
      # package management on the ~/.dfkup home
      return runPkg(positionals, pkgUrl, pkgYes)
    else:
      # default command: a bare script path runs like `run <script>`
      # (bare code and stdin are handled by the prescan in main)
      if positionals.len == 0 and fileExists(command):
        return runScriptFile(command)
      echo errPrefix() & " unknown command `" & command & "`"
      printHelp()
      return 1

  quit(main())