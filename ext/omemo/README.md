# tackyomemo

The Tcl 9 extension over `tacky-omemo`: one command per function of
its C ABI (`include/tacky_omemo.h`), converting arguments and results and
nothing more. The ratchet does the cryptography of OMEMO 0.3
(`eu.siacs.conversations.axolotl`) and OMEMO 2 (`urn:xmpp:omemo:2`,
XEP-0384 0.8 and later); everything else, device lists, bundles in
XML, trust, which session belongs to which device, the stanzas and what is
kept on disk, is `tacky/xmpp/encryption/omemo/omemo.tcl`.

    package require tacky::omemo 0.2

The package was `tackyomemo`, its commands `tacky::ratchet ...` and its
errorcodes `{ATCL tackyomemo ...}` until 2026-10-07; the version, the
commands' shapes and the codes are unchanged.

0.2 because the commands of 0.1, the binding over libomemo-c and
`native/tacky-omemo`'s account layer, are gone: nothing of them carries over.

## Values

- Bytes cross as Tcl byte arrays, both ways. Text to seal is converted first
  (`encoding convertto utf-8`), and what `payload open` gives back is bytes
  too.
- KEY is a raw public key of 32 bytes, without the 0x05 the bundle's XML
  carries; SIG is a signature of 64 bytes; ids are integers from 1 to
  2^32-1.
- PROFILE is `legacy` (OMEMO 0.3) or `v2` (OMEMO 2). Every command that
  takes `?-profile PROFILE?` is OMEMO 0.3's without it, as before OMEMO 2
  came. Another word is Tcl's own error.
- One store serves both profiles: one identity secret, whose public key
  each profile encodes its own way (OMEMO 0.3: the X25519 key; OMEMO 2: its
  Ed25519 form, sign bit 0, the `<ik>` of its bundle), and the same signed
  pre-key and one-time pre-keys under the same ids in both bundles, the
  signed pre-key signed once per profile. A pre-key a key exchange of either
  profile consumed is gone from both bundles: republish both after
  `refill_prekeys`. A store kept before OMEMO 2 reads as it was and gains
  OMEMO 2's signature on `from_bytes`; persist it again.
- A session is of one profile, the one it was started under, and its bytes
  say which; `session profile` tells. Every other session command follows
  the session's profile.
- STORE and SESSION are handles, opaque strings (`ratchetstore1`,
  `ratchetsession1`) good as command words and dict keys, valid in the
  interpreter that made them until `free`. An interpreter deleted frees
  what is left. A store handle is not a session handle, and the other way
  round.
- Every result is returned whole: the glue asks the ABI for the size and
  calls again, which the ABI allows without advancing anything. A ratchet
  step (`accept`, `encrypt_key`, `decrypt_key`) is asked into a buffer its
  result fits first, so it runs once; the pair is its fallback.

## Commands

Everything lives in `::tacky::omemo::ratchet`; `store`, `session` and `payload` are
ensembles over `::tacky::omemo::ratchet::store::*` and so on, and `::tacky::omemo::ratchet`
is an ensemble over `store`, `session`, `payload`, `fingerprint`, `verify` and
`identity_convert`.

### The device's keys

| command | result |
|---|---|
| `tacky::omemo::ratchet store new` | STORE: a new device, fresh identity, signed pre-key and 100 pre-keys |
| `tacky::omemo::ratchet store from_bytes BYTES` | STORE from what `to_bytes` gave |
| `tacky::omemo::ratchet store to_bytes STORE` | BYTES to keep (the secret keys are in them) |
| `tacky::omemo::ratchet store free STORE` | empty |
| `tacky::omemo::ratchet store identity STORE ?-profile PROFILE?` | KEY, the identity public key in that profile's encoding (`v2`: the Ed25519 key, sign bit 0) |
| `tacky::omemo::ratchet store bundle STORE ?-profile PROFILE?` | `{identity KEY signed_prekey {id N key KEY signature SIG} prekeys {{id N key KEY} ...}}`, the pre-keys at most 100; under `v2` the identity's Ed25519 form and the signature Ed25519 over the raw key (no 0x05), the keys and ids the same as `legacy`'s |
| `tacky::omemo::ratchet store refill_prekeys STORE` | how many pre-keys were made to bring them back to 100; republish the bundle when it is not 0 |
| `tacky::omemo::ratchet store rotate_signed_prekey STORE` | empty; the old signed pre-key is kept for one more rotation |
| `tacky::omemo::ratchet store hold_spent_prekeys STORE BOOL` | `{held N changed 0\|1}`: 1 holds the one-time pre-keys key exchanges use from now on, out of the bundle but their secrets kept for another sender's key exchange against the same bundle, one per base key (a repeat is STATE), at most 100; 0 stops and wipes them. For the archive's catch-up (XEP-0384 §6); `changed` 1 means persist the store. Since 1.3.0-beta6 |
| `tacky::omemo::ratchet store spent_prekeys STORE` | the ids of the spent pre-keys held, oldest first, for a host that gives each its own deadline. Since 1.3.0 |
| `tacky::omemo::ratchet store wipe_spent_prekey STORE ID` | `1\|0`: wipes the held pre-key ID (its hold over), the others held as they are; 1 means persist the store. Since 1.3.0 |
| `tacky::omemo::ratchet store forget_previous_signed_prekey STORE` | 1 when there was a previous signed pre-key to forget, else 0: call it once messages made against the bundle before the last rotation have had time to arrive, so the old key's secret lives for that window rather than until the next rotation |
| `tacky::omemo::ratchet store sign STORE BYTES ?-profile PROFILE?` | SIG: over BYTES with the identity key, as that profile signs its signed pre-key (XEP-0384's Sig(IK, data); `legacy`: libsignal's XEdDSA, `v2`: Ed25519 under the Ed25519 form). ENCODING for 32 bytes, or 33 beginning 0x05, under either profile: a key as one profile or the other encodes it, which would read as a signed pre-key of ours (a signature of either profile verifies as the other's) |
| `tacky::omemo::ratchet fingerprint KEY ?-profile PROFILE?` | 64 lowercase hex digits, as clients show it: the key's bytes in hex under either profile (`v2`: the Ed25519 key's) |
| `tacky::omemo::ratchet verify KEY BYTES SIG ?-profile PROFILE?` | 1 when SIG is a signature over BYTES by the identity KEY (in that profile's encoding), else 0. ENCODING (raised) when KEY is not a point |
| `tacky::omemo::ratchet identity_convert KEY -from PROFILE -to PROFILE` | KEY in the other profile's encoding: `legacy` to `v2` the Ed25519 point with sign bit 0, `v2` to `legacy` the X25519 key (the sign bit dropped). A peer's `v2` key may have sign bit 1 (one made from an Ed25519 seed), so compare a device's two keys in the `legacy` form: they are one identity when `identity_convert $v2 -from v2 -to legacy` is its legacy key. ENCODING when KEY is no point of large order |

`fingerprint` takes a key rather than a store because the ABI's does, and
because the keys whose fingerprints a client shows are mostly other
devices': `fingerprint [tacky::omemo::ratchet store identity $store]` is our own,
`fingerprint [tacky::omemo::ratchet session remote_identity $session]` a peer's.

### Sessions

| command | result |
|---|---|
| `tacky::omemo::ratchet session initiate STORE -identity KEY -signed_prekey {id N key KEY signature SIG} ?-prekey {id N key KEY}? ?-profile PROFILE?` | SESSION of that profile, started from a peer's bundle as the initiator; the identity and signature in the profile's forms (`v2`: the bundle's `<ik>` and its Ed25519 signature). `-signed_prekey` is the dict `store bundle` gives under `signed_prekey`, `-prekey` one element of its `prekeys` (the caller picks one at random; without it a bundle with no pre-keys still starts a session). CRYPTO when the signature does not verify under the identity |
| `tacky::omemo::ratchet session restart SESSION STORE -identity KEY -signed_prekey {id N key KEY signature SIG} ?-prekey {id N key KEY}?` | empty: SESSION started over in place from the peer's bundle, as `initiate` would under the session's profile, the state it replaces kept as the previous one, so a message the peer still sends under it opens until the peer has taken the new key exchange (which the session's next `encrypt_key` carries). For re-keying on a refusal anyone can forge (GAP, PREKEY) without losing a session that works. IDENTITY, nothing changed, when the bundle's identity is not the session's; CRYPTO as for `initiate`. Persist the session |
| `tacky::omemo::ratchet session accept STORE BYTES ?-profile PROFILE?` | `{session SESSION key_material BYTES used_prekey N}`: a session started as the responder from a pre-key message (`prekey='true'`; `v2`: an OMEMOKeyExchange, `kex='true'`) of a device we have no session with. N is the one-time pre-key it consumed, 0 for none. Persist the store, `refill_prekeys` and republish |
| `tacky::omemo::ratchet session encrypt_key SESSION STORE MATERIAL` | `{bytes BYTES prekey 0\|1}`: the `<key>` element's bytes, and whether it carries `prekey='true'` (`v2`: `kex='true'`). MATERIAL is `payload seal`'s `key_material`, or for a heartbeat empty (`legacy`) or 32 zero bytes (`v2`, XEP-0384 0.8's empty message) |
| `tacky::omemo::ratchet session decrypt_key SESSION STORE BYTES PREKEY` | `{key_material BYTES used_prekey N}`: a `<key>` unwrapped; PREKEY is the element's `prekey` attribute as a boolean. Our heartbeats unwrap to empty material (other clients' carry some: a heartbeat is a message without `<payload>`). A pre-key message with a new base key restarts the session in place, and may consume a pre-key like `accept` (N then not 0); the state it replaces is kept and tried on a message the new one refuses. A message unwrapped before, or a pre-key message accepted before and no longer the session's, is STATE; one that would restart it under another identity key is IDENTITY, nothing changed; a message too far ahead is GAP, a pre-key message naming a pre-key the store no longer has PREKEY |
| `tacky::omemo::ratchet session lookahead SESSION BYTES PREKEY` | `{derive N fits 0\|1 step 0\|1 fresh 0\|1}`: what `decrypt_key` of BYTES would cost, nothing derived, checked or changed (the header alone is read, so a forged one reads as whatever it claims). `derive` the message keys it would derive ahead of the message and keep for the messages before it; `fits` whether the keys kept after it all fit the session's limit (else the oldest go, the keys of the messages still to come in order); `step` a ratchet step; `fresh` a key exchange with a new base key, which accepts the session anew and lets the state before the previous one go. For reading an archive newest first: unwrap now, out of order, or wait for the message's turn. GAP as `decrypt_key` would raise, STATE for a replayed key exchange, ENCODING for what is no message |
| `tacky::omemo::ratchet session prekey_lookahead BYTES ?-profile PROFILE?` | The same for a key exchange there is no session to judge on (it would be `accept`ed): `fresh` 1, `derive` the message's counter. ENCODING when BYTES is no such pre-key message |
| `tacky::omemo::ratchet session wants_heartbeat SESSION` | 1 when 53 messages have been unwrapped since we last wrapped one for this session: send a heartbeat. Else 0 |
| `tacky::omemo::ratchet session restart_pending SESSION` | 1 when the session was started over (`restart`) and the peer has not answered the new key exchange yet, the state before still kept as the previous one; else 0. Another `restart` now would let that state go while the peer may still send under it: send the session's next message (`encrypt_key`, which carries the exchange again) instead |
| `tacky::omemo::ratchet session remote_identity SESSION` | KEY, the peer's identity, in the session's profile's encoding (`v2`: the Ed25519 key as the peer published it) |
| `tacky::omemo::ratchet session prekey_identity BYTES ?-profile PROFILE?` | KEY, the identity a pre-key message of that profile claims, unverified, in its encoding: what to record when `decrypt_key` raised IDENTITY. ENCODING when BYTES is not such a pre-key message |
| `tacky::omemo::ratchet session profile SESSION` | `legacy` or `v2` |
| `tacky::omemo::ratchet session to_bytes SESSION` | BYTES to keep |
| `tacky::omemo::ratchet session from_bytes BYTES` | SESSION from what `to_bytes` gave, of the profile the bytes name (a record from before OMEMO 2 is `legacy`) |
| `tacky::omemo::ratchet session free SESSION` | empty |

What to persist when (the ABI's rule): the store after `accept`,
`refill_prekeys`, `rotate_signed_prekey`, `forget_previous_signed_prekey`,
a `hold_spent_prekeys` that says `changed 1`, and a `decrypt_key` of a pre-key message; the session after every
`encrypt_key` and `decrypt_key`. After `accept` or a `decrypt_key` of a
pre-key message, write the store and the session in one transaction: the
store alone leaves the peer's repeated pre-key messages refused (PREKEY),
the session alone leaves the one-time pre-key usable again. A command
that raises has changed nothing: a refused message leaves session and store
as they were.

### Payloads

| command | result |
|---|---|
| `tacky::omemo::ratchet payload seal PLAINTEXT` | `{iv IV ciphertext BYTES key_material MATERIAL}`: AES-128-GCM under a fresh key, IV 12 bytes, MATERIAL 32 bytes (key and tag) to wrap for every device with `encrypt_key` |
| `tacky::omemo::ratchet payload seal PLAINTEXT -profile v2` | `{ciphertext BYTES key_material MATERIAL}`: OMEMO 2's payload (the SCE envelope): a fresh 32-byte key through HKDF-SHA-256 (info "OMEMO Payload") into an AES-256 key, an HMAC key and the IV, AES-256-CBC with PKCS #7, the HMAC-SHA-256 over the ciphertext cut to 16 bytes; MATERIAL 48 bytes (key and MAC). No IV: OMEMO 2 has no `<iv>` |
| `tacky::omemo::ratchet payload open MATERIAL IV CIPHERTEXT ?-profile PROFILE?` | PLAINTEXT bytes. `legacy`: MATERIAL 32 bytes, or 16 with the tag at the ciphertext's end (clients before 2018); IV 12 or 16 bytes. `v2`: MATERIAL 48 bytes, IV `{}` (anything else is ENCODING), the MAC checked first (CRYPTO) |

## Errors

A refusal from the ratchet is a Tcl error with `-errorcode {TACKY tacky::omemo
CODE NAME}`, CODE the ABI's status and NAME its `TACKY_OMEMO_E_*` without
the prefix; scripts match on NAME (`lindex $::errorCode 3`):

| NAME | CODE | when |
|---|---|---|
| `RANDOM` | -1 | the operating system gave no random bytes |
| `ENCODING` | -2 | bytes that are not the message, record or key they claim to be. The glue raises it too for a KEY that is not 32 bytes, a SIG not 64, an id out of range, and an `-signed_prekey` or `-prekey` dict missing a field |
| `CRYPTO` | -3 | a MAC, tag or signature that does not verify: forged, corrupted, or a session the peer no longer has |
| `STATE` | -4 | the ratchet has moved past this message: one unwrapped before, a pre-key message whose exchange was accepted before and is no longer the session's, a counter at its end. A duplicate; the session is fine |
| `NULL` | -5 | a NULL where the ABI wanted a pointer; the glue never passes one, so only a fault reaches it |
| `LENGTH` | -6 | a result that did not fit; the glue sizes every buffer, so likewise |
| `IDENTITY` | -7 | a pre-key message that verified but would restart a session under another identity key: nothing changed; `session prekey_identity` gives the key it claims, and only `session accept` starts a session with it, once the caller trusts it |
| `GAP` | -8 | a message more than 2000 keys ahead of its chain, refused before its MAC (anyone can forge one). Real, the peer's chain ran away from ours: `session restart` mends it. Nothing changed |
| `PREKEY` | -9 | a pre-key message naming a one-time or signed pre-key the store no longer has, refused before any check (anyone can forge one), under both profiles. Real, the peer holds a session we cannot have: `session restart` (or a fresh `initiate` where there is no session) mends it. Nothing changed |
| `INTERNAL` | -10 | a panic caught in the crate: the ratchet's own fault, not the input's. Nothing changed |
| `OTHER` | the code | a status the glue does not know |
| `BAD_HANDLE` | -1 | a STORE or SESSION this interpreter does not have (freed, or the other kind) |

Wrong arguments otherwise (their number, an unknown option, a value that is
not an integer, a boolean or bytes) are Tcl's own errors.

## Building and testing

`make omemo` builds `_build/ext/omemo/tackyomemo.so` from
`omemo.c` and the crate's `libtacky_omemo.a`; `make test-omemo`
runs `tests/test_omemo.tcl` (both profiles, a whole OMEMO 2 exchange
among them, and a store kept before OMEMO 2 from the crate's fixtures) and
the fault half `tests/test_omemo_faults.tcl` under `tests/c/fault_shim.c`. In
the build image (`docker/run.sh`), like everything else.
