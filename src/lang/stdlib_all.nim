# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# Stdlib registry (new-backend baseline): wires the `std/<name>`
# implementations ported so far into the dfkup binary. Remaining
# modules join this registry as their ports land (see
# plans/vanjit-migration-spikes.md); until then importing one fails
# with the frontend's unknown-stdlib error.
#
# Mirrors carne's `std/all.nim`: the binary imports this module once,
# and each stdlib is registered with a cheap init-proc reference. The
# procs are only installed into a Script/Module when a script first
# imports that module (see `stdlib_loader`), not at startup.
#
# Imported by `src/dfkup.nim` only. Wasm and unit tests that import just
# the modules they need keep compiling only that subset.

# transformers FIRST (before std/ and vancode imports): it extends vancode's
# NodeKind (nkEnumDef...) via voodoo, and the extension only lands in vancode
# modules compiled after this import.
import ./transformers

import ./stdlib_loader

from ./lowlibs/libjson import initJson
from ./lowlibs/libstrings import initStrings
from ./lowlibs/libsequtils import initSequtils
from ./lowlibs/libregex import initRegex
from ./lowlibs/libconfig import initConfig
from ./lowlibs/libhtml import initHtml
from ./lowlibs/libnanoid import initNanoId
from ./lowlibs/libplist import initPlist
from ./lowlibs/libdotenv import initDotenv
from ./lowlibs/libbench import initBench
from ./lowlibs/libcli import initCliLib
from ./lowlibs/libdiff import initDiff
from ./lowlibs/libcsv import initCsv
from ./lowlibs/libfuzzy import initFuzzy
from ./lowlibs/libcolors import initColors
from ./lowlibs/libsvg import initSvg
from ./lowlibs/libstrongpwd import initStrongpwd
from ./lowlibs/libical import initIcal
from ./lowlibs/libtoml import initToml
from ./lowlibs/libcss import initCss
from ./lowlibs/liblocale import initLocale
from ./lowlibs/libxml import initXml
from ./lowlibs/libpath import initPath
from ./lowlibs/liburl import initUrl
from ./lowlibs/libyaml import initYaml
from ./lowlibs/libvcard import initVcard
from ./lowlibs/libfeed import initFeed
from ./lowlibs/libmarkdown import initMarkdown
from ./lowlibs/libdate import initDate
from ./lowlibs/libuuid import initUuid
from ./lowlibs/libtwofa import initTwofa
from ./lowlibs/libfswatch import initFswatch
from ./lowlibs/libalgos import initAlgos
from ./lowlibs/libqr import initQr
from ./lowlibs/libhttp import initHttp, setHttpHostVm
from ./lowlibs/libtest import initTest
from ./lowlibs/libbrowser import initBrowser, closeAllBrowsers
from ./lowlibs/libhttpclient import initHttpClient
from ./lowlibs/libws import initWs
from ./lowlibs/libtcp import initTcp
from ./lowlibs/libudp import initUdp
from ./lowlibs/libllm import initLlm
from ./lowlibs/libbson import initBson
from ./lowlibs/libdb import initDb

registerStdlib("json", initJson)
registerStdlib("strings", initStrings)
registerStdlib("sequtils", initSequtils)
registerStdlib("regex", initRegex)
registerStdlib("config", initConfig)
registerStdlib("html", initHtml)
registerStdlib("nanoid", initNanoId)
registerStdlib("plist", initPlist)
registerStdlib("dotenv", initDotenv)
registerStdlib("bench", initBench)
registerStdlib("cli", initCliLib)
registerStdlib("diff", initDiff)
registerStdlib("csv", initCsv)
registerStdlib("fuzzy", initFuzzy)
registerStdlib("colors", initColors)
registerStdlib("svg", initSvg)
registerStdlib("strongpwd", initStrongpwd)
registerStdlib("ical", initIcal)
registerStdlib("toml", initToml)
registerStdlib("css", initCss)
registerStdlib("locale", initLocale)
registerStdlib("xml", initXml)
registerStdlib("path", initPath)
registerStdlib("url", initUrl)
registerStdlib("yaml", initYaml)
registerStdlib("vcard", initVcard)
registerStdlib("feed", initFeed)
registerStdlib("markdown", initMarkdown)
registerStdlib("date", initDate)
registerStdlib("uuid", initUuid)
registerStdlib("twofa", initTwofa)
registerStdlib("fswatch", initFswatch)
registerStdlib("algos", initAlgos)
registerStdlib("qr", initQr)
registerStdlib("http", initHttp)
registerStdlib("test", initTest)
registerStdlib("browser", initBrowser)
registerStdlib("httpclient", initHttpClient)
registerStdlib("ws", initWs)
registerStdlib("tcp", initTcp)
registerStdlib("udp", initUdp)
registerStdlib("llm", initLlm)
registerStdlib("bson", initBson)
registerStdlib("db", initDb)

registerStdlibCleanup(closeAllBrowsers)

registerStdlibVmHook(setHttpHostVm)
