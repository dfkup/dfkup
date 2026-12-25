import ../transformers
import std/[json, asyncdispatch, uri]
import pkg/chopchop/[types, browser, page, element, context, locator]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

proc objField(rt: Runtime, obj: Value, key: string): Value =
  let (v, found) = objGetOwn(rt, obj, key)
  if found: v else: emptyValue()

proc objFieldBool(rt: Runtime, obj: Value, key: string, default: bool): bool =
  let v = objField(rt, obj, key)
  if isEmpty(v) or not isBool(v): default
  else: boolValB(v)

proc objFieldInt(rt: Runtime, obj: Value, key: string, default: int): int =
  let v = objField(rt, obj, key)
  if isEmpty(v) or not isNumberVal(v): default
  else: int(intVal64(v))

proc objFieldStr(rt: Runtime, obj: Value, key: string, default: string): string =
  let v = objField(rt, obj, key)
  if isEmpty(v) or not isStringVal(v): default
  else: strVal(v)

# Every browser this process launched, so a script that never reaches its own
# `close(browser)` still tears Chrome down.
#
# A handle is handed to dfkup as a foreign pointer whose destructor is
# `GC_unref`, and a destructor's only job is to release the ref. Relying on it
# to also close the browser means an aborted or crashed script leaks a headless
# Chrome, which is what left a trail of orphans behind.
var liveBrowsers {.threadvar.}: seq[Browser]

proc closeBrowser(b: Browser) =
  ## Close `b` and stop tracking it. Safe to call twice.
  for i, tracked in liveBrowsers:
    if tracked == b:
      liveBrowsers.delete(i)
      break
  try:
    waitFor b.close()
  except CatchableError:
    discard # already gone, or never came up

proc closeAllBrowsers*() =
  ## Close every browser launched by this process.
  ##
  ## Called after the VM finishes, including when the script errored, so a
  ## failed run does not leave Chrome behind.
  for b in liveBrowsers:
    try:
      waitFor b.close()
    except CatchableError:
      discard
  liveBrowsers = @[]

proc trackBrowser(b: Browser): Browser {.discardable.} =
  liveBrowsers.add(b)
  b

proc foreignHandle[T](p: VmProcess, rt: Runtime, args: StackView,
    idx: int, default: T = nil): T =
  ## Read a foreign `T` handle out of `args`, or `default` if there isn't one.
  ##
  ## A handle can legitimately be missing: `querySelector` yields `nil` when the
  ## selector matches nothing, and dfkup hands that back as a nil value whose
  ## payload is nil. Casting that and calling through it dereferenced nil
  ## inside chopchop and took the process down, so every accessor checks first.
  let v = args[idx]
  if isObjectVal(v):
    result = unwrapForeign[T](p, rt, v)
    if result == nil:
      result = default
  else:
    result = default

proc initBrowser*(script: Script, module: Module, p: VmProcess) =
  block:
    let sysMod = module.systemModule()
    let ptrTarget = if sysMod != nil: sysMod.sym("pointer") else: nil
    discard newPointerType(module, "Browser", ptrTarget)
    discard newPointerType(module, "BrowserPage", ptrTarget)
    discard newPointerType(module, "BrowserCtx", ptrTarget)
    discard newPointerType(module, "BrowserElement", ptrTarget)
    discard newPointerType(module, "BrowserLocator", ptrTarget)

  #
  # Browser management
  #
  add("launchBrowser",
    returnTy = ttyPointer,
    returnTySym = module.sym"Browser",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let opts = defaultLaunchOptions()
      let b = trackBrowser(waitFor launchBrowser(opts))
      result = p.wrapForeign(rt, b)
    )

  add("launchBrowser",
    params = @[paramDef("options", ttyObject)],
    returnTy = ttyPointer,
    returnTySym = module.sym"Browser",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let o = args[0]
      let opts = LaunchOptions(
        headless: objFieldBool(rt, o, "headless", true),
        portNo: objFieldInt(rt, o, "port", 0)
      )
      let b = trackBrowser(waitFor launchBrowser(opts))
      result = p.wrapForeign(rt, b)
    )

  add("close",
    params = @[paramDef("browser", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let b = foreignHandle[Browser](p, rt, args, 0)
      if b == nil: return
      closeBrowser(b))

  #
  # Page management
  #
  add("newPage",
    params = @[paramDef("browser", ttyPointer)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserPage",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let b = foreignHandle[Browser](p, rt, args, 0)
      if b == nil: return
      let pg = waitFor b.newPage()
      result = p.wrapForeign(rt, pg)
    )

  add("goto",
    params = @[paramDef("page", ttyPointer), paramDef("url", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      waitFor pg.goto(strVal(args[1])))

  add("getTitle",
    params = @[paramDef("page", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return initValue("")
      result = initValue(waitFor pg.title()))

  add("getUrl",
    params = @[paramDef("page", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return initValue("")
      result = initValue(waitFor pg.url()))

  add("getContent",
    params = @[paramDef("page", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return initValue("")
      result = initValue(waitFor pg.content()))

  add("getScreenshot",
    params = @[paramDef("page", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return initValue("")
      result = initValue(waitFor pg.screenshot()))

  add("evaluate",
    params = @[paramDef("page", ttyPointer), paramDef("js", ttyString)],
    returnTy = ttyJson,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return initValue("")
      result = jsonToValue(rt, waitFor pg.evaluate(strVal(args[1]))))

  add("setViewport",
    params = @[paramDef("page", ttyPointer), paramDef("width", ttyInt), paramDef("height", ttyInt)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      waitFor pg.setViewport(intVal64(args[1]).int, intVal64(args[2]).int))

  add("addInitScript",
    params = @[paramDef("page", ttyPointer), paramDef("script", ttyString)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return initValue("")
      result = initValue(waitFor pg.addInitScript(strVal(args[1]))))

  #
  # DOM querying
  #
  add("querySelector",
    params = @[paramDef("page", ttyPointer), paramDef("selector", ttyString)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserElement",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      let el = waitFor pg.querySelector(strVal(args[1]))
      if el != nil:
        result = p.wrapForeign(rt, el)
      else:
        result = nullValue())

  add("waitForSelector",
    params = @[paramDef("page", ttyPointer), paramDef("selector", ttyString)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserElement",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      let el = waitFor pg.waitForSelector(strVal(args[1]))
      if el != nil:
        result = p.wrapForeign(rt, el)
      else:
        result = nullValue())

  #
  # Cookies
  #
  add("getCookies",
    params = @[paramDef("page", ttyPointer)],
    returnTy = ttyJson,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      let cs = waitFor pg.cookies()
      var arr = newJArray()
      for c in cs:
        arr.add(%*{"name": c.name, "value": c.value,
                    "domain": c.domain, "path": c.path,
                    "httpOnly": c.httpOnly, "secure": c.secure})
      result = jsonToValue(rt, arr))

  add("setCookie",
    params = @[paramDef("page", ttyPointer), paramDef("cookie", ttyObject)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      let o = args[1]
      var domain = objFieldStr(rt, o, "domain", "")
      if domain.len == 0:
        let pageUrl = waitFor pg.url()
        if pageUrl.len > 0:
          domain = parseUri(pageUrl).hostname
      let c = Cookie(
        name: objFieldStr(rt, o, "name", ""),
        value: objFieldStr(rt, o, "value", ""),
        domain: domain,
        path: objFieldStr(rt, o, "path", "/"),
        httpOnly: objFieldBool(rt, o, "httpOnly", false),
        secure: objFieldBool(rt, o, "secure", false)
      )
      waitFor pg.setCookie(c))

  add("deleteCookie",
    params = @[paramDef("page", ttyPointer), paramDef("name", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      waitFor pg.deleteCookie(strVal(args[1])))

  add("clearCookies",
    params = @[paramDef("page", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      waitFor pg.clearCookies())

  #
  # Storage
  #
  add("getLocalStorage",
    params = @[paramDef("page", ttyPointer), paramDef("key", ttyString)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return initValue("")
      result = initValue(waitFor pg.localStorage(strVal(args[1]))))

  add("setLocalStorage",
    params = @[paramDef("page", ttyPointer), paramDef("key", ttyString), paramDef("value", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      waitFor pg.setLocalStorage(strVal(args[1]), strVal(args[2])))

  #
  # ElementHandle actions
  #
  add("click",
    params = @[paramDef("el", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.click())

  add("dblclick",
    params = @[paramDef("el", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.dblclick())

  add("hover",
    params = @[paramDef("el", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.hover())

  add("typeText",
    params = @[paramDef("el", ttyPointer), paramDef("text", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.typeText(strVal(args[1])))

  add("press",
    params = @[paramDef("el", ttyPointer), paramDef("key", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.press(strVal(args[1])))

  add("getInnerText",
    params = @[paramDef("el", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return initValue("")
      result = initValue(waitFor el.innerText()))

  add("getInnerHTML",
    params = @[paramDef("el", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return initValue("")
      result = initValue(waitFor el.innerHTML()))

  add("getAttribute",
    params = @[paramDef("el", ttyPointer), paramDef("name", ttyString)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return initValue("")
      result = initValue(waitFor el.getAttribute(strVal(args[1]))))

  add("isVisible",
    params = @[paramDef("el", ttyPointer)],
    returnTy = ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return initValue(false)
      result = initValue(waitFor el.isVisible()))

  add("selectByValue",
    params = @[paramDef("el", ttyPointer), paramDef("value", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.selectByValue(strVal(args[1])))

  add("selectByLabel",
    params = @[paramDef("el", ttyPointer), paramDef("label", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.selectByLabel(strVal(args[1])))

  add("selectByIndex",
    params = @[paramDef("el", ttyPointer), paramDef("index", ttyInt)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let el = foreignHandle[ElementHandle](p, rt, args, 0)
      if el == nil: return
      waitFor el.selectByIndex(intVal64(args[1]).int))

  #
  # Locator API
  #
  add("locator",
    params = @[paramDef("page", ttyPointer), paramDef("selector", ttyString)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserLocator",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let pg = foreignHandle[Page](p, rt, args, 0)
      if pg == nil: return
      let loc = pg.locator(strVal(args[1]))
      result = p.wrapForeign(rt, loc)
    )

  add("locatorFilter",
    params = @[paramDef("loc", ttyPointer), paramDef("text", ttyString)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserLocator",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      let nloc = loc.filter(strVal(args[1]))
      result = p.wrapForeign(rt, nloc)
    )

  add("locatorFirst",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserLocator",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      let nloc = loc.first()
      result = p.wrapForeign(rt, nloc)
    )

  add("locatorLast",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserLocator",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      let nloc = loc.last()
      result = p.wrapForeign(rt, nloc)
    )

  add("locatorNth",
    params = @[paramDef("loc", ttyPointer), paramDef("index", ttyInt)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserLocator",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      let nloc = loc.nth(intVal64(args[1]).int)
      result = p.wrapForeign(rt, nloc)
    )

  #
  # Locator actions
  #
  add("locatorClick",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      waitFor loc.click())

  add("locatorHover",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      waitFor loc.hover())

  add("locatorTypeText",
    params = @[paramDef("loc", ttyPointer), paramDef("text", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      waitFor loc.typeText(strVal(args[1])))

  add("locatorPress",
    params = @[paramDef("loc", ttyPointer), paramDef("key", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      waitFor loc.press(strVal(args[1])))

  add("locatorFill",
    params = @[paramDef("loc", ttyPointer), paramDef("text", ttyString)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      waitFor loc.fill(strVal(args[1])))

  add("getLocatorInnerText",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return initValue("")
      result = initValue(waitFor loc.innerText()))

  add("getLocatorInnerHTML",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return initValue("")
      result = initValue(waitFor loc.innerHTML()))

  add("locatorGetAttribute",
    params = @[paramDef("loc", ttyPointer), paramDef("name", ttyString)],
    returnTy = ttyString,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return initValue("")
      result = initValue(waitFor loc.getAttribute(strVal(args[1]))))

  add("getLocatorCount",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyInt,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return
      let cnt = waitFor loc.count()
      result = initValue(cnt.int64))

  add("locatorIsVisible",
    params = @[paramDef("loc", ttyPointer)],
    returnTy = ttyBool,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let loc = foreignHandle[Locator](p, rt, args, 0)
      if loc == nil: return initValue(false)
      result = initValue(waitFor loc.isVisible()))

  #
  # BrowserContext
  #
  add("newContext",
    params = @[paramDef("browser", ttyPointer)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserCtx",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let b = foreignHandle[Browser](p, rt, args, 0)
      if b == nil: return
      let ctx = waitFor b.newContext()
      result = p.wrapForeign(rt, ctx)
    )

  add("contextNewPage",
    params = @[paramDef("ctx", ttyPointer)],
    returnTy = ttyPointer,
    returnTySym = module.sym"BrowserPage",
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let ctx = foreignHandle[BrowserContext](p, rt, args, 0)
      if ctx == nil: return
      let pg = waitFor ctx.newPage()
      result = p.wrapForeign(rt, pg)
    )

  add("contextClose",
    params = @[paramDef("ctx", ttyPointer)],
    returnTy = ttyVoid,
    impl = proc (rt: Runtime, args: StackView, argc: int): Value =
      let ctx = foreignHandle[BrowserContext](p, rt, args, 0)
      if ctx == nil: return
      waitFor ctx.close())
