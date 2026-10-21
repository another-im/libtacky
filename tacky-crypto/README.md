# tacky-crypto

The cryptographic primitives libtacky's C parts took from a libcrypto, as
one Rust crate over the RustCrypto family, with a C ABI. It exists so that
LibreSSL can leave the tree: three C consumers call it instead, each through
the same handful of functions it called in libcrypto.

| consumer | before | what it needs |
|---|---|---|
| the old C tacky-omemo's provider for libomemo-c (`native/tacky-omemo/src/crypto.c`), a different, deleted crate that once held this name, gone 2026-10-07 | LibreSSL EVP, HMAC_CTX, BN | random bytes; streaming HMAC-SHA256 and SHA-512; AES-CBC with PKCS#7 and AES-CTR without, keys of 16, 24 and 32 bytes; the Ed25519 to X25519 public-key conversion |
| the `tackycrypto` package (`ext/crypto/tackycrypto.c`), moved 2026-10-07 | LibreSSL EVP | X25519 key pairs and agreement; HKDF-SHA256; AES-256-GCM; SHA-2 and SHA-3 digests (XEP-0300's names); HMAC and PBKDF2 for SCRAM |
| SQLCipher's provider (`sqlcipher/sqlcipher_tacky.c`), moved 2026-10-07 | LibreSSL EVP, PKCS5_PBKDF2_HMAC | HMAC and PBKDF2 over SHA-1, SHA-256 and SHA-512; AES-256-CBC without padding over whole pages |

The ratchet itself, the Curve25519 arithmetic it runs on and XEdDSA moved
out of libomemo-c into `tacky-omemo`, which stands on this crate;
the provider row above is history, kept for the vectors `tests/consumers.rs`
still reproduces.

The SQLCipher provider itself lives in `sqlcipher/sqlcipher_tacky.c`, beside
this crate rather than under it (it is Tcl-free C over `tacky_crypto.h`, not
Rust); the sqlite3 Tcl package's build (`deps.mk`'s `sqlite3`) compiles it
into the `sqlite3` package alongside SQLCipher's own amalgamation.

## Layout

| file | what |
|---|---|
| `src/lib.rs` | `Error` (three variants: `Random`, `Length`, `Invalid`) and `ct_eq` |
| `src/random.rs` | `fill`: the operating system's generator |
| `src/hash.rs` | `Hash`, one-shot and streaming `Digest` and `Hmac`, `hkdf_sha256`, `pbkdf2` |
| `src/aes.rs` | `Mode` (CBC with PKCS#7, CBC without padding, CTR), `encrypt`, `decrypt`, `gcm_seal`, `gcm_open` |
| `src/curve.rs` | `x25519_public`, `x25519`, `ed25519_to_x25519` |
| `src/ffi.rs`, `include/tacky_crypto.h` | the same face for C: `tacky_crypto_*`, status codes, every result into a caller's buffer |
| `tests/ffi.rs` | the C ABI called as C would, every code provoked, the header compiled with `-Werror` |
| `tests/consumers.rs` | the three consumers' constructions rebuilt from the primitives |
| `tests/wipe.rs` | key material zeroed before its memory is freed: an allocator that scans every freed block for a known key's state |
| `src/otr/` | OTR version 3's cryptography behind objects (since 2026-10-21): `dsa` (the long-term DSA-1024 key, RFC 6979 nonces, signatures over a MAC taken mod q), `ake::Dh` (a 1536-bit MODP key pair with the AKE's commitment and derived keys), `keys::SessionKeys` (a data-phase pairing), `smp::Smp` (the Socialist Millionaires' Protocol's arithmetic), `group` and `mpi`; `otr/ffi.rs` is their C face, `tacky_otr_*` in the header's last section |
| `tests/otr.rs` | an AKE, data and SMP through the C ABI as a caller frames them, every documented error, header and source agreeing |
| `tests/otr/smp_kat.py` | an independent SMP over Python's integers, printing the known answers `src/otr/smp.rs` checks |

Nothing here implements a primitive: `aes`, `aes-gcm`, `cbc`, `ctr`, `hmac`,
`sha1`, `sha2`, `sha3`, `hkdf`, `pbkdf2`, `x25519-dalek`, `curve25519-dalek` and
`getrandom` do, all pure Rust, constant-time where it matters, with hardware
AES where the target has it. The one exception is OTR (`src/otr/`), whose
DSA signing (FIPS 186-4 with RFC 6979's nonce) and SMP are written here over
`crypto-bigint`'s constant-time modular arithmetic, since no maintained
crate signs a 32-byte value mod q or speaks SMP; domain parameters come from
`crypto-primes`, and the vectors are RFC 6979 A.2.1's and an independent
SMP's. Every secret of it lives in an object that wipes it when dropped.

Key material is zeroed when the state holding it is dropped (review of
2026-10-07, S2): the cipher crates by their `zeroize` features (`aes`, `cbc`,
`ctr`, `aes-gcm`, and `ghash` and `polyval` for the GHASH key), the digest,
HMAC and HKDF states by `src/hash.rs`'s `Wiped`, since `hmac` 0.12, the SHA
crates and `hkdf` 0.12 have no such feature. What stays out of reach is the
crates' own stack temporaries (HMAC's finishing copy of its outer state,
HKDF's per-block clone, PBKDF2's keyed HMAC for the whole derivation); the
heap, where a freed block keeps its bytes until reused, is clean.

## Building and testing

Its own workspace root, deliberately: there is no Cargo workspace in this
repository since the restructure of 2026-10-07 (every crate here, this one
included, stands alone, built into one shared target tree). `deps.mk`
names this manifest (`TACKY_CRYPTO_CARGO`): `make tacky-crypto` builds
`libtacky_crypto.a` in release, and `test-rust` runs the suite below.
Alone, in the build image:

```sh
docker/run.sh bash -c 'cd /src/tacky-crypto && \
    CARGO_HOME=/src/_build/linux/.cargo CARGO_TARGET_DIR=/src/_build/linux/target \
    cargo test --offline'
```

Every known-answer vector is cited where it is used: FIPS 180-4, RFC 6234
and NIST's FIPS 202 examples for the digests, RFC 4231, RFC 2202 and NIST's
HMAC-SHA3 examples for HMAC, RFC 5869 for HKDF, RFC 6070 and RFC 7914 for
PBKDF2 (Python's hashlib the referee where no vector is published: PBKDF2
over SHA-3), NIST SP 800-38A for CBC and CTR, McGrew and Viega's GCM test
vectors, RFC 7748 and RFC 8032 for the curve. Coverage is measured the way
`deps.mk`'s `coverage-rust` measures this crate, among the four
(`-C instrument-coverage`, `llvm-profdata-19`, `llvm-cov-19`) and is 100 %
of lines in every file.

## Not yet

- LibreSSL is left to the media stack's libdatachannel (DTLS-SRTP); this
  crate has no TLS to offer it.
- `pbkdf2` and `encrypt` return fresh buffers; an in-place page cipher for
  SQLCipher can come when its throughput is measured to matter.
