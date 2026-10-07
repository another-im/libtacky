# tclcrypto

Bytes-in, bytes-out crypto calls for Tcl 9, over libcrypto (LibreSSL,
or OpenSSL 3). No handles, no state, no JSON: a Tcl byte array is the whole
marshalling layer.

```tcl
package require tclcrypto
lassign [tclcrypto::generate_keypair] priv pub          ;# X25519, 32 raw bytes each
set plain [tclcrypto::fpush_decrypt $priv $envelope]    ;# one push envelope, version 1
set env [tclcrypto::box_seal $label $pub $plain]        ;# the same envelope, own label
set plain [tclcrypto::box_open $label $priv $env]
set sealed [tclcrypto::aead_seal $key $iv $aad $plain]  ;# AES-256-GCM, tag appended
set plain [tclcrypto::aead_open $key $iv $aad $sealed]
set bytes [tclcrypto::random 32]
set n [tclcrypto::hashcash_solve $prefix $suffix]       ;# XEP-0158 SHA-256 hashcash
set d [tclcrypto::digest sha-256 $bytes]                ;# XEP-0300 functions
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
- `aead_seal KEY IV AAD PLAIN` / `aead_open KEY IV AAD SEALED` -- AES-256-GCM
  under a 32-byte key and a 12-byte IV, the 16-byte tag after the ciphertext.
- `random N` -- N (1 to 65536) bytes from libcrypto's generator.
- `hashcash_solve PREFIX SUFFIX ?START? ?MAX?` -- the first counter from START
  (0) within MAX tries (1000000) whose lowercase hex SHA-256 of
  `<PREFIX><counter>` ends with SUFFIX; out of tries is the error `NOTFOUND`,
  so a caller can go on from START+MAX between event-loop turns.

Errors raise with `-errorcode {ATCL tclcrypto <code> <NAME>}`, NAME one of
`ARG`, `CRYPTO`, `NOTFOUND`.

## Build and test

```sh
make                 # tclcrypto.so + pkgIndex.tcl (OUTDIR=... to build elsewhere)
make test            # tests/test_tclcrypto.tcl against that build
```

Tcl 9 is found through its `tclConfig.sh` (or `TCL_INCLUDE` / `TCL_STUB_LIB`),
libcrypto through pkg-config (or `CRYPTO_CFLAGS` / `CRYPTO_LIBS`; a static
`libcrypto.a` leaves the .so depending on the Tcl stubs alone). Built with
`-DUSE_TCL_STUBS`, so one binary loads into any Tcl 9; an embedder linking it
statically registers `Tclcrypto_Init`.

GPL-3.0, see LICENSE.
