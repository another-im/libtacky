# tackymtproto

The Tcl 9 binding of `tacky-mtproto` (`include/tacky_mtproto.h`): MTProto
2.0's end-to-end encryption as the package `tacky::mtproto`, commands
`tacky::mtproto::*`, bytes in and bytes out. The protocol above it (the TL
objects, layers, sequence numbers, re-keying and the store) is
`tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl`. Until 1.3 these were the commands
`tacky::crypto::mtproto::*` of the package `tacky::crypto`; the names after
the namespace, the arguments and the results are unchanged.

    package require tacky::mtproto 0.1

Telegram's secret chats (core.telegram.org/api/end-to-end): the commands a secret chat's protocol
needs, the shared key stored by the caller and passed to every call. `P`,
`A`, every D-H value and `KEY` are 256 bytes big-endian; `X` is 0 for what
the chat's creator sends and 8 for the other side's (the sender's, for
`open`); fingerprints are decimal integers.

```tcl
tacky::mtproto::dh_check $p $g ?$peer?          ;# 1, or CRYPTO with the reason
lassign [tacky::mtproto::dh_keypair $p $g $random] a ga
set key [tacky::mtproto::dh_agree $p $a $gb]
set fp  [tacky::mtproto::key_fingerprint $key]  ;# int64
set msg [tacky::mtproto::seal $key $x $tl]      ;# msg_key(16) || ciphertext
set tl  [tacky::mtproto::open $key $x $msgKey $ciphertext]
set h   [tacky::mtproto::ige_new $fileKey $fileIv encrypt]   ;# igeN
set ct  [tacky::mtproto::ige_update $h $piece]  ;# whole 16-byte blocks
tacky::mtproto::ige_free $h
set ffp [tacky::mtproto::file_fingerprint $fileKey $fileIv]  ;# int32
```

- `dh_check P G ?PEER?` -- security_guidelines' checks: P a safe prime
  (P and (P-1)/2 prime) of exactly 2048 bits, G one of 2 to 7 with its
  condition on P, and PEER (a `g_a` or `g_b`, at most 256 bytes) in
  [2^1984, P - 2^1984]. 1, or a `CRYPTO` error saying which: "p is not a
  safe prime", "g 8 is not one of 2 to 7", "g 5 needs p mod 5 in {1,4}"
  (each g's condition so), "peer value out of range". Telegram's known
  good prime is built in; another P is tested once and remembered (the
  last eight) for the process.
- `dh_keypair P G RANDOM` -- `{A GA}`: A is 256 bytes from the operating
  system XOR RANDOM (messages.dhConfig's `random`, 256 bytes), GA = G^A mod
  P, always in the range a peer accepts. P and G are checked as `dh_check`
  does. A is the secret to keep until the key is agreed.
- `dh_agree P A PEER` -- the shared key PEER^A mod P, zero-padded to 256
  bytes; `CRYPTO` "p is not a safe prime" or "peer value out of range".
- `key_fingerprint KEY` -- the last 8 bytes of SHA-1(KEY) as a
  little-endian int64.
- `seal KEY X TL` -- a TL object (without its length prefix) sealed:
  `msg_key || AES-256-IGE(length || TL || padding)`, the padding random (16
  to 79 bytes), the message key and the AES key and IV MTProto 2.0's. On
  the wire it follows the key's fingerprint.
- `open KEY X MSGKEY CIPHERTEXT` -- the TL object back. The message key is
  compared in constant time, the length prefix must leave 12 to 1024 bytes
  of padding; every failure is the one `CRYPTO` error "message key
  mismatch".
- `ige_new KEY IV encrypt|decrypt` / `ige_update H BYTES` / `ige_free H` --
  AES-256-IGE for a file in pieces, KEY and IV 32 bytes (the IV `c_0 ||
  p_0`), each piece whole 16-byte blocks (an `ARG` error otherwise), the
  chain running across calls. The handle (`igeN`) is this interpreter's,
  wiped when freed or when the interpreter goes; an unknown one is
  `BAD_HANDLE`.
- `file_fingerprint KEY IV` -- md5(KEY || IV), bytes 0..4 XOR bytes 4..8, as
  a little-endian int32: an encrypted file's `key_fingerprint`.

A wrong length (P, A, RANDOM, KEY, MSGKEY, the IGE key or IV) or an X other
than 0 or 8 is an `ARG` error. The vectors the suite checks are an
independent implementation's (tests/client/fixtures/mtproto/gen.py:
hashlib, tgcrypto and Python's integers).

Errors raise with `-errorcode {TACKY tacky::mtproto <code> <NAME>}`, NAME
one of `ARG` (1), `CRYPTO` (2) and `INTERNAL` (4: a panic tacky-mtproto
caught or a NULL it was handed, a bug on this side and never the peer's
forgery), the codes `tacky::crypto` raised them with. Every `CRYPTO` error
leaves no bytes behind.

## Build and test

```sh
docker/run.sh docker/in-image.sh mtproto       # _build/ext/mtproto/tackymtproto.so + pkgIndex.tcl
docker/run.sh docker/in-image.sh test-mtproto  # tests/test_mtproto.tcl, then the fault suite
```

`deps.mk` builds tacky-mtproto's static library first (cargo in release)
and links it into the extension, exporting `Tackymtproto_Init` and the C
ABI only. The fault suite, `tests/test_mtproto_faults.tcl`, runs under
`tests/c/fault_shim.c` (LD_PRELOAD), which answers the calls
`::env(TACKY_FAULT)` names with the code given: a panic caught below is
`INTERNAL`, never a key mismatch or a bad group. An embedder linking the
extension statically registers `Tackymtproto_Init`.
