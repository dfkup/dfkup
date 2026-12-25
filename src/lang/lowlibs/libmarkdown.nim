# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[json, options, strutils, tables]
import pkg/marvdown
import pkg/marvdown/parser
import pkg/openparser/[html, yaml]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  MarkdownDoc = ref object
    md: Markdown
    html: string
    rendered: bool

proc yamlNodeToJson(n: YamlNode): JsonNode =
  if n == nil:
    return newJNull()
  case n.kind
  of yamlNull: result = newJNull()
  of yamlBoolean: result = %(n.boolValue)
  of yamlInteger: result = %(n.intValue)
  of yamlFloat: result = %(n.floatValue)
  of yamlString: result = %(n.strValue)
  of yamlObject:
    result = newJObject()
    for k, v in n.objValue:
      result[k] = yamlNodeToJson(v)
  of yamlArray:
    result = newJArray()
    for item in n.arrValue:
      result.add(yamlNodeToJson(item))

proc optBool(opts: JsonNode, key: string, default: bool): bool =
  if opts != nil and opts.kind == JObject and opts.hasKey(key):
    try: opts[key].getBool()
    except CatchableError: default
  else: default

proc optStr(opts: JsonNode, key: string, default: string): string =
  if opts != nil and opts.kind == JObject and opts.hasKey(key):
    try: opts[key].getStr()
    except CatchableError: default
  else: default

proc buildOptions(opts: JsonNode): MarkdownOptions =
  result = MarkdownOptions(
    allowed: @[
      tagA, tagAbbr, tagB, tagBlockquote, tagBr,
      tagCode, tagDel, tagEm, tagH1, tagH2, tagH3, tagH4, tagH5, tagH6,
      tagHr, tagI, tagImg, tagLi, tagOl, tagP, tagPre, tagStrong, tagTable,
      tagTbody, tagTd, tagTh, tagThead, tagTr, tagUl, tagMark, tagSmall,
      tagSub, tagSup
    ],
    allowTagsByType: none(TagType),
    allowInlineStyle: optBool(opts, "inlineStyle", false),
    allowHtmlAttributes: optBool(opts, "htmlAttrs", false),
    enableAnchors: optBool(opts, "anchors", true),
    anchorIcon: optStr(opts, "anchorIcon", "🔗"),
    showFootnotes: true,
    htmlTableClasses: none(seq[string]),
    enableEmailAutolinks: optBool(opts, "emailAutolinks", false),
    enableComponents: optBool(opts, "components", false),
    componentBaseDir: optStr(opts, "baseDir", ""),
    customTransform: nil,
    lazyloadIframes: false,
    lazyloadVideos: false,
    lazyloadImages: false,
    parseYaml: optBool(opts, "parseYaml", true)
  )

proc getDoc(p: VmProcess, rt: Runtime, v: Value): MarkdownDoc =
  let doc = unwrapForeign[MarkdownDoc](p, rt, v)
  if doc == nil:
    raise newException(ValueError, "expected a markdown document")
  doc

proc ensureRendered(doc: MarkdownDoc) =
  ## Render once and cache: marvdown fills heading selectors during toHtml,
  ## so every selector-based getter must render first.
  if not doc.rendered:
    var m = doc.md
    doc.html = m.toHtml()
    doc.rendered = true

proc normMarkdownSource(s: string): string =
  ## CommonMark normalizes line endings to `\n` before parsing. Do the
  ## same here so CRLF input (e.g. a fixture checked out on Windows)
  ## parses identically: without this the `---` front-matter fence
  ## carries a `\r` and the header is silently missed.
  result = s.replace("\r\n", "\n").replace("\r", "\n")

proc initMarkdown*(script: Script, module: Module, p: VmProcess) =


  add("parseMarkdown", @[paramDef("source", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, MarkdownDoc(
        md: newMarkdown(normMarkdownSource(strVal(args[0]))))))

  add("parseMarkdown", @[paramDef("source", ttyString),
      paramDef("opts", ttyJson)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let opts = buildOptions(valueToJson(rt, args[1]))
      p.wrapForeign(rt, MarkdownDoc(
        md: newMarkdown(normMarkdownSource(strVal(args[0])), opts))))

  add("parseMarkdownFile", @[paramDef("path", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      p.wrapForeign(rt, MarkdownDoc(
        md: newMarkdown(normMarkdownSource(readFile(strVal(args[0])))))))

  add("parseMarkdownFile", @[paramDef("path", ttyString),
      paramDef("opts", ttyJson)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let opts = buildOptions(valueToJson(rt, args[1]))
      p.wrapForeign(rt, MarkdownDoc(
        md: newMarkdown(normMarkdownSource(readFile(strVal(args[0]))), opts))))

  add("getHtml", @[paramDef("doc", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let doc = p.getDoc(rt, args[0])
      ensureRendered(doc)
      newStr(rt, doc.html))

  add("getHeadings", @[paramDef("doc", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let doc = p.getDoc(rt, args[0])
      ensureRendered(doc)
      var arr = newJArray()
      for item in doc.md.getSelectorItems():
        var o = newJObject()
        o["level"] = %(item.level)
        o["anchor"] = %(item.anchor)
        o["title"] = %(item.title)
        arr.add(o)
      jsonToValue(rt, arr))

  add("getTitle", @[paramDef("doc", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let doc = p.getDoc(rt, args[0])
      ensureRendered(doc)
      newStr(rt, doc.md.getTitle()))

  add("getMeta", @[paramDef("doc", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let doc = p.getDoc(rt, args[0])
      let header = doc.md.getHeader()
      if header == nil:
        nullValue()
      else:
        var o = newJObject()
        for k, v in header:
          o[k] = yamlNodeToJson(v)
        jsonToValue(rt, o))

  add("hasHeadings", @[paramDef("doc", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let doc = p.getDoc(rt, args[0])
      ensureRendered(doc)
      newBool(doc.md.hasSelectors()))

  add("hasFootnotes", @[paramDef("doc", ttyPointer)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let doc = p.getDoc(rt, args[0])
      newBool(doc.md.hasFootnotes()))

  add("getJson", @[paramDef("doc", ttyPointer)], ttyJson,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let doc = p.getDoc(rt, args[0])
      jsonToValue(rt, parseJson(doc.md.toJson())))
