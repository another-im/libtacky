# tacky-otr

The cryptography of Off-the-Record Messaging, protocol version 3, as one Rust
crate with a C ABI. Every key and secret of the protocol lives behind one of
four objects that wipe it when dropped; the caller hands public values in and
takes public values out:

- `dsa`: the long-term DSA-1024 key (generation, the private format a caller
  stores, PUBKEY, the fingerprint libotr shows), signatures over a 32-byte MAC
  taken mod q with RFC 6979's deterministic nonce, and a peer's signature
  checked;
- `ake::Dh`: a key pair of RFC 3526's 1536-bit MODP group with the AKE's
  commitment and derived keys (ssid, c, c', m1, m2, m1', m2'), used by naming
  them;
- `keys::SessionKeys`: one pairing of the data phase (AES-CTR and HMAC-SHA1,
  the receiving MAC key revealed once forgotten, the extra key);
- `smp::Smp`: the Socialist Millionaires' Protocol's arithmetic.

Nothing of the protocol above that is here: message formats, the state
machines, fragments, TLVs and what is kept on disk are the caller's. In
libtacky that is `tacky/xmpp/encryption/otr/otr-protocol.tcl`, over the Tcl binding `ext/otr` (the
package `tacky::otr`).

Every computation on a secret is constant time (crypto-bigint's Montgomery
arithmetic); DSA's domain parameters come from crypto-primes. The hashes,
HMAC, AES-CTR and random bytes are `tacky-crypto`'s. Inputs a peer controls
are parsed with every length bounded, and anything malformed is an error,
never a panic.

Until libtacky 1.3 this was `tacky-crypto`'s module `otr`; the code, the
vectors and the C functions are the same, the header (`include/tacky_otr.h`)
and its status codes (`TACKY_OTR_E_*`, the same values) are new.

## Layout

| file | what |
|---|---|
| `src/lib.rs` | the crate's map; `Error` is tacky-crypto's |
| `src/dsa.rs`, `src/ake.rs`, `src/keys.rs`, `src/smp.rs` | the four objects; `src/group.rs` and `src/mpi.rs` the group and the MPI format beneath them |
| `src/ffi.rs`, `include/tacky_otr.h` | the C ABI, `tacky_otr_*`: status codes, every result into a caller's buffer; the header is where each function's contract is written |
| `tests/ffi.rs` | an AKE, data and SMP through the C ABI as a caller frames them, every documented error, header and source agreeing, the header compiled with `-Werror` |
| `tests/wipe.rs` | the DSA key's x and SMP's hashed secret zeroed before their memory is freed |
| `tests/otr/smp_kat.py` | an independent SMP over Python's integers, printing the known answers `src/smp.rs` checks |
| `fuzz/` | the fuzz target `otr` (fuzz.mk): what a peer sends, through the C ABI |

## Building and testing

Its own workspace root, like every crate of libtacky; `deps.mk` builds
`libtacky_otr.a` in release and `test-rust` runs the suite. Alone, in the
build image:

```sh
docker/run.sh bash -c 'cd /src/tacky-otr && \
    CARGO_HOME=/src/_build/linux/.cargo CARGO_TARGET_DIR=/src/_build/linux/target \
    cargo test --offline'
```
