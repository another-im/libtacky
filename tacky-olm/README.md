# tacky-olm

Olm and Megolm, the end-to-end encryption of Matrix, as one Rust crate with a
C ABI over vodozemac (matrix-org's implementation, the one Element's clients
use; Apache-2.0, audited by Least Authority). What a device needs to take part
in encrypted Matrix rooms and direct chats through a gateway: an Olm account
(the device's Ed25519 and Curve25519 identity keys, its one-time and fallback
keys), Olm sessions with other devices (`m.olm.v1.curve25519-aes-sha2`),
Megolm sessions outbound and inbound (`m.megolm.v1.aes-sha2`), the SAS of
interactive verification (`m.sas.v1`, `hkdf-hmac-sha256.v2` MACs), Ed25519
keypairs for the cross-signing keys, Ed25519 verification and, since 1.3.0,
the encryption of server-side key backup
(`m.megolm_backup.v1.curve25519-aes-sha2`, vodozemac's `pk_encryption`,
libolm's PkEncryption) with the spec's base58 recovery key.

Nothing of Matrix above the ratchets is here: the JSON (canonical, signed,
checked), the device lists, who gets a room key, the to-device envelopes and
their five checks, rotation, trust and the store are the caller's. In
libtacky that is `tacky/xmpp/matrix.tcl` and its module, over the Tcl binding
`ext/olm` (the package `tacky::olm`). The crate is a sibling of tacky-omemo
and not part of it: tacky-omemo is the OMEMO ratchet over tacky-crypto alone,
and vodozemac brings serde, prost and its own RustCrypto stack, which OMEMO
has no use for.

## Layout

| file | what |
|---|---|
| `src/lib.rs` | the Matrix session configurations (`olm_config`, `megolm_config`: version 1 of each), `key_lines`, the one-time keys as text, and base58 with the recovery key (`recovery_key`, `recovery_secret`) |
| `src/ffi.rs`, `include/tacky_olm.h` | the C ABI: the handles (account, session, outbound and inbound group session, SAS, keypair), status codes, every result into a caller's buffer; the header is where each function's contract is written |
| `tests/ffi.rs` | the C ABI called as C would: an Olm conversation both ways, a Megolm session shared and exported, the account's keys, a SAS run, RFC 8032's keypair vector, every refusal and every NULL, a probe that changes nothing, the header compiled with `-Werror` |
| `tests/fixtures.rs` | the crate against libolm: `tests/fixtures/vectors.txt` (libolm 3.2.16 through python-olm, written by `tests/client/fixtures/matrix/gen.py` at the repository's root) and `pickles.txt`, libolm's accounts and sessions as vodozemac pickles |
| `fuzz/` | the fuzz target `olm` (fuzz.mk): everything a peer, the gateway or the store hands the ABI as bytes |

## The C ABI

`tacky_omemo.h`'s conventions, written out at the top of the header: bytes
as pointer and length, keys, ids, signatures, ciphertexts and session keys as
unpadded base64 (NUL-terminated in, ASCII out) so the caller never
re-encodes what Matrix carries, a result of a length only the call knows by
`out`/`out_cap`/`out_len` with a size probe at `out_cap` 0 that changes
nothing (not the session it would have advanced, nor the one-time key it
would have spent: such a call works on a copy kept only once its result is
delivered), 0 or a negative `TACKY_OLM_E_*` status, handles freed by their
`_free`, one thread at a time per handle. Every panic is caught at the
boundary (`TACKY_OLM_E_INTERNAL`); a value the crate hands out that holds a
secret (a session key, a plaintext, a pickle) is wiped once copied.

`_to_bytes` gives vodozemac's pickle as JSON, unencrypted: the secrets are at
rest in the caller's encrypted store (libtacky's SQLCipher, under the main
tier's key), as tacky-omemo's `to_bytes` are. The header says which calls
change a handle and so when to persist it; after `session_inbound` the
account and the new session go to disk in one transaction.

The ABI is the design's (`matrix-e2ee-design.md` at the workspace, section
3.1) with one addition its section 3.2 asked for: `tacky_olm_keypair_*`, an
Ed25519 keypair from a 32-byte seed for the cross-signing keys, which belong
to no device's account.

## vodozemac 0.11

The crate pins vodozemac 0.11.2, the first release out of RUSTSEC-2026-0451
(GHSA-v27v-f96q-qhjq: up to 0.11.1 every Olm root-ratchet step left the new
root and chain key unzeroized in freed heap). It was on 0.10.0 until then,
0.11 needing Rust 1.89 where the floor was 1.85; the floor is 1.91 since
libtacky 1.2.0. Nothing this crate calls changed from 0.10: 0.11 added HPKE,
a skip-3DH session constructor and a `precomputed-tables` switch (off here
with the other default features), and fixed a libolm-pickle import that only
the tests do (the library has `libolm-compat` since 1.3.0 only because
vodozemac's `insecure-pk-encryption`, the key backup's scheme, pulls it in;
the ABI calls none of its importers): the account pickles in
`tests/fixtures/pickles.txt` were written again for it, their next one-time
key id one higher.

One fault up to 0.11.1, which the fuzz target found:
`Ed25519PublicKey::from_base64` let 44 characters of unpadded base64 through
its length check and copied their 33 bytes into 32, a panic. 0.11.2 mends it;
`tacky_olm_verify` still decodes the key itself and refuses anything but 32
bytes (`fuzz/regressions/olm/ed25519-44`).

## Building and testing

The crate is its own workspace root, built by its own manifest into the
shared `CARGO_TARGET_DIR` (deps.mk's `TACKY_OLM_A`, always release). In the
build image:

```sh
docker/run.sh sh -c 'cd /src/tacky-olm && \
    CARGO_HOME=/src/_build/linux/.cargo CARGO_TARGET_DIR=/src/_build/linux/target \
    cargo test --offline --locked'
```

`make test-rust` runs the same with the other crates, and coverage-rust
counts `src/ffi.rs` (every line, from `tests/ffi.rs` and
`tests/fixtures.rs`).

The fixtures come from a second implementation: libolm, the C++ reference
Element ran before vodozemac, through python-olm 3.2.16 (wheel pinned by
hash), its randomness replaced by a SHA-256 counter stream so a rerun writes
the same bytes. `tests/fixtures.rs` reads them through the C ABI: the
identity keys an account's pickle carries and its one-time and fallback
keys, libolm's signatures (over a DeviceKeys and a KeyObject) verified and
made again, the Olm transcript decrypted on both sides from the state libolm
left (pre-key messages against a one-time key, which is spent, and against
the fallback key, which stays; normal messages out of order; a duplicate
refused), the Megolm session key decrypting ten messages at their indices,
its export at index 3 libolm's byte for byte and decrypting only from 3, the
outbound session restored from libolm giving libolm's key at index 10 and
encrypting on. The key backup: libolm's private key gives libolm's public key
and the recovery key `gen.py` derived with a base58 of its own, libolm's
`session_data` opens to the BackupSessionData whose exported key imports to
the Megolm session, ours opens with the key and with no other. The SAS: vodozemac takes no ephemeral secret from outside, so
the test writes the SAS of the spec out over RustCrypto (X25519, HKDF and
HMAC from the dev-dependencies, not from this crate), shows it gives libolm's
bytes, emoji, decimals and MACs from the private keys `gen.py` recorded, and
then that a tacky-olm SAS established against libolm's party agrees with it
both ways. libolm's pickles are converted to vodozemac's by vodozemac's own
importer in the test build only (`libolm-compat` as a dev-dependency
feature); `cargo test --test fixtures -- --ignored write_pickles` writes
`pickles.txt` again, and `pickles_are_current` fails when it is stale.

The fuzz target is built alone with
`docker/run.sh docker/in-image.sh fuzz-build-olm FUZZ_CRATES=tacky-olm` and
run with `make fuzz-olm`; its seeds are `tools/fuzz/seeds.py`'s, from the
fixtures.

## Licence

GPL-3.0-or-later, as the rest of the repository. vodozemac is Apache-2.0,
which the GPL version 3 accepts one way (Apache-2.0 code may be combined
into a GPLv3 work); `NOTICE` beside this file carries its attribution, and
every distribution of a build with this crate in it carries `NOTICE` too.
