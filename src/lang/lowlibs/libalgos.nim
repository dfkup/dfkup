# DFkup - A fast scripting language for cool kids!
#
# (c) 2026 George Lemon | LGPLv3 License
#          Made by Humans from OpenPeeps
#          https://dfkup.dev
#          https://github.com/dfkup/dfkup
#
# `std/algos` is the dfkup front end to nimcypher, a pure-Nim port of
# Monocypher 4.0.3 plus AES, RSA and ECDSA. It is dfkup's main cryptographic
# library.
#
# Conventions, applied uniformly across the whole surface:
#
#   * Binary values cross the boundary as *hex strings*, never as dfkup
#     arrays. So `keyHex`, `nonceHex`, `sigHex`, and a `...Hex` suffix on
#     anything that returns bytes. Strings themselves are byte-transparent,
#     so `bytesToHex`/`hexToBytes` move between the two representations.
#   * Anything stateful (an incremental hash, an AEAD stream, an RSA or EC
#     key) is an opaque handle. dfkup has no user types, so these come back
#     as `ttyPointer` boxes tagged with the family name, and `getState`
#     rejects a handle of the wrong family with a readable error instead of
#     reinterpreting the bytes.
#   * Anything with more than one meaningful field comes back as a *packed
#     string*: the parts joined with "." in a fixed order, hex throughout.
#     So a key pair is `"<secretHex>.<publicHex>"`. Nothing here returns json,
#     because dfkup cannot turn a json value back into a string, and a key
#     pair whose fields you cannot feed to `seal` would be useless.
#
# Packed formats, all dot-separated hex:
#
#   seal / gcmSealHex   nonce . mac/tag . cipherText
#   x25519KeyPair       secret . public
#   generateSigningKeyPair  public . secret
#   keyPairFromPasswordHex   secret . public . salt
#   aeadEncryptHex      cipherText . mac
#   aesGcmEncryptHex    cipherText . tag
#   rsaPublicKeyToHex   n . e
#   rsaPrivateKeyToHex  n . e . d . p . q . dp . dq . qinv
#   ecPublicKeyToHex    curve . x . y
#   ecPrivateKeyToHex   curve . d

import ../transformers
import std/[strutils, options]
import pkg/bigints
import pkg/nimcypher/[utils, secret, hash, encrypt, aes, sign, password]
import pkg/nimcypher/[rsa as rsaHigh, ecdsa as ecHigh]
import pkg/vancode/abi/value
import pkg/vancode/frontend/symbols

import ../valuebridge
import ../vmprocess

# ---------------------------------------------------------------------------
# Byte / hex plumbing
# ---------------------------------------------------------------------------

proc hexDecode(s: string): seq[byte] =
  ## Decode a hex string. Raises with a dfkup-friendly message on garbage.
  if s.len mod 2 != 0:
    raise newException(ValueError, "hex string must have an even length")
  try:
    let decoded = parseHexStr(s)
    result = newSeq[byte](decoded.len)
    for i, c in decoded:
      result[i] = byte(c)
  except ValueError:
    raise newException(ValueError, "invalid hex string")

proc hexEncode(data: openArray[byte]): string = toHex(data)

proc hexEncode(s: string): string =
  ## A dfkup string is already a byte buffer, so this is `toHex` over it.
  toHex(toBytes(s))

proc fixedBytes(s: string, len: static int, what: string): array[len, uint8] =
  ## Decode exactly `len` bytes of hex, with an error that names the field
  ## rather than just "invalid hex length".
  let b = hexDecode(s)
  if b.len != len:
    raise newException(ValueError,
      what & " must be " & $len & " bytes (" & $(len * 2) &
      " hex chars), got " & $b.len)
  toArray[len](b)

proc key32FromHex(s: string): Key32 =
  fixedBytes(s, 32, "key")

proc nonce24FromHex(s: string): Nonce24 =
  fixedBytes(s, 24, "nonce")

proc mac16FromHex(s: string): Mac16 =
  fixedBytes(s, 16, "mac")

proc aesKeyFromHex(s: string): seq[byte] =
  ## AES accepts 128/192/256-bit keys; return the bytes and let the caller
  ## validate the length so the error names the mode in play.
  let b = hexDecode(s)
  if b.len notin {16, 24, 32}:
    raise newException(ValueError,
      "AES key must be 16, 24 or 32 bytes, got " & $b.len)
  b

proc randomHex(n: int): string =
  ## `randomBytes` needs a compile-time size, so fill a runtime-length buffer
  ## a 32-byte chunk at a time.
  if n < 1:
    raise newException(ValueError, "byte count must be at least 1")
  if n > 65536:
    raise newException(ValueError, "byte count must be at most 65536")
  var raw = newString(n)
  var i = 0
  while i < n:
    for b in randomBytes[32]():
      if i >= n: break
      raw[i] = char(b)
      inc i
  result = toHex(toBytes(raw))

# ---------------------------------------------------------------------------
# Opaque handles
# ---------------------------------------------------------------------------


type
  StateBox[T] = ref object
    ## Boxes a stateful nimcypher value so dfkup can hold on to it. The
    ## `tag` rides along so `getState` can reject a mismatched handle.
    state: T
    tag: string

proc wrapState[T](p: VmProcess, rt: Runtime, s: T, tag: string): Value =
  p.wrapForeign(rt, StateBox[T](state: s, tag: tag))

proc getState[T](p: VmProcess, rt: Runtime, v: Value,
    expectTag: string): var T =
  ## Recover the boxed state, or raise rather than reinterpret foreign bytes.
  let box = unwrapForeign[StateBox[T]](p, rt, v)
  if box == nil:
    raise newException(ValueError, expectTag & " handle expected")
  if box.tag != expectTag:
    raise newException(ValueError,
      expectTag & " handle expected, got a " & box.tag & " handle")
  result = box.state

# ---------------------------------------------------------------------------
# BigInt (RSA / EC) hex serialization
# ---------------------------------------------------------------------------

proc bigToHex(a: BigInt, width: int): string =
  ## Big-endian hex, left-padded to exactly `width` bytes. The padding is what
  ## makes a round trip stable: without it `n` and `0n` are the same BigInt
  ## but different key encodings.
  var s = toString(a, 16)
  if s.len > width * 2:
    raise newException(ValueError, "integer does not fit in " & $width & " bytes")
  result = repeat('0', width * 2 - s.len) & s

proc bigFromHex(s: string, width: int, what: string): BigInt =
  if s.len != width * 2:
    raise newException(ValueError,
      what & " must be " & $width & " bytes (" & $(width * 2) & " hex chars)")
  for c in s:
    if c notin HexDigits:
      raise newException(ValueError, "invalid hex string")
  result = initBigInt(s, 16)

# ---------------------------------------------------------------------------
# Enum parsing for the string-keyed algorithm selectors
# ---------------------------------------------------------------------------

proc parseCurve(s: string): EcCurve =
  case s.toLowerAscii()
  of "p256", "secp256r1", "prime256v1": EcCurve.P256
  of "p384", "secp384r1": EcCurve.P384
  of "p521", "secp521r1": EcCurve.P521
  of "secp256k1", "k256": EcCurve.Secp256k1
  else:
    raise newException(ValueError,
      "unknown curve '" & s & "' (use P256, P384, P521 or Secp256k1)")

proc curveWidths(c: EcCurve): tuple[coord, order: int] =
  case c
  of EcCurve.P256: (32, 32)
  of EcCurve.P384: (48, 48)
  of EcCurve.P521: (66, 66)
  of EcCurve.Secp256k1: (32, 32)

proc parseRsaHash(s: string): rsaHigh.RsaHash =
  case s.toLowerAscii()
  of "sha1": rsaHigh.RsaHash.rhSha1
  of "sha256": rsaHigh.RsaHash.rhSha256
  of "sha384": rsaHigh.rhSha384
  of "sha512": rsaHigh.rhSha512
  else:
    raise newException(ValueError,
      "unknown RSA hash '" & s & "' (use SHA1, SHA256, SHA384 or SHA512)")

# ---------------------------------------------------------------------------
# Packed sealed-message formats
# ---------------------------------------------------------------------------

proc pack3(a, b, c: openArray[byte]): string =
  hexEncode(a) & "." & hexEncode(b) & "." & hexEncode(c)

proc unpack(packed: string, count: int, what: string): seq[string] =
  ## Split a packed value and insist on the expected field count, so a
  ## truncated or hand-edited blob fails with a name instead of a cast error.
  let parts = packed.split('.')
  if parts.len != count:
    raise newException(ValueError,
      what & " must have " & $count & " '.'-separated parts, got " & $parts.len)
  result = parts

proc unpack3(packed: string, what: string): tuple[a, b, c: string] =
  let parts = unpack(packed, 3, what)
  (parts[0], parts[1], parts[2])

proc initAlgos*(script: Script, module: Module, p: VmProcess) =


  # -------------------------------------------------------------------------
  # Encoding and randomness
  # -------------------------------------------------------------------------

  add("genKey32", @[], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(randomHex(32)))

  add("genKeyHex", @[
      paramDef("nbytes", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(randomHex(intVal64(args[0]).int)))

  add("genSaltHex", @[
      paramDef("nbytes", ttyInt, initValue(16'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(randomHex(intVal64(args[0]).int)))

  add("genNonceHex", @[], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## A fresh 24-byte XChaCha20 nonce.
      result = initValue(randomHex(24)))

  add("bytesToHex", @[paramDef("bytes", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(strVal(args[0]))))

  add("hexToBytes", @[paramDef("hex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(toString(hexDecode(strVal(args[0])))))

  add("constantTimeEqual", @[paramDef("a", ttyString),
      paramDef("b", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(constantTimeEqual(toBytes(strVal(args[0])),
        toBytes(strVal(args[1])))))

  add("constantTimeEqualHex", @[paramDef("aHex", ttyString),
      paramDef("bHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Constant-time compare of two hex digests, e.g. a MAC check.
      result = initValue(constantTimeEqual(hexDecode(strVal(args[0])),
        hexDecode(strVal(args[1])))))

  # -------------------------------------------------------------------------
  # One-shot hashing
  # -------------------------------------------------------------------------

  add("blakeHex", @[paramDef("msg", ttyString),
      paramDef("size", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(blakeHex(strVal(args[0]), intVal64(args[1]).int)))

  add("blakeKeyedHex", @[paramDef("msg", ttyString),
      paramDef("keyHex", ttyString),
      paramDef("size", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(blakeKeyedHex(strVal(args[0]),
        toString(hexDecode(strVal(args[1]))), intVal64(args[2]).int)))

  add("sha512Hex", @[paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sha512Hex(strVal(args[0]))))

  add("sha256Hex", @[paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sha256Hex(strVal(args[0]))))

  add("sha384Hex", @[paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sha384Hex(strVal(args[0]))))

  add("md5Hex", @[paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## MD5 is here for legacy checksums only. Never use it for security.
      result = initValue(md5Hex(strVal(args[0]))))

  add("hmacSha1Hex", @[paramDef("keyHex", ttyString),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sha1HmacHex(hexDecode(strVal(args[0])),
        toBytes(strVal(args[1])))))

  add("hmacSha256Hex", @[paramDef("keyHex", ttyString),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sha256HmacHex(hexDecode(strVal(args[0])),
        toBytes(strVal(args[1])))))

  add("hmacSha384Hex", @[paramDef("keyHex", ttyString),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sha384HmacHex(hexDecode(strVal(args[0])),
        toBytes(strVal(args[1])))))

  add("hmacSha512Hex", @[paramDef("keyHex", ttyString),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(sha512HmacHex(hexDecode(strVal(args[0])),
        toBytes(strVal(args[1])))))

  add("hmacMd5Hex", @[paramDef("keyHex", ttyString),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(md5HmacHex(hexDecode(strVal(args[0])),
        toBytes(strVal(args[1])))))

  add("verifyDigestHex", @[paramDef("aHex", ttyString),
      paramDef("bHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Constant-time digest comparison.
      result = initValue(verifyDigest(hexDecode(strVal(args[0])),
        hexDecode(strVal(args[1])))))

  # -------------------------------------------------------------------------
  # xxHash (non-cryptographic)
  # -------------------------------------------------------------------------

  add("xxh32", @[paramDef("data", ttyString),
      paramDef("seed", ttyInt, initValue(0'i64))], ttyInt,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(int64(xxh32(strVal(args[0]),
        uint32(intVal64(args[1]).int)))))

  add("xxh32Hex", @[paramDef("data", ttyString),
      paramDef("seed", ttyInt, initValue(0'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(xxh32Hex(strVal(args[0]),
        uint32(intVal64(args[1]).int))))

  add("xxh64Hex", @[paramDef("data", ttyString),
      paramDef("seed", ttyInt, initValue(0'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Hex rather than an integer: a 64-bit hash does not fit a dfkup int.
      result = initValue(xxh64Hex(strVal(args[0]),
        uint64(intVal64(args[1]).int))))

  add("xxh3Hex", @[paramDef("data", ttyString),
      paramDef("seed", ttyInt, initValue(0'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(xxh3_64bitsHex(strVal(args[0]),
        uint64(intVal64(args[1]).int))))

  add("xxh128Hex", @[paramDef("data", ttyString),
      paramDef("seed", ttyInt, initValue(0'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(xxh128Hex(strVal(args[0]),
        uint64(intVal64(args[1]).int))))

  # -------------------------------------------------------------------------
  # Key derivation (HKDF)
  # -------------------------------------------------------------------------

  add("hkdfSha512Hex", @[paramDef("ikm", ttyString),
      paramDef("salt", ttyString), paramDef("info", ttyString),
      paramDef("len", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let okm = hkdfSha512(strVal(args[0]), strVal(args[1]),
        strVal(args[2]), intVal64(args[3]).int)
      result = initValue(hexEncode(okm)))

  add("hkdfSha256Hex", @[paramDef("ikm", ttyString),
      paramDef("salt", ttyString), paramDef("info", ttyString),
      paramDef("len", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let okm = hkdfSha256(strVal(args[0]), strVal(args[1]),
        strVal(args[2]), intVal64(args[3]).int)
      result = initValue(hexEncode(okm)))

  add("hkdfSha384Hex", @[paramDef("ikm", ttyString),
      paramDef("salt", ttyString), paramDef("info", ttyString),
      paramDef("len", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let okm = hkdfSha384(strVal(args[0]), strVal(args[1]),
        strVal(args[2]), intVal64(args[3]).int)
      result = initValue(hexEncode(okm)))

  add("hkdfExpandSha512Hex", @[paramDef("prk", ttyString),
      paramDef("info", ttyString),
      paramDef("len", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(hkdfExpandSha512(strVal(args[0]),
        strVal(args[1]), intVal64(args[2]).int))))

  add("hkdfExpandSha256Hex", @[paramDef("prk", ttyString),
      paramDef("info", ttyString),
      paramDef("len", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(hkdfExpandSha256(strVal(args[0]),
        strVal(args[1]), intVal64(args[2]).int))))

  add("hkdfExpandSha384Hex", @[paramDef("prk", ttyString),
      paramDef("info", ttyString),
      paramDef("len", ttyInt, initValue(32'i64))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(hkdfExpandSha384(strVal(args[0]),
        strVal(args[1]), intVal64(args[2]).int))))

  # -------------------------------------------------------------------------
  # Incremental hashing
  #
  # Each family is `newX` / `xUpdate` / `xFinishHex`. The handle carries the
  # running state, so a large file can be hashed without holding it in
  # memory or building one huge dfkup string.
  # -------------------------------------------------------------------------

  add("newBlake2b", @[
      paramDef("size", ttyInt, initValue(32'i64))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initBlake2b(intVal64(args[0]).int), "BLAKE2B"))

  add("newBlake2bKeyed", @[paramDef("keyHex", ttyString),
      paramDef("size", ttyInt, initValue(32'i64))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initBlake2bKeyed(toString(hexDecode(strVal(args[0]))),
        intVal64(args[1]).int), "BLAKE2B"))

  add("blake2bUpdate", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Blake2b](p, rt, args[0], "BLAKE2B")
      st.update(strVal(args[1])))

  add("blake2bFinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Blake2b](p, rt, args[0], "BLAKE2B").finishHex()))

  add("newSha512", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initSha512(), "SHA512"))

  add("sha512Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Sha512State](p, rt, args[0], "SHA512")
      st.update(strVal(args[1])))

  add("sha512FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Sha512State](p, rt, args[0], "SHA512").finishHex()))

  add("newSha256", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initSha256(), "SHA256"))

  add("sha256Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Sha256State](p, rt, args[0], "SHA256")
      st.update(strVal(args[1])))

  add("sha256FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Sha256State](p, rt, args[0], "SHA256").finishHex()))

  add("newSha384", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initSha384(), "SHA384"))

  add("sha384Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Sha384State](p, rt, args[0], "SHA384")
      st.update(strVal(args[1])))

  add("sha384FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Sha384State](p, rt, args[0], "SHA384").finishHex()))

  add("newMd5", @[], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initMd5(), "MD5"))

  add("md5Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Md5State](p, rt, args[0], "MD5")
      st.update(strVal(args[1])))

  add("md5FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Md5State](p, rt, args[0], "MD5").finishHex()))

  add("newHmacSha512", @[paramDef("keyHex", ttyString)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initSha512Hmac(hexDecode(strVal(args[0]))),
        "SHA512HMAC"))

  add("hmacSha512Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Sha512HmacState](p, rt, args[0], "SHA512HMAC")
      st.update(strVal(args[1])))

  add("hmacSha512FinishHex", @[paramDef("h", ttyPointer)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Sha512HmacState](p, rt, args[0],
        "SHA512HMAC").finishHex()))

  add("newHmacSha256", @[paramDef("keyHex", ttyString)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initSha256Hmac(hexDecode(strVal(args[0]))),
        "SHA256HMAC"))

  add("hmacSha256Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Sha256HmacState](p, rt, args[0], "SHA256HMAC")
      st.update(strVal(args[1])))

  add("hmacSha256FinishHex", @[paramDef("h", ttyPointer)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Sha256HmacState](p, rt, args[0],
        "SHA256HMAC").finishHex()))

  add("newHmacSha384", @[paramDef("keyHex", ttyString)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initSha384Hmac(hexDecode(strVal(args[0]))),
        "SHA384HMAC"))

  add("hmacSha384Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Sha384HmacState](p, rt, args[0], "SHA384HMAC")
      st.update(strVal(args[1])))

  add("hmacSha384FinishHex", @[paramDef("h", ttyPointer)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Sha384HmacState](p, rt, args[0],
        "SHA384HMAC").finishHex()))

  add("newHmacMd5", @[paramDef("keyHex", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initMd5Hmac(hexDecode(strVal(args[0]))), "MD5HMAC"))

  add("hmacMd5Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Md5HmacState](p, rt, args[0], "MD5HMAC")
      st.update(strVal(args[1])))

  add("hmacMd5FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Md5HmacState](p, rt, args[0], "MD5HMAC").finishHex()))

  add("newXxh32", @[
      paramDef("seed", ttyInt, initValue(0'i64))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initXxh32(uint32(intVal64(args[0]).int)), "XXH32"))

  add("xxh32Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Xxh32](p, rt, args[0], "XXH32")
      st.update(strVal(args[1])))

  add("xxh32FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Xxh32](p, rt, args[0], "XXH32").finishHex()))

  add("newXxh64", @[
      paramDef("seed", ttyInt, initValue(0'i64))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initXxh64(uint64(intVal64(args[0]).int)), "XXH64"))

  add("xxh64Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Xxh64](p, rt, args[0], "XXH64")
      st.update(strVal(args[1])))

  add("xxh64FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Xxh64](p, rt, args[0], "XXH64").finishHex()))

  add("newXxh3", @[
      paramDef("seed", ttyInt, initValue(0'i64))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initXxh3_64(uint64(intVal64(args[0]).int)), "XXH3"))

  add("xxh3Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Xxh3_64](p, rt, args[0], "XXH3")
      st.update(strVal(args[1])))

  add("xxh3FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Xxh3_64](p, rt, args[0], "XXH3").finishHex()))

  add("newXxh128", @[
      paramDef("seed", ttyInt, initValue(0'i64))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, initXxh3_128(uint64(intVal64(args[0]).int)), "XXH128"))

  add("xxh128Update", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[Xxh3_128](p, rt, args[0], "XXH128")
      st.update(strVal(args[1])))

  add("xxh128FinishHex", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(getState[Xxh3_128](p, rt, args[0], "XXH128").finishHex()))

  # -------------------------------------------------------------------------
  # X25519 key exchange
  # -------------------------------------------------------------------------

  add("x25519KeyPair", @[], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## {"secret": hex, "public": hex}
      let (secretKey, publicKey) = x25519KeyPair()
      result = initValue(hexEncode(secretKey) & "." & hexEncode(publicKey)))

  add("x25519KeyPairFromSecret", @[
      paramDef("secretHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let (secretKey, publicKey) = x25519KeyPair(key32FromHex(strVal(args[0])))
      result = initValue(hexEncode(secretKey) & "." & hexEncode(publicKey)))

  add("x25519SecretOf", @[paramDef("packed", ttyString)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(unpack(strVal(args[0]), 2, "X25519 key pair")[0]))

  add("x25519PublicOf", @[paramDef("packed", ttyString)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(unpack(strVal(args[0]), 2, "X25519 key pair")[1]))

  add("sharedSecretHex", @[paramDef("mySecretHex", ttyString),
      paramDef("theirPublicHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Raw X25519 output. Run it through `sharedSecretHashedHex` before
      ## using it as a symmetric key.
      let s = sharedSecret(key32FromHex(strVal(args[0])),
        key32FromHex(strVal(args[1])))
      result = initValue(hexEncode(s.data)))

  add("sharedSecretHashedHex", @[
      paramDef("mySecretHex", ttyString),
      paramDef("theirPublicHex", ttyString),
      paramDef("info", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## X25519 shared secret through HKDF-SHA-256. This is the one to use
      ## for symmetric keys.
      let s = sharedSecretHashed(key32FromHex(strVal(args[0])),
        key32FromHex(strVal(args[1])), toBytes(strVal(args[2])))
      result = initValue(hexEncode(s.data)))

  add("challengeMacHex", @[paramDef("secretHex", ttyString),
      paramDef("challengeHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(computeChallengeMac(
        key32FromHex(strVal(args[0])),
        mac16FromHex(strVal(args[1]))))))

  add("verifyChallengeMac", @[
      paramDef("secretHex", ttyString),
      paramDef("challengeHex", ttyString),
      paramDef("receivedHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(verifyChallengeMac(key32FromHex(strVal(args[0])),
        mac16FromHex(strVal(args[1])),
        mac16FromHex(strVal(args[2])))))

  # -------------------------------------------------------------------------
  # AEAD: XChaCha20-Poly1305
  # -------------------------------------------------------------------------

  add("seal", @[paramDef("msg", ttyString),
      paramDef("keyHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Packs as `hex(nonce) "." hex(mac) "." hex(cipher)`.
      let sealed = seal(strVal(args[0]), key32FromHex(strVal(args[1])))
      result = initValue(pack3(sealed.nonce, sealed.mac, sealed.cipherText)))

  add("unseal", @[paramDef("packed", ttyString),
      paramDef("keyHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let (n, m, c) = unpack3(strVal(args[0]), "sealed message")
      var msg = SealedMessage(nonce: nonce24FromHex(n), mac: mac16FromHex(m),
        cipherText: hexDecode(c))
      result = initValue(toString(unseal(msg, key32FromHex(strVal(args[1]))))))

  add("aeadEncryptHex", @[paramDef("msg", ttyString),
      paramDef("keyHex", ttyString),
      paramDef("nonceHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## AEAD with a nonce you supply, so you control (and must not reuse)
      ## it. Returns {"cipherText": hex, "mac": hex}.
      let (ct, mac) = encrypt(strVal(args[0]),
        key32FromHex(strVal(args[1])), nonce24FromHex(strVal(args[2])))
      result = initValue(hexEncode(ct) & "." & hexEncode(mac)))

  add("aeadDecryptHex", @[paramDef("cipherTextHex", ttyString),
      paramDef("macHex", ttyString), paramDef("keyHex", ttyString),
      paramDef("nonceHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let plain = decrypt(hexDecode(strVal(args[0])),
        mac16FromHex(strVal(args[1])),
        key32FromHex(strVal(args[2])),
        nonce24FromHex(strVal(args[3])))
      result = initValue(toString(plain)))

  add("aeadOpenPackedHex", @[paramDef("packed", ttyString),
      paramDef("keyHex", ttyString),
      paramDef("nonceHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Inverse of `aeadEncryptHex`, taking the same packed value back.
      let parts = unpack(strVal(args[0]), 2, "AEAD result")
      let plain = decrypt(hexDecode(parts[0]), mac16FromHex(parts[1]),
        key32FromHex(strVal(args[1])), nonce24FromHex(strVal(args[2])))
      result = initValue(toString(plain)))

  add("newAeadStream", @[
      paramDef("mode", ttyString, newStr(p.session.rt, "X")),
      paramDef("keyHex", ttyString),
      paramDef("nonceHex", ttyString)], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## mode is "X" (24-byte nonce, XChaCha20), "DJB" (8) or "IETF" (12).
      let key = key32FromHex(strVal(args[1]))
      let modeName = strVal(args[0]).toUpperAscii()
      var stream: AeadStream
      case modeName
      of "X":
        stream = aeadStreamInitX(key, nonce24FromHex(strVal(args[2])))
      of "DJB":
        stream = aeadStreamInitDjb(key, fixedBytes(
          strVal(args[2]), 8, "nonce"))
      of "IETF":
        stream = aeadStreamInitIetf(key, fixedBytes(
          strVal(args[2]), 12, "nonce"))
      else:
        raise newException(ValueError,
          "unknown AEAD mode '" & modeName & "' (use X, DJB or IETF)")
      result = p.wrapState(rt, stream, "AEADSTREAM"))

  add("aeadStreamWrite", @[paramDef("h", ttyPointer),
      paramDef("plainText", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[AeadStream](p, rt, args[0], "AEADSTREAM")
      let (ct, mac) = aeadStreamWrite(st, toBytes(strVal(args[1])),
        toBytes(strVal(args[2])))
      result = initValue(hexEncode(ct) & "." & hexEncode(mac)))

  add("aeadStreamRead", @[paramDef("h", ttyPointer),
      paramDef("cipherTextHex", ttyString), paramDef("macHex", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[AeadStream](p, rt, args[0], "AEADSTREAM")
      let plain = aeadStreamRead(st, hexDecode(strVal(args[1])),
        mac16FromHex(strVal(args[2])), toBytes(strVal(args[3])))
      result = initValue(toString(plain)))

  # -------------------------------------------------------------------------
  # AES block modes
  #
  # `padded` defaults to true for ECB/CBC (PKCS#7). CTR/OFB/CFB are
  # stream-like and never pad, so they take no flag.
  # -------------------------------------------------------------------------

  add("aesEcbEncryptHex", @[paramDef("keyHex", ttyString),
      paramDef("plainText", ttyString),
      paramDef("padded", ttyBool, initValue(true))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(aesEcbEncrypt(aesKeyFromHex(strVal(args[0])),
        toBytes(strVal(args[1])), boolValB(args[2])))))

  add("aesEcbDecryptHex", @[paramDef("keyHex", ttyString),
      paramDef("cipherTextHex", ttyString),
      paramDef("padded", ttyBool, initValue(true))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(toString(aesEcbDecrypt(
        aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])), boolValB(args[2])))))

  add("aesCbcEncryptHex", @[paramDef("keyHex", ttyString),
      paramDef("ivHex", ttyString), paramDef("plainText", ttyString),
      paramDef("padded", ttyBool, initValue(true))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(aesCbcEncrypt(
        aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])),
        toBytes(strVal(args[2])), boolValB(args[3])))))

  add("aesCbcDecryptHex", @[paramDef("keyHex", ttyString),
      paramDef("ivHex", ttyString), paramDef("cipherTextHex", ttyString),
      paramDef("padded", ttyBool, initValue(true))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(toString(aesCbcDecrypt(
        aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])),
        hexDecode(strVal(args[2])), boolValB(args[3])))))

  add("aesCtrCryptHex", @[paramDef("keyHex", ttyString),
      paramDef("counterHex", ttyString), paramDef("text", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(aesCtrCrypt(
        aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])),
        toBytes(strVal(args[2]))))))

  add("aesOfbCryptHex", @[paramDef("keyHex", ttyString),
      paramDef("ivHex", ttyString), paramDef("text", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(aesOfbCrypt(
        aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])),
        toBytes(strVal(args[2]))))))

  add("aesCfbEncryptHex", @[paramDef("keyHex", ttyString),
      paramDef("ivHex", ttyString), paramDef("plainText", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(aesCfbEncrypt(
        aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])),
        toBytes(strVal(args[2]))))))

  add("aesCfbDecryptHex", @[paramDef("keyHex", ttyString),
      paramDef("ivHex", ttystring), paramDef("cipherTextHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(toString(aesCfbDecrypt(
        aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])),
        hexDecode(strVal(args[2]))))))

  # -------------------------------------------------------------------------
  # AES-GCM
  # -------------------------------------------------------------------------

  add("gcmSealHex", @[paramDef("msg", ttyString),
      paramDef("keyHex", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Packs as `hex(nonce) "." hex(tag) "." hex(cipher)`.
      let sealed = gcmSeal(strVal(args[0]),
        aesKeyFromHex(strVal(args[1])), toBytes(strVal(args[2])))
      result = initValue(pack3(sealed.nonce, sealed.tag, sealed.cipherText)))

  add("gcmOpenHex", @[paramDef("packed", ttyString),
      paramDef("keyHex", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let (n, t, c) = unpack3(strVal(args[0]), "sealed message")
      var msg = GcmSealed(nonce: fixedBytes(n, 12, "nonce"),
        tag: mac16FromHex(t), cipherText: hexDecode(c))
      result = initValue(gcmOpenStr(msg, aesKeyFromHex(strVal(args[1])),
        toBytes(strVal(args[2])))))

  add("aesGcmEncryptHex", @[paramDef("keyHex", ttyString),
      paramDef("nonceHex", ttyString), paramDef("plainText", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let (ct, tag) = aesGcmEncrypt(aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])), toBytes(strVal(args[2])),
        toBytes(strVal(args[3])))
      result = initValue(hexEncode(ct) & "." & hexEncode(tag)))

  add("aesGcmDecryptHex", @[paramDef("keyHex", ttyString),
      paramDef("nonceHex", ttyString), paramDef("cipherTextHex", ttyString),
      paramDef("tagHex", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(aesGcmDecryptStr(aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])), hexDecode(strVal(args[2])),
        hexDecode(strVal(args[3])), toBytes(strVal(args[4])))))

  add("aesGcmOpenPackedHex", @[paramDef("packed", ttyString),
      paramDef("keyHex", ttyString), paramDef("nonceHex", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Inverse of `aesGcmEncryptHex`. The nonce stays yours to supply, so it
      ## is a separate argument rather than part of the packed value.
      let parts = unpack(strVal(args[0]), 2, "AES-GCM result")
      result = initValue(aesGcmDecryptStr(aesKeyFromHex(strVal(args[1])),
        hexDecode(strVal(args[2])), hexDecode(parts[0]), hexDecode(parts[1]),
        toBytes(strVal(args[3])))))

  add("newGcmStream", @[paramDef("keyHex", ttyString),
      paramDef("nonceHex", ttyString),
      paramDef("ad", ttyString, newStr(p.session.rt, "")),
      paramDef("encrypting", ttyBool, initValue(true))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, gcmStreamInit(aesKeyFromHex(strVal(args[0])),
        hexDecode(strVal(args[1])), toBytes(strVal(args[2])),
        boolValB(args[3])), "GCMSTREAM"))

  add("gcmStreamUpdate", @[paramDef("h", ttyPointer),
      paramDef("chunk", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[AesGcmStream](p, rt, args[0], "GCMSTREAM")
      result = initValue(hexEncode(gcmStreamUpdate(st, toBytes(strVal(args[1]))))))

  add("gcmStreamFinal", @[paramDef("h", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[AesGcmStream](p, rt, args[0], "GCMSTREAM")
      result = initValue(hexEncode(gcmStreamFinal(st))))

  add("gcmStreamVerify", @[paramDef("h", ttyPointer),
      paramDef("tagHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[AesGcmStream](p, rt, args[0], "GCMSTREAM")
      result = initValue(gcmStreamVerify(st, hexDecode(strVal(args[1])))))

  # -------------------------------------------------------------------------
  # Ed25519 signatures
  # -------------------------------------------------------------------------

  add("generateSigningKeyPair", @[
      paramDef("seedHex", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## With a seedHex the key pair is deterministic; without one it is
      ## random. Packed as `publicHex.secretHex`.
      var kp: SigningKeyPair
      let seed = strVal(args[0])
      if seed.len == 0:
        kp = generateSigningKeyPair()
      else:
        kp = generateSigningKeyPair(key32FromHex(seed))
      result = initValue(publicKeyToHex(kp.publicKey) & "." &
        secretKeyToHex(kp.secretKey.data)))

  add("signPublicOf", @[paramDef("packed", ttyString)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(unpack(strVal(args[0]), 2, "signing key pair")[0]))

  add("signSecretOf", @[paramDef("packed", ttyString)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(unpack(strVal(args[0]), 2, "signing key pair")[1]))

  add("signHex", @[paramDef("secretHex", ttyString),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(signatureToHex(sign(
        secretKeyFromHex(strVal(args[0])), strVal(args[1])))))

  add("verifySignature", @[paramDef("publicHex", ttyString),
      paramDef("msg", ttyString), paramDef("sigHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(verify(publicKeyFromHex(strVal(args[0])),
        strVal(args[1]), signatureFromHex(strVal(args[2])))))

  # -------------------------------------------------------------------------
  # Password hashing (Argon2id)
  # -------------------------------------------------------------------------

  add("hashPassword", @[paramDef("pw", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Returns `hex(salt) ":" hex(hash)`.
      result = initValue(hashPassword(strVal(args[0]))))

  add("verifyPassword", @[paramDef("pw", ttyString),
      paramDef("stored", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(verifyPassword(strVal(args[0]), strVal(args[1]))))

  add("deriveKeyFromPasswordHex", @[
      paramDef("pw", ttyString),
      paramDef("saltHex", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Argon2id to a 32-byte key. A blank saltHex generates a fresh one,
      ## which you then need to store alongside whatever you protect.
      var salt = generateSalt()
      let s = strVal(args[1])
      if s.len != 0:
        salt = fixedBytes(s, 16, "salt")
      result = initValue(hexEncode(
        deriveKeyFromPassword(strVal(args[0]), salt).data)))

  add("keyPairFromPasswordHex", @[
      paramDef("pw", ttyString),
      paramDef("saltHex", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Argon2id to an X25519 key pair. Returns {"secret": hex,
      ## "public": hex, "salt": hex}.
      var salt = generateSalt()
      let s = strVal(args[1])
      if s.len != 0:
        salt = fixedBytes(s, 16, "salt")
      let (secretKey, publicKey) = keyPairFromPassword(strVal(args[0]), salt)
      result = initValue(hexEncode(secretKey.data) & "." & hexEncode(publicKey) &
        "." & hexEncode(salt)))

  add("passwordKeyPairSalt", @[paramDef("packed", ttyString)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## The salt Argon2 used, so you can re-derive the same key later.
      result = initValue(unpack(strVal(args[0]), 3, "password key pair")[2]))

  # -------------------------------------------------------------------------
  # RSA
  #
  # Keys are opaque handles: the modulus is a BigInt and does not belong in
  # a dfkup string. `...ToHex` / `...FromHex` move a key across a trust
  # boundary (a file, a config), which is the only reason to serialize one.
  # -------------------------------------------------------------------------

  add("newRsaKeyPair", @[
      paramDef("bits", ttyInt, initValue(2048'i64)),
      paramDef("e", ttyInt, initValue(65537'i64))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Key generation is pure Nim, so it is slow. Prefer Ed25519 or X25519
      ## unless you specifically need RSA interchange.
      result = p.wrapState(rt, generateRsaKeyPair(bits = intVal64(args[0]).int,
        e = intVal64(args[1]).int), "RSAPRIV"))

  add("rsaPublicKeyOf", @[paramDef("priv", ttyPointer)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, rsaPublicKey(getState[rsaHigh.RsaPrivateKey](p, rt, args[0],
        "RSAPRIV")), "RSAPUB"))

  add("rsaPrivateKeyToHex", @[paramDef("priv", ttyPointer)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let k = getState[rsaHigh.RsaPrivateKey](p, rt, args[0], "RSAPRIV")
      let half = (k.k + 1) div 2
      result = initValue(bigToHex(k.n, k.k) & "." & bigToHex(k.e, 8) & "." &
        bigToHex(k.d, k.k) & "." & bigToHex(k.p, half) & "." &
        bigToHex(k.q, half) & "." & bigToHex(k.dp, half) & "." &
        bigToHex(k.dq, half) & "." & bigToHex(k.qinv, half)))

  add("rsaPublicKeyToHex", @[paramDef("pub", ttyPointer)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let k = getState[rsaHigh.RsaPublicKey](p, rt, args[0], "RSAPUB")
      result = initValue(bigToHex(k.n, k.k) & "." & bigToHex(k.e, 8)))

  add("rsaPrivateKeyFromHex", @[paramDef("packed", ttyString)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let f = unpack(strVal(args[0]), 8, "RSA private key")
      var k: rsaHigh.RsaPrivateKey
      k.k = f[0].len div 2
      let half = (k.k + 1) div 2
      k.n = bigFromHex(f[0], k.k, "n")
      k.e = bigFromHex(f[1], 8, "e")
      k.d = bigFromHex(f[2], k.k, "d")
      k.p = bigFromHex(f[3], half, "p")
      k.q = bigFromHex(f[4], half, "q")
      k.dp = bigFromHex(f[5], half, "dp")
      k.dq = bigFromHex(f[6], half, "dq")
      k.qinv = bigFromHex(f[7], half, "qinv")
      result = p.wrapState(rt, k, "RSAPRIV"))

  add("rsaPublicKeyFromHex", @[paramDef("packed", ttyString)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let f = unpack(strVal(args[0]), 2, "RSA public key")
      var k: rsaHigh.RsaPublicKey
      k.k = f[0].len div 2
      k.n = bigFromHex(f[0], k.k, "n")
      k.e = bigFromHex(f[1], 8, "e")
      result = p.wrapState(rt, k, "RSAPUB"))

  add("wipeRsaKey", @[paramDef("priv", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Drop the private scalars. Good hygiene once a key is retired.
      var st = getState[rsaHigh.RsaPrivateKey](p, rt, args[0], "RSAPRIV")
      wipeRsaKey(st))

  add("rsaPkcs1v15SignHex", @[paramDef("priv", ttyPointer),
      paramDef("hash", ttyString), paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(rsaPkcs1v15Sign(
        getState[rsaHigh.RsaPrivateKey](p, rt, args[0], "RSAPRIV"),
        parseRsaHash(strVal(args[1])), strVal(args[2])))))

  add("rsaPkcs1v15Verify", @[paramDef("pub", ttyPointer),
      paramDef("hash", ttyString), paramDef("msg", ttyString),
      paramDef("sigHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(rsaPkcs1v15Verify(
        getState[rsaHigh.RsaPublicKey](p, rt, args[0], "RSAPUB"),
        parseRsaHash(strVal(args[1])), strVal(args[2]),
        hexDecode(strVal(args[3])))))

  add("rsaPssSignHex", @[paramDef("priv", ttyPointer),
      paramDef("hash", ttyString), paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(rsaPssSign(
        getState[rsaHigh.RsaPrivateKey](p, rt, args[0], "RSAPRIV"),
        parseRsaHash(strVal(args[1])), strVal(args[2])))))

  add("rsaPssVerify", @[paramDef("pub", ttyPointer),
      paramDef("hash", ttyString), paramDef("msg", ttyString),
      paramDef("sigHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(rsaPssVerify(
        getState[rsaHigh.RsaPublicKey](p, rt, args[0], "RSAPUB"),
        parseRsaHash(strVal(args[1])), strVal(args[2]),
        hexDecode(strVal(args[3])))))

  add("rsaOaepEncryptHex", @[paramDef("pub", ttyPointer),
      paramDef("hash", ttyString), paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(rsaOaepEncrypt(
        getState[rsaHigh.RsaPublicKey](p, rt, args[0], "RSAPUB"),
        parseRsaHash(strVal(args[1])), strVal(args[2])))))

  add("rsaOaepDecryptHex", @[paramDef("priv", ttyPointer),
      paramDef("hash", ttyString), paramDef("cipherTextHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(rsaOaepDecrypt(
        getState[rsaHigh.RsaPrivateKey](p, rt, args[0], "RSAPRIV"),
        parseRsaHash(strVal(args[1])),
        hexDecode(strVal(args[2]))))))

  add("rsaPkcs1v15EncryptHex", @[paramDef("pub", ttyPointer),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(rsaPkcs1v15Encrypt(
        getState[rsaHigh.RsaPublicKey](p, rt, args[0], "RSAPUB"), strVal(args[1])))))

  add("rsaPkcs1v15DecryptHex", @[paramDef("priv", ttyPointer),
      paramDef("cipherTextHex", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(rsaPkcs1v15Decrypt(
        getState[rsaHigh.RsaPrivateKey](p, rt, args[0], "RSAPRIV"),
        hexDecode(strVal(args[1]))))))

  # -------------------------------------------------------------------------
  # ECDSA / ECDH
  #
  # JOSE mapping: P-256/SHA-256 = ES256, P-384/SHA-384 = ES384,
  # P-521/SHA-512 = ES512, secp256k1/SHA-256 = ES256K.
  # -------------------------------------------------------------------------

  add("newEcKeyPair", @[
      paramDef("curve", ttyString, newStr(p.session.rt, "P256"))], ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Handle to the private key; `ecPublicKeyOf` derives the public half.
      let (priv, _) = generateEcKeyPair(parseCurve(strVal(args[0])))
      result = p.wrapState(rt, priv, "ECPRIV"))

  add("ecPublicKeyOf", @[paramDef("priv", ttyPointer)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = p.wrapState(rt, ecPublicKeyFromPrivate(
        getState[ecHigh.EcPrivateKey](p, rt, args[0], "ECPRIV")), "ECPUB"))

  add("validateEcPublicKey", @[paramDef("pub", ttyPointer)],
      ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(ecValidatePublicKey(
        getState[ecHigh.EcPublicKey](p, rt, args[0], "ECPUB"))))

  add("ecPrivateKeyToHex", @[paramDef("priv", ttyPointer)],
      ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let k = getState[ecHigh.EcPrivateKey](p, rt, args[0], "ECPRIV")
      result = initValue($k.curve & "." &
        bigToHex(k.d, curveWidths(k.curve).order)))

  add("ecPublicKeyToHex", @[paramDef("pub", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let k = getState[ecHigh.EcPublicKey](p, rt, args[0], "ECPUB")
      let w = curveWidths(k.curve).coord
      result = initValue($k.curve & "." & bigToHex(k.x, w) & "." &
        bigToHex(k.y, w)))

  add("ecPrivateKeyFromHex", @[paramDef("packed", ttyString)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let f = unpack(strVal(args[0]), 2, "EC private key")
      let curve = parseCurve(f[0])
      var k: ecHigh.EcPrivateKey
      k.curve = curve
      k.d = bigFromHex(f[1], curveWidths(curve).order, "d")
      result = p.wrapState(rt, k, "ECPRIV"))

  add("ecPublicKeyFromHex", @[paramDef("packed", ttyString)],
      ttyPointer,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      let f = unpack(strVal(args[0]), 3, "EC public key")
      let curve = parseCurve(f[0])
      var k: ecHigh.EcPublicKey
      k.curve = curve
      let w = curveWidths(curve).coord
      k.x = bigFromHex(f[1], w, "x")
      k.y = bigFromHex(f[2], w, "y")
      result = p.wrapState(rt, k, "ECPUB"))

  add("wipeEcKey", @[paramDef("priv", ttyPointer)], ttyVoid,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      var st = getState[ecHigh.EcPrivateKey](p, rt, args[0], "ECPRIV")
      wipeEcKey(st))

  add("ecdsaSignHex", @[paramDef("priv", ttyPointer),
      paramDef("msg", ttyString)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(ecdsaSign(
        getState[ecHigh.EcPrivateKey](p, rt, args[0], "ECPRIV"),
        strVal(args[1])))))

  add("ecdsaVerify", @[paramDef("pub", ttyPointer),
      paramDef("msg", ttyString), paramDef("sigHex", ttyString)], ttyBool,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(ecdsaVerify(
        getState[ecHigh.EcPublicKey](p, rt, args[0], "ECPUB"),
        strVal(args[1]), hexDecode(strVal(args[2])))))

  add("ecdhSharedSecretHex", @[paramDef("priv", ttyPointer),
      paramDef("peerPub", ttyPointer)], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      ## Raw ECDH output; run it through a KDF before using it as a key.
      result = initValue(hexEncode(ecdhSharedSecret(
        getState[ecHigh.EcPrivateKey](p, rt, args[0], "ECPRIV"),
        getState[ecHigh.EcPublicKey](p, rt, args[1], "ECPUB")))))

  add("ecdhHashedSecretHex", @[paramDef("priv", ttyPointer),
      paramDef("peerPub", ttyPointer),
      paramDef("info", ttyString, newStr(p.session.rt, ""))], ttyString,
    proc (rt: Runtime, args: StackView, argc: int): Value =
      result = initValue(hexEncode(ecdhHashedSecret(
        getState[ecHigh.EcPrivateKey](p, rt, args[0], "ECPRIV"),
        getState[ecHigh.EcPublicKey](p, rt, args[1], "ECPUB"),
        toBytes(strVal(args[2]))))))
