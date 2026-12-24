# tacky-openpgp

OpenPGP (RFC 9580, RFC 4880) over [rPGP](https://github.com/rpgp/rpgp), the
library Delta Chat uses, as one Rust crate with a C ABI: keys and bytes in,
bytes out. No keyring, no trust model, no state, no files, no network. In
libtacky `tacky/xmpp/modules/ox.tcl` is what uses it (XEP-0373, XEP-0374),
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
passes of Argon2 for a passphrase. A revoked key is refused, a revoked or
expired subkey not used. A message signature by MD5, SHA-1 or RIPEMD-160
counts as none. `tests/hostile.rs` holds each.

## RSA and RUSTSEC-2023-0071

rPGP carries the `rsa` crate, because peers have RSA keys. The Marvin timing
leak (RUSTSEC-2023-0071) is in RSA's private operations and was fixed in rsa
0.10, which this crate locks. Besides, it never holds an RSA secret key: none
is generated, and one handed in, by a restored backup for instance, is
refused, as DSA and Elgamal ones are.

## Tests

`cargo test` runs them: `tests/openpgp.rs` (every call, other
implementations' keys and messages), `tests/hostile.rs`, `tests/ffi.rs` (the
C ABI) and `tests/gnupg.rs`, which needs `gpg` 2.1 or later on `PATH` and
passes without it unless `TACKY_REQUIRE_GPG=1`.
