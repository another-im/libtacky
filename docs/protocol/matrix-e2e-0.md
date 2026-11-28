# https://ns.another.im/matrix-e2e/0 — Matrix end-to-end encryption through a gateway

Status: Implemented, the device side (since 1.2.0, files included; key
backup since 1.3.0, against no real gateway yet). Code:
`tacky/xmpp/modules/matrix.tcl` (the device), `tacky/xmpp/modules/matrixbackup.tcl` (key backup), `tacky/xmpp/matrix.tcl` (the
protocol, no XMPP), `tacky::olm` (Olm, Megolm, SAS and Ed25519 over
vodozemac, `ext/olm`), `tacky/xmpp/modules/matrixcall.tcl` (1:1 calls). A gateway that speaks this extension is any XMPP
service that federates with Matrix for the users of its server; libtacky
names none.

A Matrix user `@u:srv` and a Matrix room are reached through a gateway `G`
that is a Matrix homeserver for the XMPP server's users: each XMPP account
is one Matrix user (`@<localpart>:<server name>`), and each device of the
account (its stable resource) is one Matrix device. Every private key --
the device's Olm account and sessions, the Megolm sessions, the account's
cross-signing seeds -- lives on the device. The gateway stores public keys
(device keys, one-time and fallback keys, cross-signing keys) and relays
ciphertext: to-device messages and `m.room.encrypted` room events. It sees
what a Matrix homeserver sees (membership, who sends what size when, which
devices exist and which got a key) and cannot read or forge content.

The Matrix side is spec.matrix.org v1.19 (the client-server API's
"End-to-End Encryption" module; the server-server API for the gateway):
`m.olm.v1.curve25519-aes-sha2`, `m.megolm.v1.aes-sha2`, cross-signing,
`m.sas.v1`. This document is only the XMPP between the device and `G`.

## Addresses

- `G`, the gateway's service JID. A Matrix user `@u:srv` is `u%srv@G`
  (XEP-0106 escaping of the localpart); a room is `!opaque%srv@G` or
  `#alias%srv@G`, a MUC room; a DM with `@u:srv` is the 1:1 chat with
  `u%srv@G` (its Matrix room id is an attribute of every event).
- The account's own Matrix user id is told by `G` at registration
  (`<device/>` below); the device never derives it.
- A device is its full JID and the Matrix `device_id` it registers: ten
  upper-case letters drawn once per account per installation and kept in
  the account's store. `G` binds `(user, device_id)` to the resource.

## Discovery

- `G`, every `u%srv@G` and every room JID advertise
  `https://ns.another.im/matrix-e2e/0` in disco#info, beside the identity
  `gateway/matrix`. A chat is a Matrix chat when its domain has both. The
  device asks the disco#info of the roster's transports and of its
  server's disco#items only, never of a domain merely seen in an
  `<event/>`, and opens an `<event/>` only from such a gateway (from its
  domain; our own copies by their addressee's): from anyone else the
  stanza is an ordinary message, its `<event/>` unopened. A gateway that
  forwards the Matrix VoIP module's events both ways (Calls, below) also
  advertises `https://ns.another.im/matrix-e2e/0#calls` on `G` and its user JIDs; a 1:1
  chat on such a gateway is callable.
- The device advertises `https://ns.another.im/matrix-e2e/0` in its XEP-0115 caps while
  the installation setting `matrix_e2e_enabled` is not `0` (unset is on since
  1.3.0; it was off in 1.2) and it has a gateway: one it registered with, or
  one found through its server's disco#items or the roster's transports.
  Until then it sends the gateway nothing and registers no device (since
  1.3.0: an account whose server has no Matrix gateway costs one disco#info
  per roster transport a connect, shared with the client's other askers for
  the session, beside the walk of the server's items it makes anyway).
- **Which gateway** (since 1.3.0). The device registers with the first
  Matrix gateway its server's disco#items lists; a roster transport that
  is one is taken only when that walk, answered this connection, lists
  none (a transport is any domain the user was once subscribed to, and
  the gateway receives the device's keys, its to-device traffic and the
  key backup). Once registered the gateway is pinned to the account: a
  server that lists another later, or a roster transport, changes nothing
  but a warning in the log; the device never moves on its own. One chosen
  but never registered with (no Matrix user yet) gives way to the one the
  server lists.

## Transport

- Room events ride on `<message>`, both ways: a Megolm event is readable
  by every device of the account that holds the room key (the sender shares
  it with all of them), so carbons (XEP-0280), the account's archive
  (XEP-0313) and push serve as for any message.
- What is addressed to one device rides on `<iq>`: the device's uploads and
  queries, and the gateway's per-device queue (to-device messages, device
  list changes, key counts). An iq to an unavailable full JID fails at once,
  so the gateway keeps its copy until the device's `result`.
- JSON crosses as an element's character data (XML-escaped), the Matrix
  object as it is. Every signature in Matrix is over canonical JSON, which
  the verifier recomputes, so neither side's re-encoding matters.

## Device to gateway (iq to G unless said)

| iq | child | result | errors |
|---|---|---|---|
| set | `<device id='DEVID' name='…' replaces='OLDID'?/>` | `<device id user stream_id/>` | `conflict` + `<bound-elsewhere resource/>`, `not-allowed` |
| set | `<keys-upload><device-keys>JSON</device-keys>?<one-time-keys>JSON</one-time-keys>?<fallback-keys>JSON</fallback-keys>?</keys-upload>` | `<keys-upload><count algorithm='signed_curve25519'>N</count></keys-upload>` | `not-acceptable` + `<bad-signature/>`, `not-authorized` |
| set | `<signing-keys><master>JSON</master><self-signing>JSON</self-signing></signing-keys>` | empty | `not-acceptable` + `<bad-signature/>` |
| get | `<keys-query><user id/>…</keys-query>` (at most 50) | `<keys-query><user id stream_id fresh='1\|0'>JSON {device_keys, master_key?, self_signing_key?}</user>…</keys-query>` | `resource-constraint` |
| get | `<keys-claim><key user device algorithm='signed_curve25519'/>…</keys-claim>` | `<keys-claim><key user device algorithm id fallback='0\|1'>JSON KeyObject</key>…<missing user device/>…</keys-claim>` | |
| set | `<to-device type txn><user id><device id>JSON</device>…</user>…</to-device>` | empty | `not-acceptable` + `<too-large/>` |
| get | `<room-info/>` to the chat | `<room-info id version encryption? rotation_period_ms rotation_period_msgs direct power redact?><member id membership power?/>…</room-info>` | `item-not-found` (a DM not created) |
| set | `<encryption algorithm='m.megolm.v1.aes-sha2'/>` to the chat | `<room-info/>` as above | `forbidden`, `not-acceptable` |
| set | `<redact event='$id' reason?/>` to the chat | `<sent event='$newid'/>` | `forbidden`, `item-not-found` |
| get | `<event-id id='XMPP-ID'/>` | `<event-id event room/>` | `item-not-found` |
| set | `<resume/>` | `<resume device queued count/>` | `not-authorized` |
| get | `<media-id url='https://…' name? mime? size?/>` | `<media-id mxc='mxc://server/id'/>` (the same mxc for the same url) | `not-allowed` (the url is not the server's upload store's), `resource-constraint` |
| get | `<media-fetch mxc='mxc://server/id'/>` | `<media-fetch url='https://…' name? mime? size?/>` (where the gateway's copy of that file is: a url of the server's upload store) | `item-not-found`, `resource-constraint` (over the gateway's size limit), `remote-server-timeout`, `remote-server-not-found` |

`fresh` is 0 when the gateway served a copy it could not refresh. An
`<encryption/>` on a DM that does not exist creates it with
`m.room.encryption` among its first events. What the device does with them:

- At the first connect with a gateway: `<device/>`, then the device keys
  (self-signed, and signed by the account's self-signing key once
  cross-signing exists), 50 one-time keys and a fallback key, then
  `<resume/>`. One-time keys are topped up to 50 whenever the gateway's
  count (the upload's `<count/>`, `<resume/>`'s `count`, `<keys-count/>`)
  falls under 25.
- A `conflict` `<bound-elsewhere/>` draws a new device id; a
  `<device-deleted/>` or a reinstall starts the device over (its sessions
  are lost, as Matrix has it).
- `<keys-query/>` for every member of a room before a send when its copy is
  an hour old, on `<devices-changed/>`, and for an unknown sender of an Olm
  message. Device keys are taken only when their own signature verifies
  under their Ed25519 key and their `user_id` and `device_id` are the ones
  asked; a device whose Ed25519 key changed under its id is blocked until
  the user decides.

## Room events (message stanzas, both ways)

Device to gateway, a Megolm event:

```xml
<message type='chat' to='bob%matrix.org@G' id='a1b2'>
  <body>Encrypted message (Matrix)</body>
  <encryption xmlns='urn:xmpp:eme:0' namespace='https://ns.another.im/matrix-e2e/0' name='Matrix'/>
  <event xmlns='https://ns.another.im/matrix-e2e/0' type='m.room.encrypted'>{"algorithm":"m.megolm.v1.aes-sha2",…}</event>
  <origin-id xmlns='urn:xmpp:sid:0' id='a1b2'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

`type='groupchat'` to the room JID for a room. The gateway answers the
sender's full JID with `<message><sent xmlns='https://ns.another.im/matrix-e2e/0' id='a1b2'
event='$evid' room='!…'/><no-store xmlns='urn:xmpp:hints'/></message>`, or an
error stanza (`not-acceptable` + `<not-encrypted/>` for a plain body into an
encrypted room). Since 1.3.0 the gateway sends the same `<sent/>` message
to each other resource of the account bound to a Matrix device (`<device/>`),
so the account's other devices, which read the event as a carbon named by
its XMPP id, learn its event id as Matrix's own devices do from their sync;
a device takes a `<sent/>` naming an id it did not send as such (below,
Reactions). The `<body>` is a fallback for other clients of the
account. The Megolm plaintext is `{type: m.room.message, content: {msgtype:
m.text, body, m.relates_to?, "net.process-one.xmpp-id": id}, room_id}`; an
edit's content carries `m.new_content` and `m.relates_to` `m.replace`, and
`org.tacky.replaces_xmpp_id`, the XMPP id of the message it replaces, which
is how our other devices (which saw our send as a carbon and do not know
its event id) find it.

Gateway to device:

```xml
<message type='chat' from='bob%matrix.org@G' to='ann@example.org'>
  <body>Encrypted message (Matrix)</body>
  <encryption xmlns='urn:xmpp:eme:0' namespace='https://ns.another.im/matrix-e2e/0' name='Matrix'/>
  <event xmlns='https://ns.another.im/matrix-e2e/0' type='m.room.encrypted' id='$evid' room='!…' sender='@bob:matrix.org' ts='…'>{…}</event>
  <x xmlns='p1:matrix' room_id='!…'/>
</message>
```

For a room, `type='groupchat'` from `room@G/<user:server>`. The forwarded
set: `m.room.encrypted`, `m.room.redaction` (`redacts` attribute),
`m.room.encryption`, `m.room.member` in DMs (its JSON is the event's
content with the event's `state_key` put in it, the member it is about,
which the device reads from there), `m.room.message` of `msgtype
m.key.verification.request`, `m.key.verification.*`. A plain `m.text`
keeps the gateway's `<body>` mapping with an empty `<event
type='m.room.message' id room sender ts/>`, so a redaction or an edit can
name it.

On the device:

- An event's id is the row's origin-id: a redaction, an edit and a reply
  find a peer's message by it; our own send's id, from `<sent/>`, is an
  alias of our row. Two rows with different event ids are never taken for
  one.
- A Megolm event is decrypted with the inbound session of its
  `session_id` in its room, the plaintext's `room_id` checked against the
  room, and its sender is the device whose Olm session brought the room key
  (the trusted-session rule; the event's `sender_key` and `device_id` are
  not trusted). A sender the gateway names otherwise is refused, as is a
  stanza whose author (the DM's peer as its JID names it, the room
  occupant's nick, our own carbon) is not that user, an event without an id
  that is not our own carbon, and a room's event in another chat; a
  Megolm index seen under another event id is a replay and dropped. An
  event decrypted late (below) goes through the same checks, its edit
  through message.tcl's correction rules. A direct room key for a session
  another device sent directly is refused. The row
  is `Message.encryption` `matrix`, `sender_fp` the sending device's
  Ed25519 key. Replies are read as XEP-0461, `m.replace` as an XEP-0308
  correction (the store keeps the prior form), other msgtypes as text
  naming them.
- An event whose room key is not here is a placeholder row
  (`Message.unreadable` `matrix_key`, the event kept in the row's stanza)
  and an `m.room_key_request` goes to our own verified devices (at most
  once per session per ten minutes). When the key comes -- `m.room_key`, or
  `m.forwarded_room_key` from an own verified device -- every placeholder of
  that session is decrypted in place (message `<Edited>`) under the live
  path's checks (the binding the event's `sender_key` names, the sender,
  the index); one that opens to an edit or a reaction is applied as a live
  one is (the correction's author and sending key checked against its
  target's) and, like one of an event that is no row (a call's, a
  verification's), is put away, kept and shown nowhere (`<Removed>`). A
  second device bringing a session id already held never re-binds it: it is
  kept beside the first. An `m.room_key.withheld` from the session's sender
  (or from our own devices) puts its code's words in the placeholder's
  text, never the sender's free text. Nothing is deleted.
- `m.room.redaction` retracts the row it names; what it said is kept as a
  revision. It is applied only when its sender is the row's sender, or a
  member whose level (`<member power/>` of the room's last `<room-info/>`)
  is at least the room's `redact` level; a `<room-info/>` over five minutes
  old, or one that says no levels (an older gateway), is asked again before
  judging, and a redaction still not judged so is refused (logged). The
  same holds for a reaction event's redaction. Our own retraction is
  `<redact/>` to the chat, then the row is retracted here the same way.

## Gateway to device (iq set from G to the device's full JID)

One durable queue per device in the gateway, delivered in order after
`<resume/>`, one item in flight. Every item carries `seq`; the device answers
`result` for a seq it already took.

| child | meaning |
|---|---|
| `<to-device seq type sender message_id>JSON content</to-device>` | one to-device message for this device (or `*`) |
| `<devices-changed seq><user id stream_id/>…</devices-changed>` | these users' devices or cross-signing keys changed: asked again |
| `<keys-count seq algorithm count fallback_used?/>` | the one-time keys left after a claim; `fallback_used='1'` when a peer got the fallback key, which the device then replaces (keeping the old one a day) |
| `<device-deleted seq id/>` | this device id was replaced: the device starts over |

The device stores an item before it answers `result` and works it through
right after, in order, so a room key queued before the event it opens is
there when the event comes. An item naming another device id is answered
`not-acceptable` + `<not-mine/>`, except a device id this installation
had before (a `<device-deleted/>` or a reinstall started it over), whose
items are answered `result` and dropped so that queue drains; with
`matrix_e2e_enabled` at 0 every item is answered `service-unavailable`.
An Olm message from a device whose keys are not here yet stays in the
device's inbox, and the items after it wait, until its keys are answered.

To-device Olm messages are opened with the session of their `sender_key`
(several are tried, the newest first) or, for a pre-key message, a new
inbound session (the Olm account and the session written in one
transaction); the plaintext's `sender`, `recipient`, `keys.ed25519` and
`recipient_keys.ed25519` are checked, and a message that opens nowhere
makes a new session announced with `m.dummy`, at most once an hour per
device and with the sessions held kept (at most five per device, the most
recently used). A pre-key message whose session is held already is a
replay and dropped. A key request is answered
with the key exported at its first index only to an own device the user
verified, and withheld `m.unauthorised` to any other.

## Sending

The row is stored first (pending). For an encrypted room: the members'
device keys (asked when an hour old), our outbound Megolm session (rotated
when its age or message count reaches the room's `m.room.encryption`
values, 7 days and 100 by default, and when a member leaves, a device we
shared it with is gone, the user blocks a device, or a member of a room
leaves: a room's MUC presence makes its `<room-info/>` asked again at the
next send), the room key Olm-encrypted in `<to-device
type='m.room.encrypted'/>` iqs each under the gateway's 64 KiB (a device
counts as having it only once its iq's `result` came) to every device
of every member that has not had it -- our own other devices included --
claiming one-time keys for devices we have no session with; a blocked
device gets `m.room_key.withheld` `m.blacklisted`, one without keys
`m.no_olm`. Then the Megolm `<event/>`; the row is sent on `<sent/>`. An
unencrypted room keeps the gateway's plain mapping, but a chat the device
ever knew encrypted never goes plain on the gateway's word (the send
fails); a new DM is created
encrypted unless the installation setting `matrix_encrypt_dms` is `0`.

## Verification and cross-signing

- `m.sas.v1` both ways: to-device to one device (`transaction_id`), or in
  the DM as room events related to the request's event id (Megolm when the
  DM is encrypted). Seven emoji of the spec's table and three decimals;
  `hkdf-hmac-sha256.v2` MACs (or `org.matrix.msc3783.hkdf-hmac-sha256`, its
  older name; the original `hkdf-hmac-sha256` is not offered). A done verification marks the MACed device
  verified and, when the peer's master key was MACed, the user verified
  and every device of theirs that chains to it.
- The account's master, self-signing and user-signing keys are made once,
  by the first device that finds no master key on the gateway, which
  uploads master and self-signing (`<signing-keys/>`). The seeds travel to
  the account's other devices sealed (pte_seal's `https://ns.another.im/sealed/1`),
  as one item of the private node `https://ns.another.im/matrix-secrets/0`, sealed
  only to the own devices the user verified (never to one blind trust
  takes: a device the server adds would be one, so a single device keeps
  the seeds alone until the user verifies another) and read only when
  signed by one; a device that reads them
  signs its own device keys and uploads them again, so a Matrix peer sees
  every device of ours cross-signed under one master key without a
  verification between our own devices. The master keys we verified, with
  our user-signing key's signatures, are synced the same way on
  `https://ns.another.im/matrix-verified/0`. Both nodes are whitelist PEP nodes; their
  namespaces are ours (no XEP covers them).
- Since 1.3.0 the secrets item also carries the key backup's private key,
  `<secrets master self user><backup version='V' key='BASE64'/></secrets>`
  (32 bytes, padded base64), or the account's word that the user turned
  the backup off, `<backup state='off'/>` (Key backup, below). The item's
  stamp is the newer of the seeds' and the backup's. A device of an older
  version reads the seeds and ignores the child; one that publishes its own
  item (after `reset_cross_signing`) drops it, and the backup's holder seals
  it again at its next change.

## Media

A file in an encrypted room is Matrix's `EncryptedFile`: the bytes
AES-256-CTR encrypted under a fresh key with a 16-byte iv whose low eight
bytes are zero, the SHA-256 of the ciphertext, the key as a JWK
(`A256CTR`, `k` base64url), and the ciphertext's `mxc://` address, inside
the Megolm plaintext's `m.image`, `m.file`, `m.audio` or `m.video` content
(`file` in place of `url`, `info.thumbnail_file` in place of
`info.thumbnail_url`). The gateway never holds a key and stores no
plaintext of an encrypted file.

- Sending: the device encrypts the file (and the thumbnail its host gave,
  when any) and uploads the ciphertext to its own server's XEP-0363 store
  as plain bytes, then asks the gateway for an mxc for that url
  (`<media-id/>`), which the gateway serves to the federation from the
  store; the content goes inside the Megolm event like a text's. The row's
  attachment url is the mxc with the key, iv and hash in its fragment
  (`mxc://server/id#<hex iv><hex key><hex sha256>`, 160 hex digits), the
  shape in which the key is kept on the device and in the account's
  archive, as an `aesgcm://` url's is; it is redacted from every log. A
  caption is Matrix's own (since 1.3.0; spec v1.10, MSC2530): the file's
  content carries the caption as `body` and the file's name as `filename`,
  and a reply goes on that event; an album is each file as its own event,
  the caption on the last file's `body`. Until 1.2 a caption went as a
  text after its file (and an album's after its files).
- Receiving: a media content's `file` (or a plain `url`) becomes a
  XEP-0447 share on the row (the XEP-0446 metadata from `info`, one
  `url-data` source naming the mxc; since 1.3.0 a `body` beside a
  `filename` that is another text is the row's caption, as an album's
  caption lands; a `body` with no `filename` is the name, as Element wrote
  it before spec v1.10), fetched when the host asks or
  automatically: the device asks the gateway where its copy is
  (`<media-fetch/>`: the gateway fetches a remote file through the
  federation's authenticated media once and keeps it in the server's upload
  store, so the url is the account's own server's and the usual autofetch
  gates pass as for any upload), downloads it, checks the SHA-256 of the
  ciphertext before anything else, decrypts, and keeps the plaintext in the
  attachments store as any attachment. A hash that does not match fails
  the download; a placeholder decrypted late gets its share then.
- A media event in a plain room whose file is encrypted (`file` in the
  clear) is forwarded as `<event type='m.room.message'>` with its JSON
  beside a `<body/>` naming the file; the device opens it on the same path.
  Plain media in plain rooms is the gateway's own mapping (a share with an
  https url) and nothing of the device's.

## Reactions

Since 1.2.0. A reaction in an encrypted room is Matrix's: one
`m.reaction` event per emoji inside Megolm, its content
`{"m.relates_to": {"rel_type": "m.annotation", "event_id": E, "key":
EMOJI}}`, taken back by redacting that reaction event (`<redact/>`). The
device keeps each sender's reaction events per target event and hands the
store the sender's whole set as an XEP-0444 `<reactions/>`, which is how
message.tcl keeps reactions; a redaction of a reaction event takes that
emoji alone back. Our own reaction to our own message also carries
`org.tacky.reacts_to_xmpp_id` (the message's XMPP id), which our other
devices, that read the message through a carbon, know it by, as an edit's
`org.tacky.replaces_xmpp_id`; Matrix clients ignore it.

Since 1.3.0 a reaction is taken back from any device of the account. A
device keeps our reaction made on another device under the XMPP id of its
carbon until a `<sent/>` naming that id (Room events, above) tells its
event id, which it is known by from then on, the `<sent/>` coming before
the carbon or after it; a device the `<sent/>` did not reach (it was away,
or the gateway is older) asks `<event-id id='XMPP-ID'/>` before it redacts.
A `<sent/>` naming our message sent from another device likewise makes its
event id an alias of the row the carbon made, so a peer's reaction or reply
naming that event finds it there. Each device applies its own take-back
when the gateway answers the `<redact/>`; the account's other devices learn
of it only when the gateway hands them our redaction.
## Forwards

Since 1.3.0. A forward into an encrypted room is what Element sends: the
content as it is, with no quote header ("Forwarded from ..." is not
Matrix's) and no `m.relates_to` -- an `m.text` of the original's words,
and a file as a media event of its own (Media, above: its bytes,
decrypted here when they came encrypted, encrypted under a fresh key and
uploaded anew; the original's words its caption). The XEP-0297 meaning
(who wrote it, when, its ids) stays on the device's own row; nothing of it
goes on the wire, so the account's other devices read the event as a
message of ours. A forward out of an encrypted room into an XMPP chat is
refused (a file's key rides in its mxc url).

## Locations

Since 1.3.0. A place in an encrypted room is Matrix's `m.location` inside
Megolm: `body` the device's text for it (the place's name, when it has
one, over its geo: URI), `geo_uri` an RFC 5870 `geo:LAT,LON;u=METRES` URI
and MSC3488's `org.matrix.msc3488.location` `{uri, description?}` (the
same URI, the place's name), with `m.relates_to` `m.in_reply_to` on a
reply. An `m.location` received is read from MSC3488's `uri` first, else
`geo_uri` (WGS84 only, `u=` the accuracy), and becomes the row an XMPP
peer's XEP-0080 `<geoloc/>` makes (its `description` the place's name);
one with no valid point is text naming its msgtype.

## Stickers

Since 1.3.0. A sticker in an encrypted room is Matrix's `m.sticker` event
inside Megolm (an event type, no msgtype): `body` the sticker's name,
`info` its `mimetype`, `size`, `w` and `h`, and its picture as an
EncryptedFile in `file`, encrypted and uploaded as a file's (Media, above;
the device takes the picture's bytes from where it holds them, or fetches
them from the sticker's url once). The pack stays ours: the row keeps it,
the event names none. An `m.sticker` received (its `file`, or a plain
`url`) becomes the row a XEP-0449 sticker makes, its picture the share, no
pack; one with no well-formed picture is text naming it.

## Calls

A 1:1 call with a Matrix user is the call module's call (XEP-0166 Jingle
with the backend's WebRTC media, the same states, methods and events), with
the Matrix VoIP module's room events (spec v1.19 "Voice over IP":
`m.call.invite`, `candidates`, `answer`, `select_answer`, `negotiate`,
`reject`, `hangup`, `sdp_stream_metadata_changed`, `version` `"1"`) as its
signalling in place of XEP-0353 and the Jingle iqs. Each event is a room
event of the DM, sent and received as any other: inside Megolm when the DM
is encrypted (the plaintext `{type: m.call.…, content, room_id}`), the
plain `<event type='m.call.…'>JSON</event>` otherwise, both ways (a
plain call event in a chat known encrypted is ignored); the
gateway stores nothing of a call and translates nothing. Both ends are
WebRTC, so the media runs between the two clients over the relays each
brought (ours from the XMPP server's XEP-0215 services, the Matrix peer's
from its homeserver).

The device's mapping: our call sends `m.call.invite` with the backend's
SDP offer as it is (`lifetime` the ring timeout, `invitee` the peer's MXID,
`sdp_stream_metadata` naming our stream), candidates batched in
`m.call.candidates` with the empty-candidate marker when gathering ends,
takes the first `m.call.answer` and names its party in
`m.call.select_answer`; a peer's invite rings (an invite older than its
lifetime by the server's stamp is a missed call that never rang; one
naming another `invitee`, or in a room, is ignored), its offer is the
session once the user accepts and the answer goes as `m.call.answer`;
`m.call.reject` is our decline, `m.call.hangup` carries `user_hangup`,
`user_busy`, `invite_timeout`, `ice_failed`, `ice_timeout`,
`user_media_failed` or `unknown_error` for the Jingle reason; a ring that
times out here sends nothing (the user's other devices keep ringing); a
`select_answer` naming another party, or another of our devices answering
in the DM, ends the ring as answered elsewhere; two invites crossing are
settled by the lesser call id, the loser's taken on the user's behalf.
Hold and mute go as `m.call.sdp_stream_metadata_changed` on our stream and
the peer's flags come back as its hold and mute; `m.call.negotiate` with
new ICE credentials is followed as an ICE restart where the backend can,
one that only turns the peer's lines `sendonly`/`inactive` is read as a
hold and not answered. The call id is our Jingle sid or the peer's
`call_id`; the party id is drawn per call. Not here: Element Call /
calls in rooms, DTMF, transfer, screen-sharing streams; MatrixRTC calls (Element Call, Element X) are [matrix-rtc-0.md](matrix-rtc-0.md)'s.

## Key backup

Since 1.3.0. Matrix's server-side key backup,
`m.megolm_backup.v1.curve25519-aes-sha2` (spec v1.19, "Server-side key
backups"): the account's inbound Megolm sessions, each exported at its first
known index and encrypted on the device to the backup's Curve25519 public
key, kept by the homeserver; a device that has the backup's private key
reads them back. The gateway proxies the homeserver's `/room_keys` API for
the account and stores nothing of its own; it never holds the private key.

All are iqs from the device to `G`, the child `<backup
xmlns='https://ns.another.im/matrix-e2e/0'>` holding one operation:

| iq | inside `<backup/>` | result `<backup/>` holds | homeserver | errors |
|---|---|---|---|---|
| get | `<version/>` | `<version id algorithm count etag>AUTH_DATA JSON</version>` | `GET /room_keys/version` | `item-not-found` (no backup) |
| set | `<version algorithm='m.megolm_backup.v1.curve25519-aes-sha2'>AUTH_DATA JSON</version>` | `<version id/>` | `POST /room_keys/version` | `not-acceptable` |
| set | `<delete version='V'/>` | nothing | `DELETE /room_keys/version/V` | `item-not-found` |
| set | `<keys version='V'>{"rooms": {ROOM: {"sessions": {SID: KeyBackupData}}}}</keys>` | `<keys version count etag/>` | `PUT /room_keys/keys?version=V` | `conflict` + `<wrong-version current='V2'/>` (M_WRONG_ROOM_KEYS_VERSION), `item-not-found`, `not-acceptable` + `<too-large/>` |
| get | `<keys version='V' room='!r' session='SID'? after='SID'?/>` | `<keys version more='0\|1'>{"rooms": {"!r": {"sessions": {...}}}}</keys>` | `GET /room_keys/keys/!r?version=V` or `.../!r/SID?version=V` | `item-not-found` (none) |

- The JSON is the spec's, as the homeserver has it: `auth_data` is
  `{"public_key": B64, "signatures": {...}}`, a KeyBackupData
  `{"first_message_index", "forwarded_count", "is_verified",
  "session_data": {"ciphertext", "ephemeral", "mac"}}`, the session_data's
  plaintext a BackupSessionData `{"algorithm": "m.megolm.v1.aes-sha2",
  "forwarding_curve25519_key_chain", "sender_key", "sender_claimed_keys":
  {"ed25519"}, "session_key"}`. `count` and `etag` are the homeserver's.
- A `<keys/>` get answers one room's sessions (or the one `session`) in
  the order of their session ids, at most 100 after `after`, with
  `more='1'` when there are more; the device asks again with `after` the
  last id it got. A put is at most 40000 bytes of JSON and 100 sessions
  (the to-device bound); the gateway refuses over 64 KiB.
- An error's `<text/>` is the gateway's words for the homeserver's error,
  which the device shows. A gateway without key backup answers every
  `<backup/>` `feature-not-implemented`: the device has no backup with that
  gateway until its next session and asks nothing more.

What the device does:

- **On by default** while `matrix_e2e_enabled` is on, as Element has it. A
  cross-signed device that finds no backup (`item-not-found`) once it has
  read the account's secrets list makes one: a fresh Curve25519 key, the
  version created with `auth_data` signed by the account's master key
  (`signatures.MXID."ed25519:MASTER"`), the private key sealed into the
  secrets item (above). A device never creates a version while the gateway
  has one whose key it does not hold, except on the user's
  `backup_enable`, and creates one unasked at most once a connection: a
  backup it made that is gone again waits for the next connection or
  `backup_enable`.
- **Uploading.** Every inbound Megolm session the device holds (our own
  outbound sessions' too) goes up once per version and again only when the
  device comes to hold it from an earlier index; then each new one as it
  is stored. A failed put waits 5 s, doubling to 10 min, reset only by a
  put that goes up; `conflict` or `item-not-found` asks the version again,
  at once the first time and after that wait on every repeat, and a version whose public key
  is not the key the device holds is not written to (the device waits for
  that backup's key).
- **Restoring.** A device that holds the key of the gateway's current
  version (sealed from a verified device of the account, or the recovery
  key the user typed) fetches every session of the rooms it knows, once per
  version, and asks the backup for the session of every placeholder that
  waits for its key (at most once per session per ten minutes). Each
  session_data is opened with the private key, its BackupSessionData taken
  as an `m.forwarded_room_key` is (the session's key must import to the
  session id it is filed under; a binding is never re-bound) and its
  placeholders are decrypted in place. Unlike a forward it is bound to no
  device (its claimed keys are kept, never matched to a device) and marked
  a backup's copy: the rows it opens name no sending device (sender_fp
  `backup`, flagged untrusted). It never replaces or downgrades a session
  that came over Olm or from a verified device's forward, and replaces
  another backup's copy only at a lower first index (the imported
  session's own, not the claimed `first_message_index`); any key that
  comes over Olm or from a verified device later replaces it. A device does
  not forward a backup's copy to its own devices (`m.room_key.withheld`
  `m.unavailable`): they restore it from the backup themselves. A session_data that does not open, or opens to anything else, is
  skipped.
- **The recovery key** is the spec's: base58 (Bitcoin's alphabet) of 0x8B
  0x01, the 32-byte private key and the XOR of those 34 bytes, written in
  groups of four (`EsTc LW2K ...`). The device shows it only when the user
  asks; a typed one is checked against the public key of the gateway's
  current version before it is kept and sealed.
- **Off.** The user's `backup_disable` deletes the version (`<delete/>`),
  forgets the key and seals `<backup state='off'/>`, so no device of the
  account makes a backup until `backup_enable`. A version whose create was
  answered after the backup was turned off (here, or by another device's
  sealed "off") is deleted at once and its key dropped: the off stands.
- The scheme's MAC is libolm's, computed over no ciphertext, and the spec
  has it so: a session_data is not authenticated, and anyone with the
  public key (the gateway, the homeserver) can write one. The session-id
  check keeps a planted session_data from opening another sender's events
  of a session the device holds. What a restore can vouch for: that a
  session's key opens the events filed under its id. What it cannot: who
  wrote them -- a session the gateway makes up, claiming any user's
  device keys, opens events it injects itself -- so a restored session is
  never taken as that device's, and its rows say so. The authenticated
  backups of MSC4048 are not followed.

## MUX Megolm channels

Since 1.3.0-rc7. The wire is the MUX component's `mux-megolm-0.md`
(`https://ns.another.im/mux-megolm/0`); this is the device's side
(`tacky/xmpp/modules/mux.tcl`, "Megolm channels"). A Megolm channel `C`
of a MUX room `R` is a Matrix room on the account's own gateway, made
and owned by the MUX service. Its live traffic is an ordinary encrypted
room's here, at its JID `M`; `C` keeps its place in `R`'s channel list,
the Matrix guests' iqs and an archive of `M`'s ciphertext.

- The device advertises `https://ns.another.im/mux-megolm/0` while it
  advertises this extension (`matrix.tcl:Advertise`).
- `M` is read only from `R`'s own space node (the channel's item,
  `<megolm jid room alias/>` beside its `<requires/>`) or `C`'s
  disco#info (`megolm#jid`), never from `M`. It must be a room JID at
  the gateway this device registered with (`matrix.tcl:OwnGateway`),
  of our own Matrix server (`#alias%server@G`, `!id%server@G`); else the
  channel is unsupported and its `requires` names the feature as missing
  (`mux.tcl:MegolmUsable`, `Missing`).
- `M` is joined (XEP-0045, the nick our user id without its `@`) once a
  MUX room we are a member of lists the channel: the room's native join,
  our own create of the room (from its answer on), or our standing read
  (the room's disco#info with our `<permissions/>`, or those alone, naming
  an affiliation) marks us one. Membership is the account's: a device
  that knows no standing in `R` (another device of ours joined it) and
  sees `R` list a usable Megolm channel asks `R`'s own `<permissions/>`,
  once a stream and again on a fresh stream; an affiliation makes it a
  member, none or outcast keeps it out (`MegolmAskStanding`). A refusal before the room's mirror
  invited us waits; the gateway's mediated invite from `M` (or from
  `!id%server@G`) is then taken up at once, with no request and no row
  (`TakeMegolmInvite`, `muc.tcl` before its own invitations). An invite
  from a room no such list names is muc's as ever; once `M` is joined,
  such an invite kept as a row before (it came first) goes. A fresh stream joins
  `M` again; leaving `R`, its end, or the channel's retraction leaves it.
- After each join the device reads `C`'s archive (XEP-0313 at `C`) after
  the last id it read. A result is kept only when its message is a
  groupchat from an occupant of `M` carrying an `<event/>`; its origin-id
  is set to the event's id, as the live row has it, so the live copy and
  the archive's are one row. What is kept goes through the room chat's
  own archive path: `decryptForwarded` opens it with every check of an
  archived event (the session's sender, the replay rule, the room).
- `M`'s chat row (`M?join`) carries `mux_room`, `mux_channel` and
  `mux_megolm`.

## Not here

Read receipts inside
encrypted rooms, thumbnails
the gateway would make (the original stands in), MatrixRTC ([matrix-rtc-0.md](matrix-rtc-0.md)). A new device reads history from before it
existed only when an older device of the account answers its key
requests or the account's key backup holds their sessions.
