# urn:tacky:signal-e2e:0 — Signal chats relayed by a gateway, end to end on the device

Status: **Design, with the protocol layer implemented** (since 1.2.0).
Code: `tacky/xmpp/signal.tcl` (`tacky::xmpp::signal`: the session, Signal's
Content and padding, the XML of this document, safety numbers; tested
against a fake courier, `tests/client/test_signal_protocol.tcl`),
`tacky/xmpp/modules/signal.tcl` (the device module: its methods are
reserved and answer "not implemented"), `tacky::omemo::ratchet` (X3DH and
the Double Ratchet). No gateway speaks it yet; libtacky names none.

Why: the user asked, 2026-11-02, "Add Signal E2E". Read as the other two
networks' layers are: as [matrix-e2e-0.md](matrix-e2e-0.md) does for
Matrix and [mtproto-e2e-0.md](mtproto-e2e-0.md) for Telegram's secret
chats, the XMPP device runs the network's own end-to-end protocol and the
gateway is a key-less courier. Signal has nothing but end-to-end chats, so
here every chat is one.

## The split of roles

A Signal account has one primary device (the phone, device id 1) and up to
five linked devices (2 and up). Each XMPP device of the account that links
becomes one Signal linked device of its own, with its own device id,
registration id, pre-keys and sessions, as Signal Desktop is one.

- **The device** holds the account's identity key pairs (ACI and PNI, given
  by the phone when it links us), the profile key, its own signed and
  one-time pre-keys, every session, the peers' identity keys and their
  trust, and every row. It runs the Signal Protocol: X3DH and the Double
  Ratchet, the sealed-sender seal, the Content protobuf.
- **The gateway** `G` holds, per linked device, the Signal service's
  credentials (the device's password, chosen by `G` at registration; it
  reads no message) and its open connection to Signal's service. It
  uploads what the device signed, fetches bundles, posts the device's
  ciphertext, delivers what the service queues for the device and
  acknowledges it to the service only after the device's `result`. It
  never holds a private key or a plaintext.

`G` sees what Signal's service sees, and a little more: when the device
sends, to whom (Signal's service sees the recipient but, under sealed
sender, not the sender), how large (to the 160-byte padding), and the
plaintext's absence. The XMPP server sees iqs between the device and `G`.

## Transport: iq, never message

As mtproto-e2e: every stanza is an `<iq type='set'|'get'>` between the
device's full JID and `G` (or a Signal user's JID at `G`). Nothing enters
the account's archive (XEP-0313 archives messages), nothing is carbon-
copied (each XMPP device is its own Signal device, and Signal's service
already sends each its own copy), nothing is stored offline or pushed by
the XMPP server. `G` keeps the service's queue for a device that is away
(Signal's service keeps it 30 days) and wakes the device by XEP-0357 push
with no content, as the nudge of mtproto-e2e does.

## Addresses

- `G`, the gateway's service JID; disco#info identity `gateway/signal` and
  the feature `urn:tacky:signal-e2e:0`.
- A Signal user is `<ACI>@G`, the ACI service id's UUID in lower case
  (`5b8fc1a2-…@G`); a user known only by phone number identity is
  `PNI:<uuid>@G` (XEP-0106-escaped colon). A phone number is never a JID:
  `G` answers Signal's contact discovery for the device (below).
- A 1:1 chat is the chat with `<ACI>@G`. Groups (Signal's groups v2, Sender
  Keys) are a later version of this namespace.
- The device advertises `urn:tacky:signal-e2e:0` in its caps while linked.

## Linking (the device becomes a linked device)

Signal's provisioning, with the secret half on the device:

1. The device draws an X25519 key pair and sends `<link pub_key='base64'/>`
   (set, to `G`). `G` opens Signal's provisioning socket and answers
   `<link uri='sgnl://linkdevice?uuid=…&amp;pub_key=…'/>`; the device shows
   the URI as a QR code for the phone (`signal link`).
2. The phone sends its ProvisionMessage encrypted to that key; `G` hands
   the ProvisionEnvelope to the device: `<provision>base64</provision>`
   (set, `G` to the device). The device opens it (ECDH with its key, HKDF
   "TextSecure Provisioning Message", AES-256-CBC and HMAC-SHA256) and
   takes the ACI and PNI identity key pairs, the account's ACI, PNI and
   number, the profile key, the account entropy pool and the provisioning
   code. It answers `result` only once they are on disk.
3. The device makes its registration ids (ACI and PNI), signed pre-keys
   and last-resort Kyber pre-keys (each signed by its identity), its name
   encrypted under the ACI identity key as Signal does, and sends
   `<register code='…' registration_id='…' pni_registration_id='…'
   name='base64'>` with `<keys identity='aci'>` and `<keys
   identity='pni'>` inside (set, to `G`). `G` registers the device with the
   service (Signal's PUT /v1/devices/link) under a password of its own and
   answers `<registered aci='…' pni='…' device_id='N'/>`.
4. The device uploads its one-time pre-keys (`<keys/>` below) and is
   linked (signal `<State> linked`). The phone sends it the contacts and
   groups as sync messages over the ordinary queue.

`<unlink/>` (set, to `G`): `G` deletes the linked device at the service;
the device wipes its keys and sessions and keeps its rows.

## Device to gateway

| iq | to | child | result | errors |
|---|---|---|---|---|
| set | G | `<link pub_key='base64'/>` | `<link uri='sgnl://linkdevice?…'/>` | `service-unavailable` |
| set | G | `<register code registration_id pni_registration_id name>` + two `<keys/>` | `<registered aci pni device_id/>` | `not-authorized` (the code is spent), `conflict` (too many devices) |
| set | G | `<keys identity='aci\|pni' registration_id='N' device_id='N'><identity>base64(33)</identity><signed-prekey id='N' signature='base64(64)'>base64(33)</signed-prekey><prekey id='N'>base64(33)</prekey>…<kyber-prekey id='N' signature='base64(64)' last_resort='true'?>base64</kyber-prekey>…</keys>` | empty | `not-acceptable` + `<bad-signature/>` |
| get | G | `<keys-count identity='aci\|pni'/>` | `<keys-count prekeys='N' kyber='N'/>` | |
| get | `<ACI>@G` | `<bundle device='*\|N'/>` | `<bundles><identity>base64(33)</identity><device id='N' registration_id='N'><signed-prekey…/><prekey…/>?<kyber-prekey…/>?</device>…</bundles>` (Signal's GET /v2/keys; a one-time pre-key is handed out once) | `item-not-found`, `resource-constraint` + `<wait seconds/>` |
| set | `<ACI>@G` | `<send timestamp='ms' urgent='true\|false' sealed='true'? access_key='base64'?><message device='N' registration_id='N' type='prekey\|ciphertext\|unidentified'>base64</message>…</send>` (one per device of the peer; Signal's PUT /v1/messages) | `<sent timestamp='ms'/>` | `conflict` + `<devices missing='…' extra='…'/>` (Signal's 409: fetch the missing bundles, drop the extra sessions, send again), `gone` + `<stale devices='…'/>` (410: those devices re-registered: new sessions), `not-authorized` (a wrong access key: send unsealed), `resource-constraint` + `<challenge token/>` (428) |
| get | G | `<certificate/>` | `<certificate expires='ms'>base64 SenderCertificate</certificate>` | |
| get | G | `<directory><number>+E164</number>…</directory>` | `<directory><user number aci pni?/>…</directory>` (contact discovery, run by `G`: it learns the numbers asked) | `resource-constraint` |
| set | G | `<resume/>` | `<resume queued='N'/>`: `G` delivers what waits | |

A `<send/>` to our own `<ACI>@G` carries the SyncMessage copies for our
other devices (the phone and the other linked ones), as Signal requires
after every message we send.

## Gateway to device

Each an `<iq type='set'>` from `G` to the device's full JID; the device
answers `result` only after the rows and the session it made are committed
in one transaction, and `G` acknowledges the envelope to Signal's service
only then (Signal's queue keeps it until acknowledged), so nothing is lost
to a crash on either side. An error answer leaves it queued.

| child | meaning |
|---|---|
| `<envelope type='prekey\|ciphertext\|unidentified\|plaintext' source='<ACI>@G'? source_device='N'? timestamp='ms' server_timestamp='ms' guid='uuid' urgent='true\|false'>base64</envelope>` | one envelope of the service's queue for this device; `source` and `source_device` absent for `unidentified` (sealed sender: the seal names the sender) |
| `<provision>base64</provision>` | the ProvisionEnvelope while linking |
| `<keys-low identity='aci\|pni' prekeys='N' kyber='N'/>` | the service's count fell low: upload more |
| `<unlinked/>` | the service removed this device (from the phone, or after 30 days away) |

`plaintext` is Signal's PlaintextContent (a DecryptionErrorMessage asking
for a resend after a session broke); it carries no message.

## The session

Signal's, as libsignal speaks it, over `tacky::omemo::ratchet` (whose OMEMO
0.3 profile is libsignal's message version 3 byte for byte: version byte
0x33, KDF infos WhisperText, WhisperRatchet and WhisperMessageKeys, the
same protobuf framing, XEdDSA signatures over the 0x05-prefixed key):

- Keys cross as Signal serializes them: 33 bytes, 0x05 first.
- A send: the Content protobuf (DataMessage, ReceiptMessage, TypingMessage,
  NullMessage, SyncMessage, …) padded as Signal pads it (0x80 then zeros to
  one byte under a multiple of 160), sealed by the session of each of the
  peer's devices: a PreKeySignalMessage (`type='prekey'`) until the peer's
  device answered, a SignalMessage (`ciphertext`) after. A device with no
  session gets one from `<bundle/>`.
- A receipt: an envelope opened by the session of `source`/`source_device`
  (a `prekey` envelope from a device with none starts one, consuming the
  one-time pre-key it names), unpadded, the Content decoded.
- Sealed sender (`sealed='true'`, `type='unidentified'`): the message is
  wrapped in Signal's UnidentifiedSenderMessage (the sender's certificate
  from `<certificate/>` and the ratchet's message, sealed to the
  recipient's identity key), and `G` posts it with the recipient's
  unidentified access key (derived from their profile key, which the
  device knows and `G` does not; `access_key` is the derived 16 bytes,
  not the profile key). The device checks an incoming seal's certificate
  against Signal's trust root. Without an access key the send is unsealed.
- Safety numbers: libsignal's displayable fingerprint over both identity
  keys and both ACIs (5200 rounds of SHA-512; 60 digits, the same on both
  ends; `signal fingerprint`), recorded with `signal verify`. A peer's
  identity key that changes holds our sends to them until the user has
  seen it (`signal <IdentityChanged>`).

## What is missing

What `tacky::xmpp::signal` and its test cover is above the line; the rest
is for the next versions, and is what it would take to talk to Signal's
apps as they are in 2026:

- **PQXDH.** Signal's apps publish a Kyber (ML-KEM-1024) pre-key beside
  the X25519 ones and start sessions with PQXDH, message version 4; the
  bundle shape carries the Kyber pre-key already (`<kyber-prekey/>`), but
  tacky-crypto has no ML-KEM and the ratchet speaks version 3 only. Until
  both exist our sessions are X3DH (version 3), which Signal's current
  apps may refuse: interop is unverified.
- **SPQR**, the sparse post-quantum ratchet Signal added beside the Double
  Ratchet in 2025: not in the ratchet.
- **Sealed sender's seal** (UnidentifiedSenderMessage v1: AES-256-CTR and
  HMAC-SHA256; v2 multi-recipient: AES-256-GCM-SIV): tacky-crypto lacks
  CTR and GCM-SIV as calls; the trust root and the certificate check.
- **The provisioning envelope** (AES-256-CBC, HMAC-SHA256, HKDF) and the
  encrypted device name.
- **One identity across devices.** The ratchet's store makes its own
  identity key; a linked device is given the account's, with pre-keys of
  its own. The test copies a store and rotates its signed pre-key to
  stand in for that; the store needs a constructor that takes an identity
  (a tacky-omemo ABI addition).
- **The registration id** inside our PreKeySignalMessages is the ratchet's
  own field; Signal checks it against the bundle's.
- **Groups** (groups v2 with zkgroup credentials, Sender Keys messages),
  attachments (AES-256-CBC + HMAC on Signal's CDN, fetched by `G`, opened
  here), profiles (encrypted under the profile key), stories, calls.
- **The device module**: storage, the methods behind `signal *`, the rows,
  the chat list, retries on 409/410, and a gateway to run against.

## Nothing is deleted on the device

As the other secret chats: a peer's delete-for-everyone retracts the row
with its history kept; a disappearing timer obeys `preserve_history`. The
rows are this device's (each XMPP device has its own copy from Signal),
kept out of the chat sync, backups and the search index like the other
end-to-end chats.
