# tacky-openpgp

OpenPGP (RFC 9580, RFC 4880) over [rPGP](https://github.com/rpgp/rpgp), the
library Delta Chat uses, as one Rust crate with a C ABI: keys and bytes in,
bytes out. No keyring, no trust model, no state, no files, no network. In
libtacky `tacky/xmpp/encryption/openpgp/openpgp.tcl` is what uses it (XEP-0373, XEP-0374),
over the Tcl binding `ext/openpgp`, the package `tacky::openpgp`;
`WITH_OPENPGP=0` leaves both out of the build.

- `keygen`: a v4 key, Ed25519 to sign and certify, a Cv25519 subkey to
  encrypt, one user id;
- `encrypt` and `decrypt`: signed, then encrypted to every recipient; SEIPDv1
  as GnuPG reads it, or SEIPDv2; both read;
- `symmetric_encrypt` and `symmetric_decrypt`: under a passphrase (Delta
  Chat's SecureJoin);
- `secret_encrypt` and `secret_decrypt`: XEP-0373's secret key backup;
- `sign` and `verify`: detached signatures;
- `minimal`: a public key down to its holder's newest valid self-signatures,
  what to store of a peer's key; `info`, `fingerprint`, `armor`, `dearmor`.

## Hostile input

Keys and messages come from strangers, so each cost is bounded before it is
paid: 256 KiB and 1024 components a key, four self-signatures checked for
each part, 1024 recipients and 8 signatures a message, the plaintext the
caller allows, one compressed packet inside another, and 128 MiB and four
passes of Argon2 for a passphrase. A key is walked before rPGP parses it: DSA,
Elgamal, Ed448 and X448 keys and RSA ones under 2048 or over 4096 bits are not
read. The keys checked last are remembered, so a sender's key costs once, not
with every message. A revoked key is told apart from an unreadable one and
refused; a revoked or expired subkey is not used, and what an expired key signs
counts as unsigned, as does a signature by MD5, SHA-1 or RIPEMD-160 or one that
names nobody. `tests/hostile.rs` holds each.

## Which rPGP, and its advisories

rPGP 0.22.1, the newest release without pre-release dependencies: 0.23 cannot
be built without ed448-goldilocks, x448 and sha1-checked, none of them released.
It brings two crates with an advisory, neither within reach (`audit.toml` says
it in full): rsa 0.9 leaks through the timing of RSA's secret key operations
(RUSTSEC-2023-0071), and this crate never holds an RSA secret key, none is made
and one handed in is refused; curve25519-dalek 4.1.3 errs in AVX-512 code that a
stable compiler does not build (RUSTSEC-2026-0620).

## Tests

`cargo test` runs them: `tests/openpgp.rs` (every call, other
implementations' keys and messages), `tests/hostile.rs`, `tests/ffi.rs` (the
C ABI) and `tests/gnupg.rs`, which needs `gpg` 2.1 or later on `PATH` and
passes without it unless `TACKY_REQUIRE_GPG=1`.
