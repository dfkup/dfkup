# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## `dfkup pkg init` — scaffold a starter kup package in the current
## directory, mirroring the `clue init` prompt flow (minus the package
## type, which kup packages don't have).
##
## Layout (`import "pkg/<name>"` loads `src/<name>.kup` via `main`):
##
##   package.kup
##   src/<name>.kup
##   tests/<name>.test.kup  (a `std/test` starter, found by `dfkup test`)

import std/[os, osproc, strutils, terminal]
import pkg/semver

type
  PkgInitError* = object of CatchableError

const KupMainTemplate = """# @NAME@ — @DESC@
#
# Entry point of the `@NAME@` package, loaded with `import "pkg/@NAME@"`.
# Exported functions carry the `*` marker.

func greet*(name: string): string =
  ## Say hello.
  return "Hello, " & name
"""

const KupTestTemplate = """import "std/test"
import "../src/@NAME@.kup"

fn checkGreet() =
  assert greet("kup") == "Hello, kup"
  isEqual(greet("kup"), "Hello, kup")

test("greet says hello", checkGreet)
"""

const KupManifestTemplate = """package({
  name: "@NAME@",
  version: "@VERSION@",
  description: "@DESC@",
  license: "@LICENSE@",
  author: "@AUTHOR@",
  main: "src/@NAME@.kup"
})
"""

# ----------------------------------------------------------------------
# Prompts (blocking stdin reads, no external deps — same flow as clue)
# ----------------------------------------------------------------------

proc promptLine(label: string, default = ""): string =
  var q = label.strip()
  if default.len > 0:
    q = q & " (" & default & ")"
  if not (q.endsWith(":") or q.endsWith("?")):
    q.add(":")
  stdout.write(q & " ")
  stdout.flushFile()
  try:
    let input = stdin.readLine().strip()
    result = if input.len > 0: input else: default
  except EOFError, IOError:
    quit()

proc eraseSelection(answersLen: int) =
  for i in 0 ..< answersLen:
    eraseLine(stdout)
    cursorDown(stdout)
  cursorUp(stdout, answersLen + 1)
  eraseLine(stdout)
  showCursor(stdout)

proc promptSelect(question: string, answers: openArray[string]): int =
  assert question.len > 0, "Question must not be empty"
  assert answers.len > 0, "There must be at least one possible answer"
  stdout.styledWriteLine(styleBright, question)
  var
    current = 0
    selected = false
  for arg in answers:
    stdout.write "\n"
  cursorUp(stdout, answers.len)
  hideCursor(stdout)
  while not selected:
    when defined(windows):
      setForegroundColor(fgWhite)
    else:
      setForegroundColor(fgDefault)
    for i, arg in answers:
      if i == current:
        stdout.styledWrite(" ► " & arg, {styleBright, styleUnderscore})
      else:
        stdout.styledWrite("   " & arg, {styleDim})
      cursorBackward(stdout, arg.len + 4)
      cursorDown(stdout)
    cursorUp(stdout, answers.len)
    resetAttributes(stdout)
    flushFile(stdout)
    while true:
      case getch():
      of '\t', '\x1B':
        current = (current + 1) mod answers.len
        break
      of '\r', ' ':
        selected = true
        break
      of '\3':
        for i in 0 ..< answers.len:
          eraseLine(stdout)
        cursorUp(stdout)
        eraseLine(stdout)
        showCursor(stdout)
        return -1
      else: discard
  eraseSelection(answers.len)
  result = current

# ----------------------------------------------------------------------
# Defaults and validation
# ----------------------------------------------------------------------

proc validPkgName*(name: string): bool =
  ## A Nim identifier: letter or underscore first, then
  ## letters/digits/underscores (same rule as `clue init`).
  if name.len == 0:
    return false
  let first = name[0]
  if not (first in {'a'..'z'} or first in {'A'..'Z'} or first == '_'):
    return false
  for c in name[1 .. ^1]:
    if not (c in {'a'..'z'} or c in {'A'..'Z'} or c in {'0'..'9'} or
        c == '_'):
      return false
  true

proc promptVersion(label, default: string): string =
  ## Prompt until the input parses as a semver (empty takes the default).
  while true:
    let value = promptLine(label, default = default).strip()
    try:
      discard parseVersion(value)
      return value
    except CatchableError:
      echo "Error: Invalid version: " & value

proc promptLicense(): string =
  const licenses = ["MIT", "GPL-2.0", "Apache-2.0", "ISC", "GPL-3.0",
    "BSD-3-Clause", "LGPL-2.1", "LGPL-3.0", "LGPL-3.0-linking-exception",
    "EPL-2.0", "AGPL-3.0", "EUPL-1.2", "Proprietary", "Other"]
  let idx = promptSelect("License?", licenses)
  if idx < 0:
    quit(0)
  licenses[idx]

proc pkgAuthor*(): string =
  ## Author default: `gh` profile name first, then the git-configured
  ## user name ("" when neither is available).
  try:
    let (ghOut, ghCode) = execCmdEx("gh api user --jq .name")
    let ghName = ghOut.strip()
    if ghCode == 0 and ghName.len > 0 and ghName != "null":
      return ghName
  except CatchableError:
    discard
  try:
    let (gitOut, gitCode) = execCmdEx("git config --get user.name")
    if gitCode != 0:
      return ""
    gitOut.strip()
  except CatchableError:
    ""

proc dirHasItems(d: string): bool =
  ## True when any non-hidden entry exists directly below `d`.
  for f in walkDir(d):
    if not f.path.isHidden:
      return true
  false

proc kupEscape(s: string): string =
  ## Escape a prompt value for a double-quoted kup string.
  s.replace("\"", "\\\"")

proc writeExampleIfNonExistent(file, content: string) =
  if not fileExists(file):
    writeFile(file, content)
  else:
    echo "Warning: File " & file & " already exists, did not write example code"

proc pkgInitError(msg: string): ref PkgInitError =
  newException(PkgInitError, msg)

proc pkgInit*(name = "", yesMode = false): bool =
  ## Scaffold a starter kup package. `name` selects a fresh `<name>/`
  ## subdirectory; without it the current directory becomes the project
  ## root and must be empty. `yesMode` skips all prompts (defaults:
  ## git/gh author, v0.1.0, MIT) for `pkg init --yes`.
  if not yesMode and not isatty(stdout):
    raise pkgInitError(
      "`dfkup pkg init` requires an interactive terminal. " &
      "Use --yes to initialize non-interactively with default values.")

  let dir = getCurrentDir()

  # Package name: positional arg, else the directory name; must be a
  # valid identifier. Validated before touching the filesystem so
  # invalid names never leave a stray directory behind.
  var pkgName = if name.len > 0: name else: dir.lastPathPart()
  if not validPkgName(pkgName):
    if yesMode:
      raise pkgInitError(
        "'" & pkgName & "' is not a valid package name.")
    while not validPkgName(pkgName):
      echo "Warning: '" & pkgName & "' is not a valid package name."
      pkgName = promptLine("Package name").strip()

  # Scaffold root: `pkg init <name>` always expands into a fresh
  # `<name>/` subdirectory; plain `pkg init` expands into the current
  # directory, which must contain no files at all.
  var projectRoot = dir
  if name.len > 0:
    projectRoot = dir / pkgName
    if dirExists(projectRoot) and dirHasItems(projectRoot):
      raise pkgInitError(
        "'" & pkgName & "' already exists and is not empty.")
    createDir(projectRoot)
  elif dirHasItems(dir):
    raise pkgInitError(
      "Current directory is not empty. Provide a package name to " &
      "scaffold into a subdirectory, e.g. `dfkup pkg init " &
      pkgName & "`")

  let author =
    if yesMode: pkgAuthor()
    else: promptLine("Author", default = pkgAuthor()).strip()
  let version =
    if yesMode: "0.1.0"
    else: promptVersion("Initial version", "0.1.0")
  let description =
    if yesMode: "A new awesome kup package"
    else: promptLine("Package description",
      default = "A new awesome kup package").strip()
  let license =
    if yesMode: "MIT"
    else: promptLicense()

  createDir(projectRoot / "src")
  writeExampleIfNonExistent(projectRoot / "src" / (pkgName & ".kup"),
    KupMainTemplate.replace("@NAME@", pkgName).replace("@DESC@",
      description))
  createDir(projectRoot / "tests")
  writeExampleIfNonExistent(projectRoot / "tests" / (pkgName & ".test.kup"),
    KupTestTemplate.replace("@NAME@", pkgName))

  let manifest = KupManifestTemplate
    .replace("@NAME@", pkgName)
    .replace("@VERSION@", version)
    .replace("@DESC@", kupEscape(description))
    .replace("@LICENSE@", license)
    .replace("@AUTHOR@", kupEscape(author))
  writeFile(projectRoot / "package.kup", manifest)

  echo "Initialized package '" & pkgName & "' in " & projectRoot
  true
