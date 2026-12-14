# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

## Full stdlib registry: wires every `std/<name>` implementation compiled
## into the dfkup binary.
##
## Mirrors carne's `std/all.nim`: the binary imports this module once, and
## each stdlib is registered with a cheap init-proc reference. The procs
## are only installed into a Script/Module when a script first imports
## that module (see `stdlib_loader`), not at startup.
##
## Imported by `src/dfkup.nim` only. Wasm and unit tests that import just
## the modules they need keep compiling only that subset.

# transformers FIRST (before std/ and vancode imports): it extends vancode's
# NodeKind (nkEnumDef...) via voodoo, and the extension only lands in vancode
# modules compiled after this import. `libllm` pulls in `compileutils`,
# which imports the host `lang/parser` transitively.
import ./transformers

import ./stdlib_loader

from ./lowlibs/libjson import initJson
from ./lowlibs/libstrings import initStrings
from ./lowlibs/libsequtils import initSequtils
from ./lowlibs/libregex import initRegex

from ./lowlibs/libyaml import initYaml
from ./lowlibs/libhttp import initHttp, setHttpHostVm
from ./lowlibs/libcli import initCliLib
from ./lowlibs/libconfig import initConfig
from ./lowlibs/libbrowser import initBrowser, closeAllBrowsers
from ./lowlibs/libtoml import initToml
from ./lowlibs/libuuid import initUuid
from ./lowlibs/libdotenv import initDotenv
from ./lowlibs/libcsv import initCsv
from ./lowlibs/libbson import initBson
from ./lowlibs/libcolors import initColors
from ./lowlibs/libqr import initQr
from ./lowlibs/libnanoid import initNanoId
from ./lowlibs/libllm import initLlm
from ./lowlibs/libhttpclient import initHttpClient
from ./lowlibs/libxml import initXml
from ./lowlibs/libfeed import initFeed
from ./lowlibs/libical import initIcal
from ./lowlibs/libcss import initCss
from ./lowlibs/libsvg import initSvg
from ./lowlibs/libmarkdown import initMarkdown
from ./lowlibs/libstrongpwd import initStrongpwd
from ./lowlibs/libtwofa import initTwofa
from ./lowlibs/libfswatch import initFswatch
from ./lowlibs/libalgos import initAlgos
from ./lowlibs/libbench import initBench
from ./lowlibs/libdate import initDate
from ./lowlibs/liblocale import initLocale
from ./lowlibs/libvcard import initVcard
from ./lowlibs/libplist import initPlist
from ./lowlibs/libfuzzy import initFuzzy
from ./lowlibs/libdiff import initDiff
from ./lowlibs/libhtml import initHtml
from ./lowlibs/libpath import initPath
from ./lowlibs/libtest import initTest

registerStdlib("json", initJson)
registerStdlib("strings", initStrings)
registerStdlib("sequtils", initSequtils)
registerStdlib("regex", initRegex)
registerStdlib("yaml", initYaml)
registerStdlib("http", initHttp)
registerStdlib("cli", initCliLib)
registerStdlib("config", initConfig)
registerStdlib("browser", initBrowser)
registerStdlib("toml", initToml)
registerStdlib("uuid", initUuid)
registerStdlib("dotenv", initDotenv)
registerStdlib("csv", initCsv)
registerStdlib("bson", initBson)
registerStdlib("colors", initColors)
registerStdlib("qr", initQr)
registerStdlib("nanoid", initNanoId)
registerStdlib("llm", initLlm)
registerStdlib("httpclient", initHttpClient)
registerStdlib("xml", initXml)
registerStdlib("feed", initFeed)
registerStdlib("ical", initIcal)
registerStdlib("css", initCss)
registerStdlib("svg", initSvg)
registerStdlib("markdown", initMarkdown)
registerStdlib("strongpwd", initStrongpwd)
registerStdlib("twofa", initTwofa)
registerStdlib("fswatch", initFswatch)
registerStdlib("algos", initAlgos)
registerStdlib("bench", initBench)
registerStdlib("date", initDate)
registerStdlib("locale", initLocale)
registerStdlib("vcard", initVcard)
registerStdlib("plist", initPlist)
registerStdlib("fuzzy", initFuzzy)
registerStdlib("diff", initDiff)
registerStdlib("html", initHtml)
registerStdlib("path", initPath)
registerStdlib("test", initTest)

registerStdlibCleanup(closeAllBrowsers)
registerStdlibVmHook(setHttpHostVm)
