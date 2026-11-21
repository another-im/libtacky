# https://ns.another.im/mtproto-direct/0 — Telegram-style secret chats between two XMPP devices

Status: Implemented, **experimental** (since 1.2.0). Code:
`tacky/xmpp/modules/mtproto.tcl` (the device, beside the gateway mode of
[mtproto-e2e-0.md](mtproto-e2e-0.md)), `tacky/xmpp/mtproto.tcl` (the
end-to-end protocol, unchanged), `tacky::mtproto::*` (the
cryptography, tacky-mtproto).

Telegram's secret chat protocol (MTProto 2.0 end-to-end,
core.telegram.org/api/end-to-end) run between two XMPP devices with no
Telegram and no gateway: the Diffie-Hellman exchange (Telegram's
requestEncryption / acceptEncryption: g_a, g_b and the key's fingerprint)
and the sealed messages go from one device's full JID to the other's.
Everything inside the seal is Telegram's, byte for byte: the
`decryptedMessageLayer` envelope, its sequence numbers and Resend, the
layer negotiation, the self-destruct timer, the deletions, and the
perfect-forward-secrecy re-keying (RequestKey / AcceptKey / CommitKey after
100 messages sealed, 120 opened, or a week, as Telegram's apps do). Only
the courier changes: where Telegram's servers (or a gateway) relayed
`messages.sendEncrypted`, this namespace's iqs do.

It exists for testing the engine end to end between two libtacky devices
and as an alternative to OTR (`otr.tcl`); the UI calls it a
"Telegram-style secret chat" and marks it experimental.

## Why a namespace of its own

The gateway's `https://ns.another.im/mtproto-e2e/0` is a courier protocol: one side is
a device, the other a gateway that holds Telegram's bookkeeping (chat ids,
access hashes, the DH config, the delivery counter, queues for an offline
owner). Here both sides are devices and the wire is symmetric, so the
iqs differ; what the two share is the `data` blob, the engine and the
device's state (`mtproto_chat`, the same chat-list rows).

## Transport: iq between full JIDs, never message

Every stanza of a direct chat is an `<iq type='set'>` from one device's
full JID to the other's, answered by `result` or an error. As with the
gateway, and stronger than any hint:

- XEP-0313 archives messages, never iqs: nothing of the chat enters either
  user's archive, and no XEP-0334 `<no-store/>` or `<no-permanent-store/>`
  hint has to be trusted; no `<message>` is ever sent for a direct chat
  (`client write` refuses a message to its chat JID, `client.tcl
  ToMtprotoChat`).
- XEP-0280 copies messages, never iqs: no carbon reaches the user's other
  devices, so no `<private/>` is needed either.
- An iq to a full JID that is offline fails at once (service-unavailable)
  instead of being kept offline, and a push service never sees an iq: no
  push text, no notification of any kind on the server's side.
- No XEP-0184/0333 receipts, no XEP-0490 displayed sync, no OMEMO: the
  read and typing iqs below are the only signals, and only to the peer.
- Routing by full JID is what Telegram's "one device owns the chat" means
  here: the chat lives on one device at each end.

A message's iq is under 2 KiB (one sealed text); a file's ciphertext is
never in it, only its url (below).

## Addresses

- Each end keys the chat by a chat JID of its own that never goes on the
  wire: `<peer's bare JID>/mtproto-<C>`, C the chat id (a positive int32
  the creator draws). It is a resource-shaped name so that the chat is a
  row of its own beside the ordinary chat with the same contact (ChatEntry
  kind `mtproto`, `mtproto_direct` true). A message the host sends to it
  goes through the engine, never in clear (modules/mtproto.tcl `Claims`).
- The peer's device is a full JID, fixed at the request (the creator
  chooses it) and kept as the chat's `device`; every iq of the chat goes to
  it and only an iq from it is taken.
- Every iq carries `chat='C'`: the receiver's chat is
  `<sender's bare>/mtproto-C`.

## Discovery

A device advertises `https://ns.another.im/mtproto-direct/0` in its caps (XEP-0115)
while the installation setting `mtproto_enabled` is not `0` (the switch
that governs the gateway mode too). A contact is offered a direct chat
(ChatEntry `mtproto_direct_capable`) when it is in the roster with a
subscription, is no gateway's user (those get the gateway's
`mtproto-e2e`) and one of its online resources' caps carries the feature;
`mtproto devices -jid BARE` lists those resources (modules/mtproto.tcl
`DirectCapable`, `DirectDevices`).

## The Diffie-Hellman group

Fixed, so that no DH config has to be fetched or trusted: p is Telegram's
2048-bit safe prime (core.telegram.org/api/end-to-end, "Security
guidelines": the prime Telegram's servers hand out in
`messages.getDhConfig`), g = 3. Both ends check it once with
`tacky::mtproto::dh_check` and check every g_a and g_b (between 2^1984 and p - 2^1984, Telegram's
security guidelines) as Telegram's apps do. The
exponent is drawn from the device's own randomness (the engine's
`-random`, which on Telegram mixes the server's 256 bytes, is the device's
here). Nothing on the wire names the group: a later group is a later
version of the namespace.

## The iqs

All in `https://ns.another.im/mtproto-direct/0`, `type='set'`. Bytes are base64,
integers decimal (int64 as decimal strings).

| child | from → to | meaning | result | errors |
|---|---|---|---|---|
| `<request chat='C' g_a='base64'/>` | creator → the chosen device | a new chat; the receiver shows a pending request (mtproto `<Request>`), never accepts by itself | empty | `forbidden` (not a contact, a gateway's user, or a room), `not-acceptable` + `<disabled/>` (mtproto_enabled 0), `conflict` (that chat id exists), `bad-request` (g_a out of range) |
| `<accept chat='C' g_b='base64' key_fingerprint='int64'/>` | recipient → creator's device | the user accepted: the creator computes the key and checks the fingerprint | empty: the chat is ready at the creator, on disk | `item-not-found` (no such request: ended or declined), `not-acceptable` + `<key-mismatch/>` (the key does not match the fingerprint, or g_b is refused: the creator ended the chat, reason `key`) |
| `<message chat='C' date='unix seconds' service='true'?><data>base64</data><file url='…' size='N' key_fingerprint='int32'/>?</message>` | either → the other | a sealed `decryptedMessageLayer`: `data` is exactly Telegram's (`key_fingerprint ‖ msg_key ‖ ciphertext`); `<file/>` for a sealed media message, below; `service` for a `decryptedMessageService` (Resend, NotifyLayer, the re-keying actions, SetMessageTTL, DeleteMessages, FlushHistory, ReadMessages, Typing, Noop) | `<sent date='D'/>`, D the date the receiver took for it (the iq's `date`, or its own clock when that is missing or more than a day off) | `item-not-found` (no such chat: the sender ends it, reason `lost`), `service-unavailable` (ask again later: the store is not readable yet) |
| `<read chat='C' max_date='…'/>` | either → the other | the user displayed the peer's messages up to `max_date` (the dates of the peer's own `<message>` iqs): their self-destruct timers start on both ends | empty | `item-not-found` |
| `<typing chat='C' on='true\|false'/>` | either → the other | composing started or stopped | empty | `item-not-found` |
| `<end chat='C' delete_history='true\|false'/>` | either → the other | the chat ended (Telegram's discardEncryption); on a pending request it is the decline; with `delete_history` the peer's rows leave the chat for its message archive as on Telegram's FlushHistory | empty, also for a chat the receiver does not know | |

- A `<message>`, `<read>`, `<typing>` or `<end>` is taken only from the
  chat's `device`; from anyone else, or for a chat the receiver does not
  hold, the answer is `item-not-found`.
- The receiver answers a `<message>` only after the engine's new state and
  the rows the message made are committed in one transaction
  (`OnDirectDelivery`, as the gateway mode's rule 4): a `result` means it
  is on disk, an error means nothing of it was kept.
- The sender keeps one `<message>` in flight per chat, so they arrive in the
  order the engine numbered them (`Enqueue`, `Pump`). A message whose iq
  was not answered (the peer's device offline: `service-unavailable`,
  `recipient-unavailable`, `remote-server-not-found`; or no answer:
  `remote-server-timeout`) stays at the head of the queue, its row
  `pending`, and the same iq (the same sealed bytes) goes again when the
  peer's device is online (its presence), at our next sign-in, or at the
  next minute's tick. A message the peer had taken already (its result
  lost) is a duplicate to its engine (the envelope's sequence number), which
  drops it and answers `result`: a retry never shows twice.
- The `<read max_date>` goes once per newer date when the user displays a
  message (`message mark_displayed`); `<typing>` on a change of the chat
  state (composing is `on='true'`). Inside the seal, the engine's
  ReadMessages and Typing actions are read too, as from a Telegram app.

## Lifecycle

1. `mtproto start -jid` a contact (a full JID names the device; a bare JID
   takes its one capable online device, and is refused when there are
   several: `mtproto devices` lists them for the user to choose). The
   creator draws C and its exponent, sends `<request/>`; on `result` the
   chat is `requested`. An error (the device offline, no such feature)
   leaves nothing.
2. The receiver checks the sender (a roster contact with a subscription,
   no gateway's user, no room), the feature switch and g_a, keeps a pending
   row (`offered`, mtproto `<Request>` with `-direct 1 -device`), bounded
   as the gateway's offers are (3 per contact, 32 in all, the oldest
   dropped here only), and answers `result`.
3. `mtproto accept`: the recipient's key from g_a, `<accept g_b
   key_fingerprint/>` to the creator's device; on its `result` the chat is
   `ready` here too and the recipient's NotifyLayer goes. `mtproto decline`
   sends `<end delete_history='false'/>` and drops the row.
4. Both ends are `ready`: the engine's NotifyLayer (layer 144) from each,
   then messages. Re-keying, Resend and the TTL run as on Telegram.
5. `mtproto end` / `forget`, or the peer's `<end/>`, or an engine abort:
   the key and counters go, the rows stay (archived when the history is
   deleted). Reasons: `peer`, `owner`, `lost` (the peer's device no
   longer has the chat), `key`, and the engine's aborts (`seq`, `layer`,
   `gap`, `resend`, `dh`, `fingerprint`).

## Verification

The defence against a server that substitutes its own DH values is
Telegram's: both users compare the key's picture (a 12x12 grid of the
original key's 36-byte hash), its hex or its five emoji, which are the same
on both ends (`mtproto fingerprint`) and stay those of the first key for
the chat's life whatever re-keying follows (a re-key runs inside the
authenticated chat). Nothing is trusted blindly: a new chat is unverified
until the user marks it verified after the comparison (`mtproto verify
-chat J -verified 1`, kept with the chat; ChatEntry `mtproto_verified`,
MtprotoState `verified`). Sending is allowed while it is unverified, and
the front end shows that it is.

## Files

Files, stickers and GIFs go as Telegram's encrypted files do, with the
sender's own XEP-0363 upload service as the store both ends reach:

- The sender encrypts the file whole with AES-256-IGE under a fresh 32-byte
  key and 32-byte iv (padded with random bytes to 16), uploads the
  ciphertext to its account's upload service and seals a
  `decryptedMessageMediaDocument` (or `…Photo`) carrying key, iv, the
  plaintext size, mime type, name and attributes, exactly as in the gateway
  mode. Beside the seal, in the clear, the `<message/>` iq carries
  `<file url size key_fingerprint/>`: the ciphertext's GET url, its size,
  and Telegram's key fingerprint of key and iv. No mime type or name is in
  the clear.
- The receiver checks that the url is http(s) and that the sealed key and
  iv give the named fingerprint; anything else is "unsupported
  attachment" and no reference is kept. The row's attachment is an
  `mtproto:<random_id>/<chat tag>/<name>` url; nothing is fetched until the
  user opens it (`file download`), then the ciphertext is fetched from the
  url and decrypted in memory (`OpenFile`), kept at rest as the account's
  attachment mode says.
- The sender's own row takes the same kind of url once the peer took the
  message, so its other copy can be fetched again.
- What the upload service and anyone with the url see: the ciphertext's
  size (to 16 bytes) and when it was uploaded.

## What is not carried (yet)

- Edits, reactions, forwards, albums, locations: refused as in the gateway
  mode ({MTPROTO REFUSED <what>}).
- Offline delivery: both devices must be online at the same time, as with
  OTR; what waits, waits on the sender's device (above).
- Other devices of either account: they never see the chat, as with OTR.

## Nothing is deleted on the device

As in the gateway mode: a timer's end, the peer's DeleteMessages and the
user's retraction retract the row with its history kept; a FlushHistory,
a history deleted with the chat, `clear_history` and `forget` move the rows
to the message archive. The rows are never synced, backed up, indexed for
search or shown in a notification's text (`Secret message`), through
`client privateChat`.

## What the servers see

That two devices exchange iqs of this namespace, when, how many and how
large (to the padding); the DH public values; the chat id. Never a key or a
text. A server (either) can substitute its own DH values: the users'
comparison of the key's picture or emoji finds it.
