# tacky-mtproto

MTProto 2.0's end-to-end encryption, the cryptography of Telegram's secret
chats (core.telegram.org/api/end-to-end), as one Rust crate with a C ABI:

- `dh_check`: the server's p and g and a peer's g_a or g_b, as
  /mtproto/security_guidelines asks (p a safe 2048-bit prime, g one of 2 to 7
  with its condition on p, the peer's value inside the safe range);
- `dh_keypair`, `dh_agree`: the private exponent from the operating system's
  bytes and the server's random, g^a, and the shared key, in constant time
  (crypto-bigint);
- `key_fingerprint`, `seal`, `open`: the key's fingerprint and one message
  sealed and opened under the shared key (the message key, its KDF and
  AES-256-IGE; MTProto 1.0's SHA-1 message key is not taken);
- `Ige`, `file_fingerprint`: AES-256-IGE for files, fed in whole blocks, and
  a file key's fingerprint.

Bytes in, bytes out: the shared key outlives the process, so the caller
stores it and passes it to every call; the one object, the IGE cipher, wipes
its state when dropped. The protocol above it (the TL objects, layers,
sequence numbers, re-keying and what is kept on disk) is the caller's. In
libtacky that is `tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl`, over the Tcl binding `ext/mtproto`
(the package `tacky::mtproto`). Random bytes and the constant-time comparison
are `tacky-crypto`'s.

Until libtacky 1.3 this was `tacky-crypto`'s module `mtproto`; the code, the
vectors and the C functions are the same, the header
(`include/tacky_mtproto.h`) and its status codes (`TACKY_MTPROTO_E_*`, the
same values) are new.

## Layout

| file | what |
|---|---|
| `src/lib.rs` | the protocol's cryptography; `Error` is tacky-crypto's |
| `src/ffi.rs`, `include/tacky_mtproto.h` | the C ABI, `tacky_mtproto_*`: status codes, every result into a caller's buffer; the header is where each function's contract is written |
| `tests/ffi.rs` | one vector per function through the C ABI, every documented code, header and source agreeing, the header compiled with `-Werror` |
| `tests/wipe.rs` | plaintexts and the IGE cipher's key schedule and chain zeroed before their memory is freed |
| `tests/mtproto/vectors.txt` | the vectors of a second implementation (hashlib, tgcrypto and Python integers: `tests/client/fixtures/mtproto/gen.py` at the repository's root) |
| `fuzz/` | the fuzz target `mtproto` (fuzz.mk): what a peer or the server sends, through the C ABI |

## Building and testing

Its own workspace root, like every crate of libtacky; `deps.mk` builds
`libtacky_mtproto.a` in release and `test-rust` runs the suite. Alone, in the
build image:

```sh
docker/run.sh bash -c 'cd /src/tacky-mtproto && \
    CARGO_HOME=/src/_build/linux/.cargo CARGO_TARGET_DIR=/src/_build/linux/target \
    cargo test --offline'
```
