# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup

import ../transformers
import std/[strutils]
import pkg/openparser/uuid
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

type
  Node6 = array[6, byte]

  UuidBindError* = object of ValueError

proc variantName(v: UuidVariant): string =
  ## Human-readable name for a UUID variant.
  case v
  of variantNCS: "ncs"
  of variantRFC4122: "rfc4122"
  of variantMicrosoft: "microsoft"
  of variantFuture: "future"

proc hexToBytes(s: string, dest: var openArray[byte], what: string) =
  ## Decode `s` as lowercase hex into `dest`, which must be exactly
  ## `dest.len` bytes.
  if s.len != dest.len * 2:
    raise newException(UuidBindError,
      what & " needs " & $(dest.len * 2) & " hex characters, got " & $s.len)
  for i in 0 ..< dest.len:
    try:
      dest[i] = byte(parseHexInt(s[i * 2 .. i * 2 + 1]))
    except ValueError:
      raise newException(UuidBindError,
        what & " is not valid hex: " & s)

proc hexToBytes16(s: string): UuidBytes =
  ## Decode a 32-character hex string into 16 UUID bytes.
  if s.len != 32:
    raise newException(UuidBindError,
      "uuid v8 needs 32 hex characters, got " & $s.len)
  for i in 0 ..< 16:
    try:
      result[i] = byte(parseHexInt(s[i * 2 .. i * 2 + 1]))
    except ValueError:
      raise newException(UuidBindError, "uuid v8 data is not valid hex: " & s)

proc bytesToHex(b: openArray[byte]): string =
  ## Encode bytes as lowercase hex.
  result = newStringOfCap(b.len * 2)
  for c in b:
    result.add toHex(int(c), 2).toLowerAscii()

proc toNode(s: string): Node6 =
  ## Decode a MAC address / node id, or return zeros for a blank string.
  if s.len == 0: return
  hexToBytes(s, result, "uuid node id")

proc nodeArg(args: StackView, argc: int): Node6 =
  ## Read the optional node id argument, falling back to a random one.
  # `StackView` is an unchecked view, so the bound is `argc` rather than a
  # length on the pointer.
  if argc >= 1:
    if isStringVal(args[0]):
      return toNode(strVal(args[0]))
    if isInt32(args[0]):
      return toNode($intVal64(args[0]))
  result = toNode("")

proc namespaceArg(s: string): Uuid =
  ## Resolve a namespace to its UUID. Accepts one of the RFC 4122 names
  ## ("dns", "url", "oid", "x500") or a namespace UUID literal.
  if s.len == 0: return parseUuid($nsDNS)
  case s.toLowerAscii
  of "dns": parseUuid($nsDNS)
  of "url": parseUuid($nsURL)
  of "oid": parseUuid($nsOID)
  of "x500": parseUuid($nsX500)
  else: parseUuid(s)

proc initUuid*(script: Script, module: Module, p: VmProcess) =


  #
  # Generation
  #

  add("uuidV1",
    @[paramDef("node", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV1(nodeArg(args, argc))))

  add("uuidV2",
    @[paramDef("domain", ttyInt), paramDef("localId", ttyInt)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV2(byte(intVal64(args[0]).int and 0xFF),
        uint32(intVal64(args[1]).int and 0xFFFFFFFF))))

  add("uuidV3",
    @[paramDef("name", ttyString),
      paramDef("namespace", ttyString, newStr(p.session.rt, "dns"))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV3(namespaceArg(strVal(args[1])),
        strVal(args[0]))))

  add("uuidV4", @[], ttyString, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV4()))

  add("uuidV5",
    @[paramDef("name", ttyString),
      paramDef("namespace", ttyString, newStr(p.session.rt, "dns"))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV5(namespaceArg(strVal(args[1])),
        strVal(args[0]))))

  add("uuidV6",
    @[paramDef("node", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV6(nodeArg(args, argc))))

  add("uuidV7", @[], ttyString, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV7()))

  add("uuidV8", @[paramDef("data", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $newUuidV8(hexToBytes16(strVal(args[0])))))

  add("nilUuid", @[], ttyString, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $nilUuid()))

  #
  # Namespaces
  #

  add("uuidNsDns", @[], ttyString, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $parseUuid($nsDNS)))

  add("uuidNsUrl", @[], ttyString, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $parseUuid($nsURL)))

  add("uuidNsOid", @[], ttyString, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $parseUuid($nsOID)))

  add("uuidNsX500", @[], ttyString, proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $parseUuid($nsX500)))

  # Resolve a namespace name to its UUID, e.g. "dns" or "URL".
  add("uuidNamespace", @[
      paramDef("name", ttyString, newStr(p.session.rt, "dns"))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $namespaceArg(strVal(args[0]))))

  #
  # Inspection
  #

  add("parseUuid", @[paramDef("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $parseUuid(strVal(args[0]))))

  add("isValidUuid", @[paramDef("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newBool(isValidUuid(strVal(args[0]))))

  add("uuidVersion", @[paramDef("s", ttyString)], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newInt(parseUuid(strVal(args[0])).version().int64))

  add("uuidVariant", @[paramDef("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, variantName(parseUuid(strVal(args[0])).variant())))

  add("isNilUuid", @[paramDef("s", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newBool(parseUuid(strVal(args[0])).isNil()))

  add("uuidEquals",
    @[paramDef("a", ttyString), paramDef("b", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(parseUuid(strVal(args[0])) ==
        parseUuid(strVal(args[1]))))

  #
  # Bytes and hex
  #

  add("uuidBytes", @[paramDef("s", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, bytesToHex(parseUuid(strVal(args[0])).bytes)))

  add("uuidFromHex", @[paramDef("hex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = newStr(rt, $parseUuid(strVal(args[0]))))
