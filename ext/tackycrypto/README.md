# tackycrypto

The Tcl 9 binding of tacky-crypto (`native/tacky-crypto`): bytes-in,
bytes-out crypto calls as the package `tackycrypto`, the name and the commands
it had over LibreSSL's libcrypto until 2026-10-07. No handles, no state, no
JSON: a Tcl byte array is the whole marshalling layer.

```tcl
package require tackycrypto
lassign [tackycrypto::generate_keypair] priv pub          ;# X25519, 32 raw bytes each
set plain [tackycrypto::fpush_decrypt $priv $envelope]    ;# one push envelope, version 1
set env [tackycrypto::box_seal $label $pub $plain]        ;# the same envelope, own label
set plain [tackycrypto::box_open $label $priv $env]
set sealed [tackycrypto::aead_seal $key $iv $aad $plain]  ;# AES-GCM, tag appended
set plain [tackycrypto::aead_open $key $iv $aad $sealed]
set bytes [tackycrypto::random 32]
set n [tackycrypto::hashcash_solve $prefix $suffix]       ;# XEP-0158 SHA-256 hashcash
set d [tackycrypto::digest sha-256 $bytes]                ;# XEP-0300 functions
set t [tackycrypto::hmac sha-256 $key $bytes]             ;# RFC 2104
set k [tackycrypto::pbkdf2 sha-256 $password $salt 4096 32] ;# RFC 8018
if {[tackycrypto::equal $t $expected]} { ... }            ;# constant time
```

- `generate_keypair` -- a fresh X25519 keypair; the private half is the raw
  scalar.
- `fpush_decrypt PRIV ENVELOPE` -- opens `version(1) || ephemeral X25519
  public key(32) || nonce(12) || AES-256-GCM tag(16) || ciphertext`: X25519,
  HKDF-SHA256 (32 zero bytes of salt), AES-256-GCM. An all-zero shared secret
  is refused; an AEAD failure never says which check failed.
- `box_seal LABEL PUB PLAIN` / `box_open LABEL PRIV ENVELOPE` -- that
  envelope under a caller's label (1 to 255 bytes) as the HKDF info and the
  AAD, so one purpose's envelope never opens as another's. `fpush_decrypt` is
  `box_open anotherim-fpush-encrypted-v1`; `box_seal` draws a fresh ephemeral
  key and nonce each time.
- `aead_seal KEY IV AAD PLAIN` / `aead_open KEY IV AAD SEALED` -- AES-GCM,
  AES-128 or AES-256 as KEY is 16 or 32 bytes, under a 12-byte IV or a
  16-byte one (the size older OMEMO clients and XEP-0454 files carry: GCM
  then derives its counter from the IV through GHASH, as every
  implementation does), the 16-byte tag after the ciphertext; AAD may be
  empty. Another key length is the `ARG` error "the key is 16 or 32 bytes",
  another IV length "the iv is 12 or 16 bytes".
- `random N` -- N (1 to 65536) bytes from the operating system's generator.
- `hashcash_solve PREFIX SUFFIX ?START? ?MAX?` -- the first counter from START
  (0) within MAX tries (1000000) whose lowercase hex SHA-256 of
  `<PREFIX><counter>` ends with SUFFIX; out of tries is the error `NOTFOUND`,
  so a caller can go on from START+MAX between event-loop turns.
- `digest ALGO BYTES` -- the digest of BYTES under a XEP-0300 hash function
  named as XEP-0300 names it: `sha-256`, `sha-512`, `sha3-256`, `sha3-512`,
  and `sha-1`, which SCRAM-SHA-1's StoredKey and the XEP-0114 component
  handshake need (no file hash is checked with it). Any other name is an
  `ARG` error.
- `hmac ALGO KEY BYTES` -- HMAC (RFC 2104) of BYTES under KEY, a byte string
  of any length (the empty one too), ALGO one of `digest`'s names. The result is the hash's size: 20, 32 or 64 bytes. An
  unknown ALGO is an `ARG` error.
- `pbkdf2 ALGO PASSWORD SALT ROUNDS LENGTH` -- PBKDF2-HMAC (RFC 8018) of
  PASSWORD under SALT, ALGO as for `hmac`, ROUNDS iterations (1 to
  4294967295), LENGTH bytes out (1 to 65536). PASSWORD and SALT are byte
  strings: a password is encoded (to UTF-8, after SASLprep for SCRAM's `Hi`)
  before it is passed, and a character above `\xff` is a Tcl error, never a
  silent truncation. A count or length out of range, or an unknown ALGO, is
  an `ARG` error; a count that is no integer is Tcl's own error. The call
  runs to the end in the caller's thread: a large count blocks the event
  loop that long.
- `equal A B` -- 1 when the byte strings A and B are equal, 0 when not, in
  time that depends on their lengths alone and not on where they differ: for
  comparing a MAC, a SCRAM server signature or any other secret-derived
  value. Strings of different lengths are unequal.

Errors raise with `-errorcode {ATCL tackycrypto <code> <NAME>}`, NAME one of
`ARG` (1), `CRYPTO` (2), `NOTFOUND` (3). Every `CRYPTO` error leaves no bytes
behind: nothing half-made is returned.

## Build and test

```sh
docker/run.sh docker/in-image.sh tackycrypto       # _build/ext/tackycrypto/tackycrypto.so + pkgIndex.tcl
docker/run.sh docker/in-image.sh test-tackycrypto  # tests/test_tackycrypto.tcl, then the fault suite
```

`deps.mk` builds tacky-crypto's static library first (`make tacky-crypto`,
cargo in release) and links it into the extension, its symbols hidden, so the
`.so` depends on the Tcl stubs and the C runtime alone (libgcc_s among it,
for Rust's unwinder). The fault suite,
`tests/test_tackycrypto_faults.tcl`, runs against a second link of the same
object beside `tests/crypto_faults.c`, which wraps the tacky-crypto calls no
input makes fail and fails them while `::env(TACKYCRYPTO_FAULT)` names them:
tacky-crypto's own tests prove each error code, this proves the binding fails
closed on it. An embedder linking the extension statically registers
`Tackycrypto_Init`.
