# tacky-omemo

The OMEMO ratchet (XEP-0384) as one Rust crate with a C ABI: X3DH, the Double
Ratchet, XEdDSA, the wire framing and the payload cipher of OMEMO 0.3
(`eu.siacs.conversations.axolotl`) and of OMEMO 2 (`urn:xmpp:omemo:2`,
XEP-0384 0.8 and later), under one identity. It was written from scratch after
mierenhoop's picomemo, keeping libsignal's wire behaviour, and replaced
libomemo-c and the C of `native/tacky-omemo` on 2026-10-07. The only C left
is the Tcl glue over `include/tacky_omemo.h`, `ext/omemo`; the rest
of OMEMO is `tacky/xmpp/modules/omemo.tcl`.

It covers what a device needs to take part in OMEMO and nothing of XMPP. The
host (Tcl, as the first Tacky's `omemo.tcl` over picomemo) publishes the
bundle and the device list, carries the bytes in the stanzas, keeps what
`to_bytes` gives it in its own database, and decides whom to trust. Nothing
here stores, fetches or trusts anything.

## Layout

| file | what |
|---|---|
| `src/lib.rs` | `Key`, `KeyPair`, `Error` (`Random`, `Encoding`, `Crypto`, `State`, `Gap`, `Prekey`, `Identity`), the `Profile` trait, `Legacy` (OMEMO 0.3) and `V2` (OMEMO 2) |
| `src/protobuf.rs` | the varints and length-delimited fields OMEMO uses, written and read without a schema compiler |
| `src/wire.rs` | the ratchet message and the pre-key message, with the profile's version byte, key prefix and MAC (appended for OMEMO 0.3, an `OMEMOAuthenticatedMessage` for OMEMO 2) |
| `src/xeddsa.rs` | `sign` and `verify` as libsignal makes them; `sign_ed25519`, `verify_ed25519` and `ed25519_identity` as the specification makes them, for OMEMO 2; the two identity forms converted; over curve25519-dalek |
| `src/store.rs` | `Store`: identity, signed pre-key (signed for both profiles) and the one before it, 100 one-time pre-keys, `Bundle` per profile, `to_bytes` |
| `src/session.rs` | `Session<P>`: `initiate`, `restart`, `accept`, `encrypt_key`, `decrypt_key`, `lookahead`, `wants_heartbeat`, `to_bytes` and its versions; `AnySession`, either profile behind one type, and `record_profile` |
| `src/payload.rs` | `seal` and `open`: AES-128-GCM with the key and tag wrapped together; `seal_v2` and `open_v2`: OMEMO 2's HKDF, AES-256-CBC and truncated HMAC |
| `src/ffi.rs`, `include/tacky_omemo.h` | the C ABI: opaque store and session handles, status codes, every result into a caller's buffer |
| `tests/ffi.rs` | the C ABI called as C would, a whole exchange through it alone, every code provoked, the header compiled with `-Werror` |
| `tests/interop.rs` | the picomemo oracle (feature `oracle`), OMEMO 0.3 and OMEMO 2 |
| `tests/twomemo.rs` | the python-twomemo oracle for OMEMO 2, over `tests/fixtures/twomemo/` (and `generate.py`, which wrote them) |
| `tests/wipe.rs` | a global allocator that looks through freed memory for the secrets a case watches: what the crate frees holds none |
| `tests/picomemo/` | picomemo, vendored; `shim.c`, the sizes of its structs; `omemo2.c`, picomemo built a second time as OMEMO 2 with its names prefixed `omemo2` |
| `tests/vectors/libsignal.rs` | libsignal's known answers for the X3DH and the first chains, included by `src/session.rs`'s tests |
| `tests/fixtures/` | stores, sessions and messages written by the version 1 code, for the upgrade tests; `twomemo/`, the second oracle's |
| `src/pq/` | PQ-OMEMO2 (feature `pq`, default): `transcript.rs` (KEM binding, bundle transcript v4, hybrid fingerprint, `<pq-auth>`'s transcript, `PqBundle::verify`), `payload.rs` (KMAC256, AES-256-GCM, key commitment), `wire.rs` (libsignal's version 4 messages), `keys.rs` (the store's ML-DSA identity and KEM pre-keys), `session.rs` (`PqSession`, libsignal's `SessionRecord` with SPQR) |
| `src/ffi_pq.rs` | PQ-OMEMO2's C ABI, present in every build (ENCODING without the feature, `tacky_omemo_has_pq`) |
| `tests/ffi_pq.rs` | PQ-OMEMO2 through the C ABI alone |
| `tests/libsignal-oracle/` | the interop oracle of PQ-OMEMO2, monocles' libsignal fork, a test-only crate of its own (below) |

The ratchet is generic over a `Profile`: OMEMO 2 differs from 0.3 in
constants and encodings, not in the ratchet. `Legacy` and `V2` are its two
types; the C ABI holds either behind one session handle (`AnySession`) and
takes a profile number in its `_profile` functions, the ones without the
suffix staying OMEMO 0.3's. Hashing, AES and X25519 come from tacky-crypto,
and the Edwards arithmetic for XEdDSA from curve25519-dalek. The crate
implements no primitive itself.

## OMEMO 2

`V2` is picomemo's `OMEMO2` build (its `#ifdef OMEMO2` code) and XEP-0384
0.9.1: no version byte, no 0x05 in front of keys, the KDF infos "OMEMO
X3DH", "OMEMO Root Chain" and "OMEMO Message Key Material", the protobuf
`OMEMOMessage` (n 1, pn 2, dh_pub 3, ciphertext 4) with its MAC, HMAC-SHA256
over the two identity keys and the message cut to 16 bytes, in an
`OMEMOAuthenticatedMessage` (mac 1, message 2), and the `OMEMOKeyExchange`
(pk_id 1, spk_id 2, ik 3, ek 4, message 5) around that. The payload is
`payload::seal_v2`: HKDF-SHA-256 of a fresh 32-byte key (32 zero bytes of
salt, "OMEMO Payload") into an AES-256 key, an HMAC key and an IV,
AES-256-CBC with PKCS #7, and the HMAC over the ciphertext cut to 16 bytes;
the key and that MAC, 48 bytes, are what each session wraps, and no IV
travels.

**The MAC's associated data** is XEP-0384's AD = IK_A ‖ IK_B: the
initiator's identity key first in both directions, as python-twomemo and
libomemo-c (Kaidan, Dino) bind it. Here we part from picomemo, whose OMEMO 2
build keeps OMEMO 0.3's order, the sender's key first: against it the
responder's messages fail the initiator's check, either way round. The
picomemo tests bridge that one difference (`Pico` in `tests/interop.rs`
hands picomemo its two keys swapped where the orders differ) and show it
unbridged; python-twomemo, the second oracle, needs no bridge.

**One identity, two encodings.** The store keeps one X25519 identity
secret. OMEMO 0.3 publishes its X25519 key, as before; OMEMO 2 publishes the
Ed25519 point of the same secret with its sign bit cleared (the XEdDSA
specification's `calculate_key_pair`, the scalar negated when needed), and
signs with plain Ed25519 under it, so any Ed25519 verifier takes our
signatures. A peer's OMEMO 2 key is converted to X25519 (the birational map,
its sign bit dropped) for the X3DH; the MAC binds both keys in their Ed25519
form, as published. picomemo makes its OMEMO 2 identity from an Ed25519 seed,
so its keys come with either sign bit; it signs as we do (hacl's `EdSignMod`,
the nonce over the scalar), and with the same random bytes our signatures
are its own byte for byte.

**One store for both.** The signed pre-key and the one-time pre-keys are
shared by the two bundles, under the same ids: one rotation, one refill, one
count, and a pre-key consumed by a key exchange of either profile is gone
from both. Only the signed pre-key's signature differs, so a signed pre-key
carries two (OMEMO 0.3's over `0x05 ‖ key`, OMEMO 2's over the 32 bytes). The
KDF infos keep the profiles' secrets apart and the two signed messages differ
in length; XEP-0384 says nothing against the sharing. The store record gains
the second signature as field 4 of each signed pre-key; a record without it
(every store kept before 2026-10-10, `tests/fixtures`) reads as it was and
has it made on reading, and the record it is written back as is the old one
plus that field, which the old code reads past.

Because an OMEMO 2 signature also verifies as a libsignal one under the same
identity (its s has a clear top bit, which names exactly the point it was
made under), and a libsignal one with a clear top bit as an OMEMO 2 one, the
C ABI's `store_sign` refuses under either profile what either reads as a
signed pre-key: 32 bytes, or 33 beginning 0x05.

Session records carry their profile (field 15, 2 for OMEMO 2); a record of
version 1, from before 2026-10-07, is OMEMO 0.3's.

The departures below apply to OMEMO 2 as they are written, with two
notes: the version byte and the libsignal form of XEdDSA are OMEMO 0.3's
alone (OMEMO 2 has no version byte and signs as the specification says),
and a key exchange without a one-time pre-key, which we still accept and
make, is a protocol error to picomemo and to XEP-0384's schema (pk_id is
required), so other OMEMO 2 clients refuse ours: the host should always pick
a pre-key from a bundle that has one. Our heartbeat wraps what the host
gives; XEP-0384 0.8 has an OMEMO 2 empty message wrap 32 zero bytes, as
picomemo's does.

## PQ-OMEMO2

The third profile, monocles' post-quantum OMEMO (`urn:monocles:omemo-pq:1`,
proto-XEP OMEMO-PQXDH 0.0.15), feature `pq`, on by default. It is not a
`Profile` of the one ratchet: its session is libsignal's protocol version 4,
taken over function by function from monocles' fork of libsignal (0.94.1
synced to 0.108.0), in `src/pq/session.rs` -- PQXDH with ML-KEM-1024 (FIPS
203, tag 0x0A; Round-3 Kyber's 0x08 is refused), the Sparse Post-Quantum
Ratchet through Signal's `spqr` 1.7.0 (version 1 required, libsignal's chain
parameters), libsignal's KDF labels, MAC, version byte, five receiving
chains, 2000 skipped seeds per chain, 25000-message jumps and 40 archived
states, and the record itself as libsignal's `RecordStructure` (the fork
reads ours and writes it back byte for byte), its `origin` field included,
by which a key exchange naming a state we started is refused (§4.4.2 step
4). A session we started and the peer never answered is no longer sent on
after 30 days (`Error::Stale`). On top, the proto-XEP's additions: the
hybrid identity (ML-DSA-87 under the context `monocles:omemo2:pqid:v1`
beside the store's one X25519 identity, which this profile publishes as
OMEMO 0.3 does), the bundle transcript v4 with its KEM binding, the
handshake transcript of `<pq-auth>`, the hybrid fingerprint, and the
payload: KMAC256 of a 32-byte message key into an AES-256-GCM key and IV
under the context binding, with the key commitment checked first. Every
known answer of the proto-XEP is a unit test. The primitives are
tacky-crypto's (feature `pq`: libcrux's ML-KEM and ML-DSA, KMAC256 over
cSHAKE256).

The store gains (field 9 of its record) the ML-DSA identity, the KEM signed
pre-key and the ones rotation retired (kept until the host prunes them),
32 one-time KEM pre-keys, topped up once a quarter is used, and the
tracker of last-resort key exchanges (KEM id, signed pre-key id, base key),
pruned only with its key. A store from before has none until
`refill_kem_prekeys`. The registration id a PreKeySignalMessage carries is
the caller's device id, as monocles sends it.

`spqr` is AGPL-3.0-only: a build with the feature is distributed under the
AGPL; `--no-default-features` builds the crate without the profile, GPL
alone. spqr's build script needs a `protoc` (deps.mk builds protox, a protoc
in Rust, and sets `PROTOC`). ML-DSA-87 and ML-KEM-1024 in libcrux's portable
code want about 256 KiB of stack in a release build (1 MiB in a debug one):
more than Emscripten's default 64 KiB, which a browser build's link raises
(`-sSTACK_SIZE`).

`tests/libsignal-oracle/` holds the profile against the fork
(codeberg.org/monocles/pq-omemo-2 at a01adafb, by git, feature
`mlkem1024`), a crate of its own so the fork never enters this crate's lock
or anything shipped (`make test-omemo-oracle`; its build scripts take
protox through `protoc.sh`): sessions started either way from each other's
bundles (the fork's `process_prekey_bundle` verifying all of ours, ML-DSA
and KEM binding included), with one-time and last-resort KEM keys,
conversations of hundreds of messages across SPQR's epochs, out-of-order
delivery both ways, a replayed last-resort key exchange refused by each
side, `<pq-auth>` transcripts equal byte for byte and each side's
signatures verified by the other, and each side's session records read by
the other.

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
- A message replayed in the current chain is `State`, and so is one the
  previous state has read, whatever the current state says of it. One from a chain the
  ratchet has left is `Crypto`, but for a repeated key exchange, which an
  initiator sends only on its first chain: `State`. libsignal remembers
  five old chains to tell the rest apart; this crate and picomemo do not.
- Skipped message keys live in the session: up to 1000 of them, and at most
  2000 skipped in one go (libsignal's limit): a message further ahead is
  `Gap` (`TACKY_OMEMO_E_GAP`). picomemo hands them to callbacks.
- A pre-key message naming a one-time or signed pre-key the store no longer
  has is `Prekey` (`TACKY_OMEMO_E_PREKEY`), under both profiles. It and `Gap`
  are refused before any check, so either may be forged; a real one means
  the two sides have parted and only a new key exchange joins them again.
  `restart` (`tacky_omemo_session_restart`) makes one from the peer's bundle
  and keeps the state it replaces as the previous one, so a host re-keying
  on such a refusal does not lose a session that still works
  (`restart_pending` says when another restart would). libsignal tells the
  two apart as well (an invalid pre-key id, a message too far into the
  future); picomemo reports both as one error. A panic caught at the C boundary is
  `TACKY_OMEMO_E_INTERNAL`, never mistaken for any of these.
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
- A used one-time pre-key leaves the bundle at once; its secret too, unless
  the host holds spent pre-keys (`hold_spent_prekeys`) while it reads the
  archive's catch-up, as XEP-0384 §6 recommends: two senders that fetched
  the same bundle may have picked the same pre-key. A held one opens one
  key exchange per base key, at most 100 are held, and they are wiped when
  the host stops holding, or one by one (`spent_prekey_ids`,
  `wipe_spent_prekey`) for a host that gives each its own deadline.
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
linked in is the curve. `omemo.c` is compiled twice, the second time as
OMEMO 2 (`tests/picomemo/omemo2.c`), sharing the driver and hacl. The tests
then hold this ratchet against picomemo in both directions, under each
profile:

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
- a session restored from `to_bytes` keeps talking;
- for OMEMO 2 besides (picomemo's MAC order bridged, see above): our
  Ed25519 identity is hacl's point of the secret
  with the bit cleared and maps back to the X25519 key, our signatures are
  hacl's byte for byte and verify both ways, picomemo's seed-made identities
  of either sign bit hold sessions, OMEMO 0.3's signature or identity form is
  refused under OMEMO 2, and one store holds a session of each profile with
  picomemo's two builds at once, the pre-key one used gone for the other.

What picomemo cannot check, it shares or lacks: its symmetric half is
tacky-crypto here, its XEdDSA signer is reached through a transcription of
its private signing function (its verifier only through
`omemoInitiateSession`), and it has no X3DH without a one-time pre-key.
`src/session.rs` holds the X3DH and the first chains against
libsignal-protocol-java's RatchetingSessionTest and libsignal-protocol-c's
chain-key vector (`tests/vectors/libsignal.rs`, where their source and the
one difference, an unclamped key in Alice's half, are written down), and
the variant with a one-time pre-key against values computed apart with
pyca/cryptography. OMEMO 2's X3DH, first chain, message keys, a whole
first `OMEMOKeyExchange` byte for byte and a payload are held against values
computed apart with pyca/cryptography from XEP-0384's text, and Ed25519
verification against RFC 8032's vectors.

`tests/twomemo.rs` is the second oracle, python-twomemo 1.2.0 (Syndace's
OMEMO 2 backend of python-omemo, what slixmpp-omemo and the test bot run):
fixtures written by `tests/fixtures/twomemo/generate.py` and the ignored
`generate` test taking turns, checked in. twomemo's bundle (a seed-made
identity) verifies here and starts a session, its key exchange and payload
open here, and our key exchange opened there (the script checks its payload)
with twomemo's reply on that session opening here, which only a session
built from our key exchange can do. It runs without the `oracle` feature.

Out-of-order delivery is tested only where we receive. picomemo's default
callbacks drop the keys it skips.

`tests/picomemo/` is picomemo at commit
`616b7014ea293a1fd5f785b2535db5bdaa0acfdf` of 2026-08-03, under its own ISC
licence (`tests/picomemo/LICENSE`). It is compiled only with `oracle`, for
the tests; the library has no C in it.

PQ-OMEMO2's fuzz target is `omemo_pq` (fuzz.mk). Coverage is measured the way `deps.mk`'s `coverage-rust` measures each of
the four crates: `-C instrument-coverage`, `llvm-profdata-19` and
`llvm-cov-19`, over every test binary with `--features oracle`. The result
is 100 % of lines in every file of `src/`; regions fall short on `?` returns the tests
do not provoke one by one. One catch: the `#[no_mangle]` functions exist,
uncalled, in every test binary that links the crate, and llvm-cov takes
their counts from the first object it is given. Give it the `ffi` test
binary first.
