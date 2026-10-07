# tackyomemo

The Tcl 9 extension over `tacky-omemo`: one command per function of
its C ABI (`include/tacky_omemo.h`), converting arguments and results and
nothing more. The ratchet does the cryptography of OMEMO 0.3
(`eu.siacs.conversations.axolotl`); everything else, device lists, bundles in
XML, trust, which session belongs to which device, the stanzas and what is
kept on disk, is `tacky/xmpp/client/modules/omemo.tcl`.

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
is an ensemble over `store`, `session`, `payload`, `fingerprint` and `verify`.

### The device's keys

| command | result |
|---|---|
| `tacky::omemo::ratchet store new` | STORE: a new device, fresh identity, signed pre-key and 100 pre-keys |
| `tacky::omemo::ratchet store from_bytes BYTES` | STORE from what `to_bytes` gave |
| `tacky::omemo::ratchet store to_bytes STORE` | BYTES to keep (the secret keys are in them) |
| `tacky::omemo::ratchet store free STORE` | empty |
| `tacky::omemo::ratchet store identity STORE` | KEY, the identity public key |
| `tacky::omemo::ratchet store bundle STORE` | `{identity KEY signed_prekey {id N key KEY signature SIG} prekeys {{id N key KEY} ...}}`, the pre-keys at most 100 |
| `tacky::omemo::ratchet store refill_prekeys STORE` | how many pre-keys were made to bring them back to 100; republish the bundle when it is not 0 |
| `tacky::omemo::ratchet store rotate_signed_prekey STORE` | empty; the old signed pre-key is kept for one more rotation |
| `tacky::omemo::ratchet store forget_previous_signed_prekey STORE` | 1 when there was a previous signed pre-key to forget, else 0: call it once messages made against the bundle before the last rotation have had time to arrive, so the old key's secret lives for that window rather than until the next rotation |
| `tacky::omemo::ratchet store sign STORE BYTES` | SIG: XEdDSA over BYTES with the identity key, as the signed pre-key is signed (XEP-0384's Sig(IK, data)). ENCODING for 33 bytes beginning 0x05, a key as the wire encodes it, which would read as a signed pre-key of ours |
| `tacky::omemo::ratchet fingerprint KEY` | 64 lowercase hex digits, as clients show it |
| `tacky::omemo::ratchet verify KEY BYTES SIG` | 1 when SIG is a signature over BYTES by the identity KEY, else 0. ENCODING (raised) when KEY is not a point |

`fingerprint` takes a key rather than a store because the ABI's does, and
because the keys whose fingerprints a client shows are mostly other
devices': `fingerprint [tacky::omemo::ratchet store identity $store]` is our own,
`fingerprint [tacky::omemo::ratchet session remote_identity $session]` a peer's.

### Sessions

| command | result |
|---|---|
| `tacky::omemo::ratchet session initiate STORE -identity KEY -signed_prekey {id N key KEY signature SIG} ?-prekey {id N key KEY}?` | SESSION, started from a peer's bundle as the initiator. `-signed_prekey` is the dict `store bundle` gives under `signed_prekey`, `-prekey` one element of its `prekeys` (the caller picks one at random; without it a bundle with no pre-keys still starts a session). CRYPTO when the signature does not verify under the identity |
| `tacky::omemo::ratchet session accept STORE BYTES` | `{session SESSION key_material BYTES used_prekey N}`: a session started as the responder from a pre-key message (`prekey='true'`) of a device we have no session with. N is the one-time pre-key it consumed, 0 for none. Persist the store, `refill_prekeys` and republish |
| `tacky::omemo::ratchet session encrypt_key SESSION STORE MATERIAL` | `{bytes BYTES prekey 0\|1}`: the `<key>` element's bytes, and whether it carries `prekey='true'`. MATERIAL is `payload seal`'s `key_material`, or empty for a heartbeat |
| `tacky::omemo::ratchet session decrypt_key SESSION STORE BYTES PREKEY` | `{key_material BYTES used_prekey N}`: a `<key>` unwrapped; PREKEY is the element's `prekey` attribute as a boolean. Our heartbeats unwrap to empty material (other clients' carry some: a heartbeat is a message without `<payload>`). A pre-key message with a new base key restarts the session in place, and may consume a pre-key like `accept` (N then not 0); the state it replaces is kept and tried on a message the new one refuses. A pre-key message accepted before and no longer the session's is STATE; one that would restart it under another identity key is IDENTITY, nothing changed |
| `tacky::omemo::ratchet session wants_heartbeat SESSION` | 1 when 53 messages have been unwrapped since we last wrapped one for this session: send a heartbeat. Else 0 |
| `tacky::omemo::ratchet session remote_identity SESSION` | KEY, the peer's identity |
| `tacky::omemo::ratchet session prekey_identity BYTES` | KEY, the identity a pre-key message claims, unverified: what to record when `decrypt_key` raised IDENTITY. ENCODING when BYTES is not a pre-key message |
| `tacky::omemo::ratchet session to_bytes SESSION` | BYTES to keep |
| `tacky::omemo::ratchet session from_bytes BYTES` | SESSION from what `to_bytes` gave |
| `tacky::omemo::ratchet session free SESSION` | empty |

What to persist when (the ABI's rule): the store after `accept`,
`refill_prekeys`, `rotate_signed_prekey`, `forget_previous_signed_prekey`
and a `decrypt_key` of a pre-key message; the session after every
`encrypt_key` and `decrypt_key`. After `accept` or a `decrypt_key` of a
pre-key message, write the store and the session in one transaction: the
store alone leaves the peer's repeated pre-key messages refused (STATE),
the session alone leaves the one-time pre-key usable again. A command
that raises has changed nothing: a refused message leaves session and store
as they were.

### Payloads

| command | result |
|---|---|
| `tacky::omemo::ratchet payload seal PLAINTEXT` | `{iv IV ciphertext BYTES key_material MATERIAL}`: AES-128-GCM under a fresh key, IV 12 bytes, MATERIAL 32 bytes (key and tag) to wrap for every device with `encrypt_key` |
| `tacky::omemo::ratchet payload open MATERIAL IV CIPHERTEXT` | PLAINTEXT bytes. MATERIAL 32 bytes, or 16 with the tag at the ciphertext's end (clients before 2018); IV 12 or 16 bytes |

## Errors

A refusal from the ratchet is a Tcl error with `-errorcode {TACKY tacky::omemo
CODE NAME}`, CODE the ABI's status and NAME its `TACKY_OMEMO_E_*` without
the prefix; scripts match on NAME (`lindex $::errorCode 3`):

| NAME | CODE | when |
|---|---|---|
| `RANDOM` | -1 | the operating system gave no random bytes |
| `ENCODING` | -2 | bytes that are not the message, record or key they claim to be. The glue raises it too for a KEY that is not 32 bytes, a SIG not 64, an id out of range, and an `-signed_prekey` or `-prekey` dict missing a field |
| `CRYPTO` | -3 | a MAC, tag or signature that does not verify: forged, corrupted, or a session the peer no longer has |
| `STATE` | -4 | the ratchet cannot take this step: a pre-key the store no longer has, a message unwrapped before, a counter too far ahead; also a panic caught in the crate. The session may need starting over |
| `NULL` | -5 | a NULL where the ABI wanted a pointer; the glue never passes one, so only a fault reaches it |
| `LENGTH` | -6 | a result that did not fit; the glue sizes every buffer, so likewise |
| `IDENTITY` | -7 | a pre-key message that verified but would restart a session under another identity key: nothing changed; `session prekey_identity` gives the key it claims, and only `session accept` starts a session with it, once the caller trusts it |
| `OTHER` | the code | a status the glue does not know |
| `BAD_HANDLE` | -1 | a STORE or SESSION this interpreter does not have (freed, or the other kind) |

Wrong arguments otherwise (their number, an unknown option, a value that is
not an integer, a boolean or bytes) are Tcl's own errors.

## Building and testing

`make omemo` builds `_build/ext/omemo/tackyomemo.so` from
`omemo.c` and the crate's `libtacky_omemo.a`; `make test-omemo`
runs `tests/test_omemo.tcl` and the fault half
`tests/test_omemo_faults.tcl` under `tests/c/fault_shim.c`. In
the build image (`docker/run.sh`), like everything else.
