# tacky-omemo

OMEMO for XMPP, **both deployed generations**:

| Profile | Namespace | Notes |
|---|---|---|
| `AO_PROFILE_LEGACY` | `eu.siacs.conversations.axolotl` | OMEMO 0.3 — Conversations, Gajim |
| `AO_PROFILE_V2` | `urn:xmpp:omemo:2` | OMEMO 2 |

A client implementing only one is invisible to half the network, so every call
takes the profile explicitly.

## Status

**Complete, and in use from Tcl.** Five suites, clean under ASan and UBSan over
repeated runs (the tests draw random keys, so one pass proves little).

| Layer | What |
|---|---|
| wire | device lists, bundles, `<encrypted/>` — parse and serialise, both profiles |
| crypto provider | LibreSSL behind libomemo-c (`src/crypto.c`: the EVP and `HMAC_CTX` surface LibreSSL and OpenSSL 1.1+ share, not OpenSSL 3's `EVP_MAC`); verified against RFC 4231 and NIST SP 800-38A vectors |
| store | identity / pre-key / signed-pre-key / session / peer identity / trust, journaled as records |
| session | X3DH + double ratchet via libomemo-c (libsignal-protocol-c) |
| payload | AES-GCM (legacy), HKDF + AES-CBC + HMAC (:2), per-profile key and IV handling |
| account | trust (BTBV), device lists and bundles, one-call encrypt/decrypt, key schedule, healing |
| media | XEP-0454 file encryption and a random source, so the host links one libcrypto |

The ratchet is libomemo-c, so the `PreKeySignalMessage`/`SignalMessage` framing
is the same one Conversations and Gajim speak. That is what makes messages
readable by other clients, and it is why this wraps a library rather than
implementing a ratchet. The two profiles are two ratchets: legacy is
libomemo-c's protocol version 3, OMEMO 2 its version 4 (the OMEMO KDF info
strings, the `OMEMOKeyExchange`/`OMEMOAuthenticatedMessage` framing, XEdDSA
over the 32-byte key encodings, the Ed25519 identity key on the wire). A
device that speaks both has a session under each, sharing its one identity
key, pin and trust. (Before 2026-09-30 both profiles built version 3.)

**Downgrade protection.** A device proven to speak :2 -- a :2 bundle whose
signature verified, a :2 message that decrypted; sticky, in its trust row --
is never encrypted to under legacy (`ao_account_encrypt`, `downgraded`), so a
server that withholds its :2 keys gets a send that fails closed, not a
legacy one. A device list alone proves nothing: the server writes it.

**Persistence** is storage-independent: the library never opens a file. Every
mutation journals a keyed record (`identity`, `prekey/<id>`, `spk/<id>`,
`session/<legacy|v2>/<jid>/<dev>`, `peer/<jid>/<dev>`, `trust/<jid>/<dev>`); the
host commits the pending records with the message and then clears them.
Restore is order-independent and silent, except once for a store written
before sessions were per profile: its `session/<jid>/<dev>` rows are moved to
`session/legacy/...` (they were all version-3 ratchets) and the move is
journaled for the host to commit.

**Trust** is Blind Trust Before Verification. A device's key is pinned when its
bundle is first fetched -- before any session -- so the fingerprint can be shown
and decided on immediately. A changed key flips the device to `compromised`,
which sticks until `ao_account_accept_identity()`.

**The session with oneself.** The sending device is an ordinary recipient:
every `<encrypted/>` it builds carries a ratchet-wrapped `<key rid='<its own
device id>'/>`, made by a session started from the bundle this device
publishes -- the same bytes PEP holds -- exactly as another client would start
one from that bundle; nothing on the wire is particular to this library. It
buys two things: a device reads its own sent messages back from the archive
(`ao_account_decrypt` opens a message whose sender is this account and device,
reporting it trusted under its own fingerprint; a second time it is
`AO_E_DUPLICATE`, as for any sender), and an account with a single device
encrypts the chat with itself (`ao_account_encrypt` naming no peer succeeds
with that one key; `AO_E_NO_RECIPIENTS` means a named peer has no usable
device). libsignal keeps one session record per address, and one device
holding both ends of one session in one record would clobber itself, so the
sending side is the normal address `(jid, device)` and the receiving side --
the "Bob" that decrypts our own key exchange with our own signed pre-key and
one-time pre-key, then ratchets on as a second device would -- lives at
`(jid + "/self", device)`; a bare JID cannot contain `/`, so the two never
meet. That session is never healed: a self message this device cannot open,
including one from another identity under the same id, is `AO_E_NOT_FOR_US`.
Until the receiving side answers -- it never does -- every self key stays a
key exchange, as with any peer that has not replied; the receiving side
recognises the base key and does not consume a second pre-key. The receiving
side is built the moment the sending side is: it reads a throwaway key
exchange at once, so the one-time pre-key the exchange names is consumed,
refilled and out of the published bundle right away
(`ao_encrypt_result.bundle_changed`). Before 2026-10-02 that key stayed
published until the device first read an own message back, and a peer that
spent it first left every own message unreadable to the device for good; a
store written in that state is repaired on restore and on the first send (the
exchange read now if its pre-key is still there, the session replaced if it
is gone). `src/account.c` (`self_session`, `self_consume`, `self_name`) holds
it. XEP-0384 0.9 says a
client "MUST only consider the devices on the devices node of each recipient
(i.e. including their own devices node, but excluding itself)"; this library
departs from that MUST on purpose, by the user's ruling (2026-09-25), so that
an account with one device can encrypt its notes -- only the recipient choice
differs, no wire format is private.

**The Tcl binding** is `tackyomemo`, in `tcl/` here (since 2026-09-29; it
was in the Tcl extension bundle before): `tcl/tackyomemo.c`, one command per
library call and no policy, and its suite `tcl/tests/test_tackyomemo.tcl`.
The XMPP glue over it is libtacky's `lib/taco/modules/omemo.tcl`. Build
and test it from libtacky with `make tackyomemo` and `make
test-tackyomemo` (in the build containers). The browser worker compiles the
same eight `.c` files, libomemo-c and `tcl/tackyomemo.c` under `emcc`
(anotherim-web's `worker/Makefile`).

### Not done

- MUC (per-occupant fan-out) is untested against a real room.
- Interop with another implementation is exercised only for the legacy
  profile: the test rig's slixmpp-omemo echo bot
  (`tests/servers/omemo-bot/`, oldmemo only) under
  `make test-tacky-prosody` or `make test-integration`. No run against Conversations or
  Gajim. OMEMO 2 is libomemo-c's own version 4, as Dino and QXmpp use it,
  but nothing other than this library has spoken `urn:xmpp:omemo:2` back to
  us yet.
- JET (XEP-0396) under :2 carries the file's IV wrapped after the key, since
  the :2 element has no `<iv/>`: this library's convention, spoken by no
  other client.

## XML is the host's

The library takes and returns `ao_device_list`, `ao_bundle` and `ao_encrypted`;
it never parses or serialises an element. The host already has an XML layer --
the whole reason it is an XMPP client -- and making this library carry a second
one meant a second parser in the process and a base64 round trip through text
for bytes that were bytes on both sides. So: C owns everything that is OMEMO,
the host owns everything that is XMPP.

The elements the structs stand for are below, since the host has to build them.

## The profiles are not just a namespace swap

The two profiles disagree about more than a namespace, which is why the structs
carry a `profile` and the host branches on it:

| | legacy | :2 |
|---|---|---|
| device list root | `<list/>` | `<devices/>` |
| bundle fields | `signedPreKeyPublic`, `identityKey`, `preKeyPublic` | `spk`, `ik`, `pk` |
| key grouping | `<key/>` under `<header/>` | `<keys jid='…'>` groups |
| new session flag | `prekey='true'` | `kex='true'` |
| IV | `<iv/>` on the wire | none — inside the SCE envelope |
| bundle PEP node | one per device | one shared node |

## Build

```sh
cmake -B build -G Ninja && ninja -C build && ctest --test-dir build
```

`find_package(OpenSSL)` is how CMake finds the crypto library; the tree's
`build.mk` points it at its own LibreSSL 4.3.2 prefix through
`OPENSSL_ROOT_DIR` (`LIBRESSL_CMAKE_FLAGS`) and passes the ratchet archive as
`-DLIBOMEMO_C_ARCHIVE`. From the repository root that is `make -f build.mk
omemo` and `make -f build.mk test-omemo`. For the sanitizer build: `cmake -B
build-asan -G Ninja -DCMAKE_C_FLAGS="-fsanitize=address,undefined"`, then run
each `build-asan/test_*` in a loop of twenty with
`UBSAN_OPTIONS=halt_on_error=1`.

The ratchet backend is built separately:

```sh
cd third_party/libomemo-c
cmake -B build -G Ninja -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DCMAKE_C_FLAGS="-I$(cd ../protobuf-c-runtime && pwd)"
ninja -C build       # -> build/src/libomemo-c.a
```

`third_party/protobuf-c-runtime/` holds just the protobuf-c runtime (two files)
so no system protobuf-c is needed; libomemo-c ships pre-generated `.pb-c.c`.

## Safety notes

- Device ids are range-checked: `0 < id <= 2^31-1`, on the way in and out.
- A key entry with no data is refused rather than handed to the ratchet as a
  zero-length buffer.
- `AO_FIELD_MAX` bounds what the library will allocate on an untrusted length.
- Bounding the *document* -- entity expansion, nesting depth, element size --
  is the host's, along with the parser.

## License

GPL-3.0, following libomemo-c (stated in `include/tacky_omemo.h`; the
repository carries no LICENSE file of its own).
