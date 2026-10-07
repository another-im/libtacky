# tacky-keyring

The client's keyring: a store's random 256-bit data-encryption key (DEK)
wrapped once per way of unlocking it, in a JSON file beside the database
(`<store>.keys`), plus the primitives that file and the sealed XEP-0227
backup are built from. It is `tacky-storage/src/keyring.rs` on its own
(LOCALSTORE.md §3, 2026-09-29): the host owns SQLite now, and this is what
Rust keeps. Pure Rust, `#![forbid(unsafe_code)]`, no dependency that touches a
database, so the wasm worker takes it unchanged.

The C ABI over it is `tacky_keyring_call` in tacky-core's `ffi::keyring`
(one stateless JSON call per method); libtacky's `ext/keyring` binds
that for Tcl.

## The file

Each slot is the DEK encrypted with XChaCha20-Poly1305 under a
key-encryption key: Argon2id of the passphrase or PIN (with a per-slot
salt and the parameters recorded), or 32 raw bytes the host keeps for the
`device` slot. The slot name is the AEAD's associated data, so a blob
cannot be moved from one slot to another. `pin` may additionally be bound
to a device secret (`"hw": true`), in which case the PIN alone is refused.

```json
{
  "version": 1,
  "autolock": 900,
  "slots": {
    "pin": {
      "kdf": {"kind": "argon2id", "salt": "<b64 16 bytes>", "m_kib": 65536, "t": 3, "p": 1},
      "nonce": "<b64 24 bytes>",
      "wrapped": "<b64 48 bytes: 32 of DEK + 16 of tag>"
    },
    "device": {"kdf": {"kind": "none"}, "nonce": "…", "wrapped": "…"}
  }
}
```

`autolock` is seconds of inactivity before the store locks (0 = never;
`null` until chosen, then 900 while a `pin` slot exists). `"pending_rekey":
true` marks a keyring written for a store still under its old passphrase.
Every mutation writes a sibling temporary file and renames it into place,
and a keyring with no slots is never written. **The format does not
change**: a file written before the split unlocks after it.

## Primitives

```rust
pub fn argon2id(secret: &[u8], salt: &[u8], m_kib: u32, t: u32, p: u32) -> Result<Zeroizing<[u8; 32]>>
pub fn seal(key: &[u8; 32], nonce: &[u8; 24], aad: &[u8], plain: &[u8]) -> Vec<u8>
pub fn open(key: &[u8; 32], nonce: &[u8; 24], aad: &[u8], sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>>
pub fn random(n: usize) -> Vec<u8>
```

A derived key and an opened plaintext come back in `zeroize::Zeroizing`
(re-exported as `tacky_keyring::zeroize`), wiped when dropped.

## Feature

- `fast-kdf`: Argon2id at 8 MiB and one pass instead of 64 MiB and three,
  for the short test suite (`cargo test --features fast-kdf`). A release
  build with it on does not compile. Reading follows the parameters
  recorded in the file, so a fast-kdf build opens what a full one wrote and
  the other way round.

## License

GPL-3.0 (the repository's LICENSE, at libtacky's root).
