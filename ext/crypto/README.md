# tackycrypto

The Tcl 9 binding of tacky-crypto (`tacky-crypto`): bytes-in,
bytes-out crypto calls as the package `tacky::crypto`, commands
`tacky::crypto::*`. Until 2026-10-07 it was the package `tackycrypto` with
the commands `tackycrypto::*` and errorcodes `{ATCL tackycrypto ...}`, the
name and the commands it had over LibreSSL's libcrypto; the calls are
unchanged. No state and no JSON: a Tcl byte array is the whole marshalling
layer. OTR's commands (`tacky::crypto::otr::*`) and MTProto's
(`tacky::crypto::mtproto::*`) were here until 1.3; they are the packages
`tacky::otr` (`ext/otr`) and `tacky::mtproto` (`ext/mtproto`) now, over
crates of their own.

```tcl
package require tacky::crypto
lassign [tacky::crypto::generate_keypair] priv pub          ;# X25519, 32 raw bytes each
set env [tacky::crypto::box_seal $label $pub $plain]        ;# an envelope, version 2
set plain [tacky::crypto::box_open $label $priv $env]
set sealed [tacky::crypto::aead_seal $key $iv $aad $plain]  ;# AES-GCM, tag appended
set plain [tacky::crypto::aead_open $key $iv $aad $sealed]
set ct [tacky::crypto::aes_ctr $key $iv $plain]             ;# AES-CTR, the same call decrypts
set bytes [tacky::crypto::random 32]
set n [tacky::crypto::hashcash_solve $prefix $suffix]       ;# XEP-0158 SHA-256 hashcash
set d [tacky::crypto::digest sha-256 $bytes]                ;# XEP-0300 functions
set t [tacky::crypto::hmac sha-256 $key $bytes]             ;# RFC 2104
set k [tacky::crypto::pbkdf2 sha-256 $password $salt 4096 32] ;# RFC 8018
if {[tacky::crypto::equal $t $expected]} { ... }            ;# constant time
set s [tacky::crypto::x25519 $priv $theirPub]               ;# RFC 7748 shared secret
set k [tacky::crypto::hkdf $salt $ikm $info 32]              ;# RFC 5869 HKDF-SHA256
```

- `generate_keypair` -- a fresh X25519 keypair; the private half is the raw
  scalar.
- `x25519 SECRET PUBLIC` -- the X25519 shared secret of a 32-byte
  secret and another side's 32-byte public key (since 1.3.0, for the
  history transfer's code); an all-zero result, from a low-order public
  key, is the `CRYPTO` error "key agreement failed".
- `hkdf SALT IKM INFO LENGTH` -- HKDF-SHA256 (RFC 5869), an empty SALT
  the RFC's 32 zero bytes, 1 to 8160 bytes out (since 1.3.0).
- `box_seal LABEL PUB PLAIN` / `box_open LABEL PRIV ENVELOPE` -- an
  envelope sealed to an X25519 public key, `version(1) || ephemeral X25519
  public key(32) || nonce(12) || AES-256-GCM tag(16) || ciphertext`: X25519,
  HKDF-SHA256 (32 zero bytes of salt), AES-256-GCM with LABEL as the AAD, so
  one purpose's envelope never opens as another's (a push summary's label is
  `apush-v2`). The HKDF info is LABEL, the ephemeral public key and the
  recipient's public key in version 2, which `box_seal` writes since
  2026-10-07, and LABEL alone in version 1, which `box_open` still reads (the
  push server seals it, and drafts' wrapped keys sealed before then are in
  the account's PEP nodes). Version 1 bound neither key, so an envelope had
  re-encoded twins that opened to the same plaintext; `box_open` refuses an
  ephemeral key that is not canonical (bit 255 set, or u at or above p) in
  either version, and only version 2 also refuses the twin a low-order point
  makes. A build from before version 2 answers a version 2 envelope with
  "unsupported envelope version 2". `box_seal` draws a fresh ephemeral key
  and nonce each time. An all-zero shared secret is refused; an AEAD failure
  never says which check failed. Until 2026-10-07 `fpush_decrypt PRIV
  ENVELOPE` was `box_open anotherim-fpush-encrypted-v1`.
- `aead_seal KEY IV AAD PLAIN` / `aead_open KEY IV AAD SEALED` -- AES-GCM,
  AES-128 or AES-256 as KEY is 16 or 32 bytes, under a 12-byte IV or a
  16-byte one (the size older OMEMO clients and XEP-0454 files carry: GCM
  then derives its counter from the IV through GHASH, as every
  implementation does), the 16-byte tag after the ciphertext; AAD may be
  empty. Another key length is the `ARG` error "the key is 16 or 32 bytes",
  another IV length "the iv is 12 or 16 bytes".
- `aes_ctr KEY IV BYTES` -- AES-CTR, AES-128 or AES-256 as KEY is 16 or 32
  bytes, the 16-byte IV the first counter block (a big-endian 128-bit
  counter, SP 800-38A's and Matrix's EncryptedFile's), as many bytes out as
  in, the empty input too; the same call encrypts and decrypts. No integrity:
  the caller checks a hash or a MAC of the ciphertext. Another key length is
  the `ARG` error "the key is 16 or 32 bytes", another IV length "the iv is
  16 bytes".
- `aes_cbc_encrypt KEY IV PLAIN`, `aes_cbc_decrypt KEY IV CIPHER` -- AES-CBC
  with PKCS #7 padding (XEP-0448's `aes-256-cbc-pkcs7`), AES-128 or AES-256
  as KEY is 16 or 32 bytes, a 16-byte IV. Encrypt always adds a padding
  block's worth (1 to 16 bytes); a ciphertext that is no whole number of
  blocks, or whose padding does not check, is the `CRYPTO` error "aes-cbc:
  bad padding". No integrity: the caller checks a hash of the plaintext.
  Another key or IV length is the `ARG` error as for `aes_ctr`.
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

## OpenPGP

Since 1.3.0, the ensemble `tacky::crypto::openpgp`, over tacky-crypto's
`openpgp` (rPGP), for the Delta Chat gateway's devices (chatmail) and
XEP-0373. Keys, messages and data are byte arrays (keys and messages read
binary or armored); names, addresses and passphrases are text, sent as UTF-8.

```tcl
set k [tacky::crypto::openpgp keygen "" ann@example.org]   ;# {secret public fpr}; "" = Delta Chat's "<addr>"
set m [tacky::crypto::openpgp encrypt $plain -to [list $bobPub $annPub] -sign $annSec]
set d [tacky::crypto::openpgp decrypt $m -key $bobSec -verify [list $annPub]]  ;# {plain signed_by valid skipped}
set s [tacky::crypto::openpgp symmetric_encrypt $data $secret -sign $annSec] ;# SecureJoin
set b [tacky::crypto::openpgp secret_encrypt $annSec $backupCode]            ;# XEP-0373 §5
```

Also `available`, `fingerprint KEY`, `armor BYTES`, `dearmor TEXT`, `sign
DATA -key SECRET`, `verify DATA SIG PUB`, `symmetric_decrypt`,
`secret_decrypt` and `info KEY`; `-passphrase` unlocks a protected secret
key, `-compress 0` leaves a message uncompressed, `-format v1` writes what
GnuPG reads (SEIPDv1, AES-256, v3 PKESKs naming the key ids) and `v2`
always SEIPDv2 (`auto`, the default: v2 when every key is v6 or
advertises it), `-max` bounds a
decryption's plaintext (64 MiB by default, a ZLIB bomb included).
`signed_by` is only ever a verified signer (empty otherwise), and
`skipped` lists the `-verify` keys that were no keys. crypto.c's header has every
form. Errors raise with `-errorcode {TACKY OPENPGP <NAME>}`: `ARG`, `KEY`,
`MESSAGE`, `DECRYPT`, `PASSPHRASE`, `NOT_BUILT` (a build with
`WITH_OPENPGP=0`) or `INTERNAL`. Its suite is `tests/test_openpgp.tcl`.

## Errors

Errors raise with `-errorcode {TACKY tacky::crypto <code> <NAME>}`, NAME one of
`ARG` (1), `CRYPTO` (2) and `NOTFOUND` (3). Every `CRYPTO` error leaves no
bytes behind: nothing half-made is returned.

## Build and test

```sh
docker/run.sh docker/in-image.sh crypto       # _build/ext/crypto/tackycrypto.so + pkgIndex.tcl
docker/run.sh docker/in-image.sh test-crypto  # tests/test_crypto.tcl, then the fault suite
```

`deps.mk` builds tacky-crypto's static library first (`make tacky-crypto`,
cargo in release) and links it into the extension, its symbols hidden, so the
`.so` depends on the Tcl stubs and the C runtime alone (libgcc_s among it,
for Rust's unwinder). The fault suite,
`tests/test_crypto_faults.tcl`, runs against a second link of the same
object beside `tests/crypto_faults.c`, which wraps the tacky-crypto calls no
input makes fail and fails them while `::env(TACKYCRYPTO_FAULT)` names them:
tacky-crypto's own tests prove each error code, this proves the binding fails
closed on it. An embedder linking the extension statically registers
`Tackycrypto_Init`.
