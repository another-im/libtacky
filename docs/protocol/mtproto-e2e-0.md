# https://ns.another.im/mtproto-e2e/0 — Telegram secret chats relayed by a gateway

Status: Superseded by version 1 (mtproto-1.md, since 1.3.0), which keeps
this document's iqs, items, files and queues and changes the addresses (a
chat is `<peer>+e2e-<C>@D`, not a resource of the contact) and the nudge.
Implemented 1.1.3 to 1.3.0-rc7. Code: `tacky/xmpp/encryption/mtproto/mtproto.tcl`
(the device), `tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl` (the end-to-end protocol, no XMPP),
`tacky::mtproto::*` (the cryptography, tacky-mtproto). A gateway that relays this
extension is any XEP-0100 transport to Telegram; libtacky names none.

A Telegram secret chat (MTProto 2.0 end-to-end encryption,
core.telegram.org/api/end-to-end) between a Telegram user and an XMPP user
of a gateway: the key is agreed between the Telegram user's app and ONE
XMPP device of the user, and exists nowhere else. The gateway is a courier:
it relays the Diffie-Hellman halves and Telegram's sealed `data` between
Telegram and that device, and keeps the bookkeeping of which device owns
which chat. The device does all the cryptography and keeps all the
protocol's state (sequence numbers, re-keying, the self-destruct timers).

## Transport: iq, never message

Every relay stanza is an `<iq type='set'>` or `get` between the owning
device's full JID and the gateway, answered by `result` or an error:

- XEP-0313 archives messages, never iqs: nothing of a secret chat enters the
  user's archive, so no other device's catch-up sees a ciphertext it cannot
  read and no server keeps envelopes.
- XEP-0280 copies messages, never iqs: no carbon reaches another device.
- An iq to a full JID that is offline fails at once instead of being kept
  offline, so the gateway knows whether the owner took an item and queues
  it otherwise; the `result` is the delivery acknowledgement the gateway
  waits for before it forgets an item.
- Routing by full JID is what "one device owns the chat" means on XMPP.

A text message's envelope is under 2 KiB; files never ride in stanzas
(Files, below).

## Addresses

- The contact (a Telegram user) is `<peer>@D`, D the gateway's domain.
- A secret chat is a resource of the contact: `<peer>@D/e2e-<chat_id>`,
  `chat_id` Telegram's int32. It is the chat's JID on both ends: the
  gateway sends from it, the device sends to it, and the device keys the
  chat's rows by it (mtproto.tcl `ChatJid`, `ParseChat`). The gateway sends
  no presence for it.
- Before a chat exists (`dh-config`, `request`, `chats`, `resume`) the
  device addresses the contact `<peer>@D` or the gateway D.
- The device is its full JID; libtacky's resource is stable per account and
  device, which is what the gateway records as the owner.

## Discovery

- The gateway's domain D, every `<peer>@D` and every `<peer>@D/e2e-N`
  advertise `https://ns.another.im/mtproto-e2e/0` in disco#info (so a contact's
  XEP-0115 caps carry it). A device offers a secret chat with a contact
  when the contact is a transport's user (its domain is a bare JID in the
  roster at subscription to or both) and its caps or its domain's
  disco#info carry the feature (mtproto.tcl `Capable`, `DiscoDomain`).
- The device advertises the feature in its own caps while the installation
  setting `mtproto_enabled` is not `0`. A gateway reads the user's devices'
  caps from the presence they send it and never offers a chat to a device
  without the feature.

## Device → gateway

All in `https://ns.another.im/mtproto-e2e/0`. Bytes are base64; integers decimal (int64
as decimal strings).

| iq | to | child | result | errors |
|---|---|---|---|---|
| get | D | `<dh-config version='V'/>` (the last seen, 0 first) | `<dh-config version='V' g='3' p='base64 256' random='base64 256'/>`, or without `g` and `p` when V is current | `not-authorized` (no linked account) |
| set | `<peer>@D` | `<request random_id='int32' g_a='base64'/>` | `<chat id='C' access_hash='H' date='…' state='waiting' admin='me'/>` | `item-not-found` (no such user), `not-acceptable` + `<not-a-user/>`, `resource-constraint` + `<wait seconds='…'/>`, `conflict` + `<busy/>` |
| set | `<peer>@D/e2e-C` | `<accept g_b='base64' key_fingerprint='int64'/>` | `<chat id='C' state='ready' date='…'/>` | `item-not-found` (the request is gone), `conflict` + `<accepted-elsewhere owner='resource'/>`, `not-allowed` + `<not-owner/>` |
| set | `<peer>@D/e2e-C` | `<discard delete_history='true\|false'/>` | empty | `item-not-found` |
| set | `<peer>@D/e2e-C` | `<send random_id='int64' silent='true'?><data>base64</data><file url='https://…' size='n' key_fingerprint='int32'/>?</send>` | `<sent date='…'><file id='…' access_hash='…' size='…' dc_id='…' key_fingerprint='…'/>?</sent>` | `not-allowed` + `<not-owner/>`, `not-acceptable` + `<too-large/>` or `<fetch-failed/>`, `service-unavailable` (Telegram down: the device retries), `item-not-found` (chat gone) |
| set | `<peer>@D/e2e-C` | `<service random_id='int64'><data>base64</data></service>` | `<sent date='…'/>` | as `send` |
| set | `<peer>@D/e2e-C` | `<read max_date='…'/>` | empty | |
| set | `<peer>@D/e2e-C` | `<typing on='true\|false'/>` | empty | |
| get | `<peer>@D/e2e-C` | `<file id='…' access_hash='…' dc_id='…' size='…' kind='document'?/>` | `<file url='https://…' size='n'/>` | `item-not-found`, `not-acceptable` + `<too-large/>`, `service-unavailable` |
| get | D | `<chats/>` | `<chats><chat id='C' peer='…' owner='resource' state='waiting\|ready\|offered\|discarded' date='…'/>…</chats>` | |
| set | D | `<resume/>` | `<chats>…</chats>`, this device's chats only | |

- `data` is exactly Telegram's: `key_fingerprint || msg_key || ciphertext`
  of a sealed `decryptedMessageLayer`. The gateway copies it into
  `messages.sendEncrypted` (`<send>`) or `sendEncryptedService`
  (`<service>`) untouched. The device sends a `decryptedMessage` as
  `<send>` and a `decryptedMessageService` as `<service>` (the engine's
  `service` flag; mtproto.tcl `SendAll`, `Pump`).
- `random_id` is the device's (int64), the sealed message's own; the gateway
  answers a repeated `random_id` from the same owner within an hour with
  its first result. A device retrying a refused `<send>` sends the same
  `random_id` and the same `data` (mtproto.tcl `Resend`).
- The device keeps one iq in flight per chat, so the gateway receives a
  chat's messages in the order the engine numbered them (mtproto.tcl
  `Enqueue`, `Pump`).
- `<read max_date>` goes once per newer date, when the user has displayed a
  message (`message mark_displayed`); `<typing>` on a change of the chat
  state (composing is `true`).
- `<file kind='document'>` (an addition for stickers and GIFs, since 1.1.3):
  the file is Telegram's own document (a `decryptedMessageMediaExternalDocument`:
  a sticker or GIF of Telegram's), fetched with `inputDocumentFileLocation`;
  its bytes are plaintext. Without `kind` the file is an encrypted file
  (`inputEncryptedFileLocation`).
- `<resume/>` is sent at every sign-in to each gateway the device has chats
  with: the gateway delivers what it queued for the device from then on. A
  chat of the device's that the answer does not list has ended on the
  gateway's side (mtproto.tcl `OnResumed`: state `ended`, reason
  `gateway`). `<chats/>` lists every chat of the account: the device lists
  those another device owns as `elsewhere` (mtproto.tcl `OnChats`).

## Gateway → device

iq set from `<peer>@D/e2e-C` to the owner's full JID. The device answers
only a sender whose bare JID is a transport's user and no room it knows, at
a domain whose disco#info carries this namespace (`forbidden` otherwise;
`service-unavailable` while that disco#info is still being asked, which the
gateway retries), and only for a chat it holds (`not-acceptable` + `<not-owner/>`; an offer
excepted). With `mtproto_enabled` at 0 it answers `service-unavailable`
(mtproto.tcl `OnIq`, `Owned`).

| child | meaning | the device's result means |
|---|---|---|
| `<offer id='C' access_hash='H' admin='int' date='…' g_a='base64'/>` | the peer's app asked for a chat; sent to every capable online device of the user | shown as a pending request (not an acceptance) |
| `<state kind='waiting'/>` | our request stands; optional, since the request's result says `waiting` already (a gateway may never send it) | |
| `<state seq='n' kind='ready' g_a_or_b='base64' key_fingerprint='int64' date='…'/>` | the peer accepted our request (the device computes the key and checks the fingerprint), or our accept went through | the key is stored, or the chat discarded on a mismatch |
| `<state seq='n'? kind='discarded' history_deleted='true\|false' reason='peer\|owner\|queue\|gateway'/>` | the chat ended | |
| `<state kind='elsewhere' owner='resource'/>` | another device of the user accepted or owns this chat (to the devices that got the `<offer>`) | the pending row goes |
| `<message seq='n' random_id='int64' date='…' qts='…'><data>base64</data><file id access_hash size dc_id key_fingerprint/>?</message>` | an encrypted message | stored: the gateway forgets it |
| `<service seq='n' random_id='…' date='…'><data>…</data></service>` | an encrypted service message | as above |
| `<read seq='n' max_date='…' date='…'/>` | the peer read ours up to `max_date` | |
| `<typing/>` | the peer is typing | |

- `seq` is the gateway's per-chat delivery counter over everything it
  queued for the owner: a `<message>`, a `<service>`, a `<read>` and a
  `<state>` alike, one counter per chat. The device answers `result` for a
  `seq` it has taken already and acts on nothing (mtproto.tcl `OnIq`,
  `OnDelivery`), and `bad-request` for one more than 2^20 past the last it
  took (`SeqInReach`), which it neither acts on nor counts. A `seq` more than
  256 behind the last it took is no redelivery but a gateway whose counter
  started again: the device takes it and counts on from it (`SeqTaken`). What the gateway tells at once rather than queues carries
  no `seq` and is acted on each time: an `<offer>`, `elsewhere`, `<typing/>`,
  the end of an offer no device took, and the `discarded` that answers a
  `<not-owner/>`.
- The device answers a delivery only after the engine's new state and the
  rows the message made are committed in one transaction, so a crash
  between the two cannot lose or duplicate a message.
- A device that answers a delivery with `not-acceptable` + `<not-owner/>`
  (it lost the chat, e.g. a reinstall under the same resource) makes the
  gateway discard the chat on Telegram and tell that device `<state
  kind='discarded' reason='gateway'/>`: a key lost is lost.
- A device answers `result` for every item it took, and also for one it
  cannot use: a `<state kind='ready'>` for a chat ready already, or for
  an offer whose `<accept/>` is still waiting for its answer (a gateway
  that lost that answer queues one; the accept's own answer makes the
  chat ready), and a message the engine drops. Beside refusing a
  malformed item or a sender that is no such gateway (`bad-request`,
  `forbidden`, above), its errors say one of two things: `<not-owner/>`,
  the chat is not this device's, or an error
  that asks for the item again later (`service-unavailable`,
  `internal-server-error`: not on disk yet, or the gateway's disco#info
  still being asked). A gateway retries any other error with a backoff
  and may skip an item refused three times at one `seq`.

## The offline nudge

Not in the namespace's iqs: when an item is queued for an owner that is
offline, the gateway sends once per chat, until the next acknowledgement,
an ordinary `<message type='chat'>` from `<peer>@D` to the user's bare JID
with a body ("New message in your Telegram secret chat") and a child
`<notice xmlns='https://ns.another.im/mtproto-e2e/0' chat='C'/>`, storable and pushable
like any message: it holds nothing but the fact. A device turns such a
message into the event `mtproto <Nudge> -chat <peer>@D/e2e-C` rather than a
row when it comes, and leaves it out of the history when it comes from the
archive (no row, no event: mtproto.tcl `OnMessage`, `claimsArchived`), only
for a message that is not `groupchat` from a user of a transport the account
is subscribed to (`NoticeChat`); other clients show the body.

## The owner, offline devices, queues

- The owner is the full JID that sent the `<request>` or whose `<accept>`
  won. It never changes: the key is on that device only. Any device of the
  user may `<discard>` any chat (to end one whose owner is gone); only the
  owner sends, reads and accepts.
- An offer with no owner yet goes to every online capable device; with none
  online, the nudge (its body "New Telegram secret chat request", the same
  `<notice chat='C'/>`), and the offer goes to the first capable device
  that comes online.
- Items for an offline owner are queued by the gateway per chat, in order,
  durably, and delivered one at a time when the owner is online again (its
  presence or its `<resume/>`), each waiting for its `result`. The queue is
  unlimited by default; a gateway may offer a limit as a setting, past
  which it discards the chat and queues `<state kind='discarded'
  reason='queue'/>`.

## Files

Both directions ride on XEP-0363, the user's own upload service, carrying
ciphertext only:

- Outgoing: the device encrypts the file with AES-256-IGE under a fresh
  32-byte key and IV (the plaintext padded with random bytes to a multiple
  of 16), uploads the ciphertext with the account's own `file upload`, and
  sends `<send>` with `<file url size key_fingerprint/>`; the key, IV, the
  plaintext's size and its MIME type ride inside the sealed message's media
  only (mtproto.tcl `SendFile`, `EncryptFile`, `OutboundMedia`; until
  2026-10-26 a `mime` attribute said the type in the clear, which a gateway
  should ignore). The device uploads only to an https slot (file.tcl); the
  gateway fetches the url and uploads it to Telegram.
- Incoming: `<message>` carries the encrypted file's reference; nothing is
  fetched until the user opens the attachment (the row's url
  `mtproto:<file id>/<chat tag>/<name>`, the tag naming the chat so that two chats' files of one id never share a key; never fetched automatically). Then the device
  checks the key's fingerprint against the reference, asks `<file/>`, the
  gateway copies the ciphertext into a slot of the user's upload service
  and answers its url (https, or http as the service gives it: the same
  service the account's own files use), and the device downloads it,
  opens it in memory as it lands and cuts it to the plaintext's size
  (mtproto.tcl `FetchFile`, `OpenFile`; files/downloads.tcl `OnSource`). At rest
  it is kept as an OMEMO file is: by default sealed again under AES-256-GCM
  with a key of its own in the account's store, so a locked store is an
  unreadable file, and plaintext only when the user keeps attachments
  decrypted (`keep_attachments_decrypted`); nothing decrypted is written on
  the way (atrest.tcl `KeepOpened`).

## Nothing is deleted on the device

The protocol's deletions go to the peer as Telegram's apps send them (a
retraction is DeleteMessages, clearing is FlushHistory, ending can ask to
delete the history, the self-destruct timer runs on both ends), and the
peer's app deletes as Telegram's do. On the device no row of the chat is
ever deleted: a self-destruct timer's end, the peer's DeleteMessages and
the user's own retraction retract the row, what it said kept as its
history (`message revisions`), as every chat's retractions are
(mtproto.tcl `RetractByRid`); the peer's FlushHistory, a history deleted
with the chat, `clear_history` and `forget` clear the chat as `message
clear_history` clears any chat, its rows moved to the message archive
(mtproto.tcl `ArchiveAll`, `message <Cleared>`). A row whose timer runs
carries `ttl` and `expires_at` (mtproto.tcl `RowTimer`).

## Errors and the addressing rule

Every error is a standard RFC 6120 condition; the application-specific child
only adds the reason: `<not-owner/>`, `<accepted-elsewhere owner/>`,
`<busy/>`, `<too-large/>`, `<fetch-failed/>`, `<not-a-user/>`, `<wait
seconds/>`. A gateway maps a stanza from a full JID to an account only
through the server-stamped bare JID; the owner check compares full JIDs.

## What the gateway sees

That a secret chat exists, with whom, when it was created and ended; every
message's size (to the padding), time, direction and `random_id`; reads and
typing; file sizes and Telegram file ids; the DH public values; which device
owns the chat. It never sees a key or a text. A gateway (or the server, or
Telegram) can substitute its own DH values: the defence is Telegram's own,
the user comparing the key's picture, hex or emoji with the peer
(`mtproto fingerprint`).
