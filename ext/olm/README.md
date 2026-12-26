# tackyolm

The Tcl 9 extension over `tacky-olm`: one command per function of its C ABI
(`include/tacky_olm.h`), converting arguments and results and nothing more.
The crate does the cryptography of Matrix's end-to-end encryption over
vodozemac: Olm (`m.olm.v1.curve25519-aes-sha2`), Megolm
(`m.megolm.v1.aes-sha2`), the SAS of interactive verification (`m.sas.v1`),
Ed25519 and, since 1.3.0, server-side key backup's encryption
(`m.megolm_backup.v1.curve25519-aes-sha2`) with its recovery key. Everything else, the JSON and its signatures, device lists,
who gets a room key, the to-device envelopes and their checks, rotation,
trust and what is kept on disk, is `tacky/xmpp/encryption/olm/olm-protocol.tcl` and its module.

    package require tacky::olm 0.1

## Values

- B64 is Matrix's unpadded base64, passed and returned as text: identity
  keys, one-time keys, session ids, signatures, ciphertexts, session keys,
  MACs. The caller never re-encodes what Matrix carries.
- BYTES are Tcl byte arrays, both ways: what is signed (the canonical
  JSON), plaintexts in and out, pickles, SAS info and MAC input. Text goes
  in through `encoding convertto utf-8`; a value with a character above
  U+00FF is Tcl's own error. The SAS's info and input must be UTF-8, or it
  is ENCODING.
- An Olm message type is 0 (pre-key) or 1 (normal).
- A seed is 32 bytes, RFC 8032's Ed25519 private key. A SECRET is 32 bytes
  too, a key backup's Curve25519 private key.
- Handles are `olmaccountN`, `olmsessionN`, `olmgroupN`, `olminboundN`,
  `olmsasN` and `olmkeypairN`, the interpreter's own; each kind's `free`
  frees one, and the interpreter frees the rest when it is deleted.

## Commands

### Accounts

    tacky::olm account new | from_bytes BYTES               -> ACCOUNT
    tacky::olm account to_bytes ACCOUNT                     -> BYTES
    tacky::olm account free ACCOUNT
    tacky::olm account identity ACCOUNT                     -> {curve25519 B64 ed25519 B64}
    tacky::olm account sign ACCOUNT BYTES                   -> B64 (86 characters)
    tacky::olm account generate_one_time_keys ACCOUNT N     (N from 0 to 1000)
    tacky::olm account one_time_keys ACCOUNT                -> {ID B64 ...}, the unpublished
    tacky::olm account max_one_time_keys ACCOUNT            -> 50
    tacky::olm account generate_fallback_key ACCOUNT
    tacky::olm account fallback_key ACCOUNT                 -> {ID B64}, or {} when none is unpublished
    tacky::olm account forget_fallback_key ACCOUNT
    tacky::olm account mark_published ACCOUNT

A one-time key's ID is its key id, unpadded base64 of a counter
(`signed_curve25519:<ID>` in Matrix). Persist the account (`to_bytes`)
after every call that changes it: the key generators,
`forget_fallback_key`, `mark_published` and `session inbound`.

### Olm sessions

    tacky::olm session outbound ACCOUNT THEIR_IDENTITY THEIR_ONE_TIME_KEY -> SESSION
    tacky::olm session inbound ACCOUNT THEIR_IDENTITY BODY  -> {session SESSION plaintext BYTES}
    tacky::olm session id SESSION                           -> B64
    tacky::olm session encrypt SESSION BYTES                -> {type 0|1 body B64}
    tacky::olm session decrypt SESSION TYPE BODY            -> BYTES
    tacky::olm session has_received SESSION                 -> 0|1
    tacky::olm session to_bytes SESSION | from_bytes BYTES | free SESSION

`inbound` spends the one-time key the pre-key message names (a fallback key
stays): the account and the new session go to disk in one transaction.
Until a session has received, everything it encrypts is a pre-key message.
Persist a session after every `encrypt` and `decrypt`.

### Megolm

    tacky::olm group new                                    -> GROUP
    tacky::olm group id GROUP                               -> B64
    tacky::olm group session_key GROUP                      -> B64, for m.room_key
    tacky::olm group encrypt GROUP BYTES                    -> B64
    tacky::olm group index GROUP                            -> the next message's index
    tacky::olm group to_bytes GROUP | from_bytes BYTES | free GROUP

    tacky::olm inbound new SESSION_KEY                      -> INBOUND (from m.room_key)
    tacky::olm inbound import EXPORTED                      -> INBOUND (m.forwarded_room_key)
    tacky::olm inbound id INBOUND                           -> B64
    tacky::olm inbound decrypt INBOUND CIPHERTEXT           -> {plaintext BYTES index N}
    tacky::olm inbound export INBOUND INDEX                 -> B64 (from INDEX on)
    tacky::olm inbound first_index INBOUND                  -> N
    tacky::olm inbound to_bytes INBOUND | from_bytes BYTES | free INBOUND

A message decrypts as often as it is asked: catching a replayed index is the
caller's (Matrix's rule: the same index under another event id is refused).
Persist the outbound session after every `encrypt`.

### Ed25519

    tacky::olm verify ED25519_B64 BYTES SIGNATURE_B64       -> 1, or raises CRYPTO "bad signature"
    tacky::olm keypair new | from_seed SEED                 -> KEYPAIR
    tacky::olm keypair public KEYPAIR                       -> B64
    tacky::olm keypair sign KEYPAIR BYTES                   -> B64 (86 characters)
    tacky::olm keypair free KEYPAIR

Keypairs are the cross-signing keys (master, self-signing, user-signing),
which belong to no device's account. A keypair has no pickle: its seed is
the caller's to keep, and `from_seed` makes the same keypair again.

### Key backup (since 1.3.0)

    tacky::olm backup new                                   -> SECRET (32 fresh bytes)
    tacky::olm backup public SECRET                         -> B64, auth_data.public_key
    tacky::olm backup encrypt PUBLIC BYTES                  -> {"ciphertext":B64,"ephemeral":B64,"mac":B64}
    tacky::olm backup decrypt SECRET EPHEMERAL MAC CIPHERTEXT -> BYTES
    tacky::olm backup recovery_key SECRET                   -> "EsXX XXXX ..." (twelve groups)
    tacky::olm backup recovery_secret TEXT                  -> SECRET, or raises ENCODING "not a recovery key"

`encrypt` makes a backup's `session_data` (libolm's PkEncryption, the
spec's m.megolm_backup.v1.curve25519-aes-sha2) as canonical JSON text, from
the BackupSessionData's bytes; `decrypt` opens its three fields. The scheme's
MAC covers no ciphertext (libolm's, and the spec's, flaw): a session_data is
not authenticated, so the caller checks what it opens (the session id the
exported key imports to against the one it was filed under). The recovery
key is the spec's: base58 of 0x8B 0x01, the key and a parity byte, in
groups of four; `recovery_secret` ignores whitespace and refuses a typo.

### SAS

    tacky::olm sas new                                      -> SAS
    tacky::olm sas public_key SAS                           -> B64
    tacky::olm sas establish SAS THEIR_KEY_B64
    tacky::olm sas bytes SAS INFO                           -> 6 bytes
    tacky::olm sas mac SAS INPUT INFO                       -> B64 (hkdf-hmac-sha256.v2)
    tacky::olm sas verify_mac SAS INPUT INFO MAC_B64        -> 1, or raises CRYPTO "bad MAC"
    tacky::olm sas free SAS

`establish` is once (STATE the second time). Their key not decoding is
ENCODING and leaves the SAS as it was; a key of small order is CRYPTO and
spends it, every later call STATE, `public_key` too: cancel with
`m.key_mismatch`. The first 42 bits of `bytes` are the seven emoji indices,
the first 39 the three decimals; the emoji table is the caller's.

## Errors

A status of the ABI raises with `-errorcode {TACKY tacky::olm STATUS OLM
NAME}`, STATUS the ABI's negative number and NAME its `TACKY_OLM_E_*` name
without the prefix:

| NAME | STATUS | when |
|---|---|---|
| `RANDOM` | -1 | the operating system gave no random bytes (reserved: vodozemac panics, which is INTERNAL) |
| `ENCODING` | -2 | not the key, message or pickle it claims to be; info or input not UTF-8 |
| `CRYPTO` | -3 | a MAC, signature or key agreement did not verify; a pre-key message under another identity than named |
| `STATE` | -4 | a spent one-time key, a message already decrypted or too far ahead, an index before the session's first, a SAS used out of order |
| `NULL` | -5 | a NULL the ABI was handed (never from this binding) |
| `LENGTH` | -6 | a result larger than its buffer however it was asked for (never from a working ABI) |
| `INTERNAL` | -7 | a panic caught at the boundary |
| `OTHER` | its number | a status this binding does not know |

The message is the command's full name and the status's words, or "bad
signature" and "bad MAC". An argument the binding refuses before the ABI
sees it raises `{TACKY tacky::olm 1 ARG}`: a handle this interpreter does not
have (or of another kind), a seed or SECRET of another length, a count of one-time keys
or a Megolm index out of range, a message type other than 0 and 1. A wrong
count of arguments, a word that is no integer and a value that is no byte
array are Tcl's own errors.

## Building and testing

`make olm` builds `_build/ext/olm/tackyolm.so` against tacky-olm's archive
(deps.mk, `TACKY_OLM_A`); `libtacky.a` merges the same source as
`libtackyolm.a` (the Makefile, and its Android, iOS and Windows lanes), and
`embed/extensions.h` calls `Tackyolm_Init` on every backend interpreter. The
browser build has no `tacky::olm`.

`make test-olm` runs `tests/test_olm.tcl` (every command and refusal, an Olm
conversation both ways, a room's session shared, exported and imported, a
SAS, the keypairs with RFC 8032's vector, a key backup and its recovery key, handles across interpreters, and
libolm's vectors from `tests/client/fixtures/matrix` read back through the
commands) and then `tests/test_olm_faults.tcl` under the fault shim
(`tests/c/fault_shim.c`) for the statuses no input makes the ABI give.
