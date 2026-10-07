# tacky-omemo

The OMEMO ratchet (XEP-0384) as one Rust crate with a C ABI: X3DH, the Double
Ratchet, XEdDSA, the wire framing and the payload cipher of OMEMO 0.3
(`eu.siacs.conversations.axolotl`). It was written from scratch after
mierenhoop's picomemo, keeping libsignal's wire behaviour, and replaced
libomemo-c and the C of `native/tacky-omemo` on 2026-10-07. The only C left
is the Tcl glue over `include/tacky_omemo.h`, `ext/omemo`; the rest
of OMEMO is `tacky/xmpp/client/modules/omemo.tcl`.

It covers what a device needs to take part in OMEMO and nothing of XMPP. The
host (Tcl, as the first Tacky's `omemo.tcl` over picomemo) publishes the
bundle and the device list, carries the bytes in the stanzas, keeps what
`to_bytes` gives it in its own database, and decides whom to trust. Nothing
here stores, fetches or trusts anything.

## Layout

| file | what |
|---|---|
| `src/lib.rs` | `Key`, `KeyPair`, `Error` (`Random`, `Encoding`, `Crypto`, `State`, `Identity`), the `Profile` trait and `Legacy`, OMEMO 0.3's constants |
| `src/protobuf.rs` | the varints and length-delimited fields OMEMO uses, written and read without a schema compiler |
| `src/wire.rs` | the ratchet message and the pre-key message, with the profile's version byte, key prefix and MAC |
| `src/xeddsa.rs` | `sign` and `verify` as libsignal makes them, over curve25519-dalek |
| `src/store.rs` | `Store`: identity, signed pre-key and the one before it, 100 one-time pre-keys, `Bundle`, `to_bytes` |
| `src/session.rs` | `Session<P>`: `initiate`, `accept`, `encrypt_key`, `decrypt_key`, `wants_heartbeat`, `to_bytes` and its versions |
| `src/payload.rs` | `seal` and `open`: AES-128-GCM with the key and tag wrapped together |
| `src/ffi.rs`, `include/tacky_omemo.h` | the C ABI: opaque store and session handles, status codes, every result into a caller's buffer |
| `tests/ffi.rs` | the C ABI called as C would, a whole exchange through it alone, every code provoked, the header compiled with `-Werror` |
| `tests/interop.rs` | the picomemo oracle (feature `oracle`) |
| `tests/wipe.rs` | a global allocator that looks through freed memory for the secrets a case watches: what the crate frees holds none |
| `tests/picomemo/` | picomemo, vendored, and `shim.c`, the sizes of its structs |
| `tests/vectors/libsignal.rs` | libsignal's known answers for the X3DH and the first chains, included by `src/session.rs`'s tests |
| `tests/fixtures/` | stores, sessions and messages written by the version 1 code, for the upgrade test |

The ratchet is generic over a `Profile`: OMEMO 2 differs from 0.3 in
constants and encodings, not in the ratchet, and will be a second type.
`Session<Legacy>` is the only one now, and the only one the C ABI has. The
header notes where a profile argument would go. Hashing, AES and X25519 come
from tacky-crypto, and the Edwards arithmetic for XEdDSA from
curve25519-dalek. The crate implements no primitive itself.

## Where it parts from libsignal and picomemo

`src/session.rs`, `src/store.rs` and `src/xeddsa.rs` say why in their docs.
In short:

- Alice's first sending chain comes from a ratchet pair of her own, as in
  libsignal. picomemo uses the X3DH base key for it. The wire cannot tell the
  difference.
- A pre-key message with a new base key on an existing session means the peer
  started over. The session is accepted from it anew, as libsignal does;
  picomemo keeps the old state and fails the MAC. The state it replaces is
  kept as the previous one and tried when the current one refuses a message,
  libsignal's archive cut to one state, so two devices that initiated at once
  converge.
- A restart under another identity key than the session's is refused as
  `Identity` (`TACKY_OMEMO_E_IDENTITY`) once it has verified, with nothing
  changed, where libsignal asks its identity store: a new identity under a
  device goes through the host's trust and `accept`, never silently into an
  existing session. `tacky_omemo_prekey_message_identity` names the key it
  claims.
- A pre-key message whose key exchange was accepted before and is neither
  state's any longer is a replay, `State`: the session remembers the last 40
  base keys, the store those of key exchanges without a one-time pre-key for
  as long as their signed pre-key lives (at most 2000), so a dropped session
  cannot be recreated from one either.
- The session's bytes carry a format version (2) and the profile; a record
  of version 1, from before 2026-10-07, is read and written back as 2.
- A message replayed in the current chain is `State`. One from a chain the
  ratchet has left is `Crypto`, but for a repeated key exchange, which an
  initiator sends only on its first chain: `State`. libsignal remembers
  five old chains to tell the rest apart; this crate and picomemo do not.
- Skipped message keys live in the session: up to 1000 of them, and at most
  2000 skipped in one go (libsignal's limit). picomemo hands them to callbacks.
- A bundle without one-time pre-keys can still start a session. picomemo
  requires one.
- One id counter serves both kinds of pre-key, where libsignal and picomemo
  keep two.
- XEdDSA follows libsignal rather than the specification: the secret is never
  negated, and the sign bit of the Edwards point travels in the signature's
  top bit, as every OMEMO 0.3 client expects.
- The version byte is read as libsignal reads it, the message version in
  the high nibble (3), with the sender's version in the low one taken when
  it is 3 or more: 0x34 is read, 0x32 is not.
- XEdDSA verification refuses a key of small order, under which a forged
  signature would verify every other time; signing refuses 33 bytes
  beginning 0x05, a key as the wire encodes it.
- A store record is checked as it is read: no id 0 or twice, a next id above
  every id, signed pre-keys whose signatures verify. The previous signed
  pre-key can be forgotten before the next rotation
  (`forget_previous_signed_prekey`).
- Our heartbeat wraps empty key material. picomemo's wraps 32 zero bytes.
  Either is accepted; what marks a heartbeat is the missing `<payload>`.

## Building and testing

This crate is its own workspace root, like tacky-crypto. Run it in the build
image:

```sh
docker/run.sh sh -c 'cd /src/tacky-omemo && \
    CARGO_HOME=/src/_build/linux/.cargo CARGO_TARGET_DIR=/src/_build/linux/target \
    cargo test --offline --locked --features oracle'
```

Without `--features oracle` the C compiler is not needed and the interop
tests are left out. With it, `build.rs` compiles picomemo's `omemo.c`, its
HACL* curve arithmetic (`hacl.c`) and `shim.c` into the test build.
`tests/interop.rs` supplies the symmetric half of picomemo's driver (HMAC,
HKDF, AES-CBC, AES-GCM, compare) from tacky-crypto, so the only C crypto
linked in is the curve. The tests then hold this ratchet against picomemo in
both directions:

- either side initiates and the other accepts;
- XEdDSA signatures over a signed pre-key come out byte for byte the same
  from both signers given the same random bytes, and each verifier accepts
  the other's;
- payloads sealed on one side open on the other;
- picomemo's messages arrive out of order and with a gap;
- picomemo starts over against our session, and its two key exchanges
  replayed are refused;
- both sides initiate at once, and converge on picomemo's session (picomemo
  refuses a key exchange while its own is unanswered);
- picomemo refuses a key exchange without a one-time pre-key, which it
  cannot make either;
- heartbeats go both ways;
- a session restored from `to_bytes` keeps talking.

What picomemo cannot check, it shares or lacks: its symmetric half is
tacky-crypto here, its XEdDSA signer is reached through a transcription of
its private signing function (its verifier only through
`omemoInitiateSession`), and it has no X3DH without a one-time pre-key.
`src/session.rs` holds the X3DH and the first chains against
libsignal-protocol-java's RatchetingSessionTest and libsignal-protocol-c's
chain-key vector (`tests/vectors/libsignal.rs`, where their source and the
one difference, an unclamped key in Alice's half, are written down), and
the variant with a one-time pre-key against values computed apart with
pyca/cryptography.

Out-of-order delivery is tested only where we receive. picomemo's default
callbacks drop the keys it skips.

`tests/picomemo/` is picomemo at commit
`616b7014ea293a1fd5f785b2535db5bdaa0acfdf` of 2026-08-03, under its own ISC
licence (`tests/picomemo/LICENSE`). It is compiled only with `oracle`, for
the tests; the library has no C in it.

Coverage is measured the way `deps.mk`'s `coverage-rust` measures each of
the four crates: `-C instrument-coverage`, `llvm-profdata-19` and
`llvm-cov-19`, over every test binary with `--features oracle`. The result
is 100 % of lines in every file of `src/`; regions fall short on `?` returns the tests
do not provoke one by one. One catch: the `#[no_mangle]` functions exist,
uncalled, in every test binary that links the crate, and llvm-cov takes
their counts from the first object it is given. Give it the `ffi` test
binary first.

## Not yet

- OMEMO 2: a second `Profile`, its payload in `payload.rs`, its Ed25519
  identity in `xeddsa.rs`, and a profile argument in the ABI.
