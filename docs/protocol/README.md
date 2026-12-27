# libtacky's own protocol extensions

Every protocol extension of libtacky's own lives under `https://ns.another.im/*` (there
is no `urn:libtacky:` any more). Each one is specified in a file of this
directory, written from what the code sends and accepts, with the code's
`file:proc` for each rule. Where a spec and the code disagree, the code is
right and the spec is the bug. For people:
[out-of-standard.md](../out-of-standard.md) says in plain words what each is
for and what a client without it sees.

The rule (ROBOTS.md, Rules): a new `https://ns.another.im/` namespace, or a new version of
one, ships with its spec here and its row below in the same commit, and a
change to what one sends or accepts updates its spec in that commit too.
Work still on a branch adds its own specs when it lands.

**Status**: *Implemented* (on the wire today; its docs/features.md status in
brackets), *Legacy* (read, never written), *Removed* (neither written nor
read any more), *Reserved* (a namespace the API
names for a feature not implemented; nothing is sent), *Test-only* (spoken
only between the test suites and a test peer). **Since**: the first tag that
carried the feature. The prefixes changed three times with no migration (an older
prefix from v0.9.9-alpha3, `urn:libtacky:` from v0.9.9-alpha6, `urn:tacky:`
from v1.0.0-alpha7, `https://ns.another.im/` from v1.3.0-beta4, see
[the rename](#renamed-from-urntacky-on-2026-11-21-the-old-names-are-deprecated)); old names are not read.

## The seal and the account's synced state

All private PEP nodes of the account, sealed to its own devices.

| Namespace | Purpose | Status | Since | Spec |
|---|---|---|---|---|
| `https://ns.another.im/sealed/1` | XEP-0477 mechanism: an item encrypted to the account's own devices' seal keys and signed by the publishing device's OMEMO identity | Implemented (MOSTLY) | v1.0.0-alpha5 | [sealed-1.md](sealed-1.md) |
| `https://ns.another.im/sync/0` | The account's sync store: a host's key/value entries for its own devices (drafts, pinned messages, workspaces, preferences), 64 sealed buckets and a head, merged per key by a hybrid clock with tombstones; since 1.4.0 three tiers (`…/sync/0`, `…#verified`, `…#secret`) and libtacky's own lists in space `tacky` | Implemented (MOSTLY) | v1.3.0 | [sync-0.md](sync-0.md) |
| `https://ns.another.im/drafts-keys/0` | Each device's X25519 seal key, signed by its OMEMO identity | Implemented (MOSTLY) | v0.9.9-alpha3 | [drafts-keys-0.md](drafts-keys-0.md) |
| `https://ns.another.im/mute/0` | The per-chat notification policy (muted, mentions, until, back) | Superseded in 1.4.0 by sync/0 entries `mute/<chat>` (read once to move, its item then retracted) | v0.9.9-alpha3 | [mute-0.md](mute-0.md) |
| `https://ns.another.im/pins/0` | Pinned messages, per chat, for the account itself | Removed (since 1.3.0 the hosts' data in the sync store or shared items, [sync-0.md](sync-0.md); not carried over: each device deletes the old node once, unread) | v0.9.9-alpha6 | [pins-0.md](pins-0.md) |
| `https://ns.another.im/drafts/0` | A chat's unsent text, one sealed item per chat | Removed (since 1.3.0 the hosts' data in the sync store or shared items, [sync-0.md](sync-0.md); not carried over: each device deletes the old node once, unread) | v0.9.9-alpha3 | [drafts-0.md](drafts-0.md) |
| `https://ns.another.im/drafts/1` | The first sealed-draft envelope, before `sealed:1` | Removed (since v1.4.0 refused as any element but a `<sealed/>`; no tagged release wrote it) | v0.9.9-alpha3 | [drafts-1.md](drafts-1.md) |
| `https://ns.another.im/chatpins/0` | The chats pinned to the top of the chat list, in pin order | Superseded in v1.4.0 by the sync store's `chatpin/<chat>` (read once to move it) | v1.0.0-beta1 | [chatpins-0.md](chatpins-0.md) |
| `https://ns.another.im/chatlist-channels/0` | A MUX room's other channels shown as chat-list rows of their own, kept in the room's XEP-0402 bookmark extensions | Superseded in v1.4.0 by the sync store's `channels/<room>` (moved once, the element left in place unread) | v1.3.0-rc2 | [chatlist-channels-0.md](chatlist-channels-0.md) |
| `https://ns.another.im/chatstyle/0` | Each chat's style (wallpaper, accent, dim, blur, an encrypted picture on the upload service) and the account's default; a newer list replaces them whole | Removed (since 1.3.0 the hosts' data in the sync store or shared items, [sync-0.md](sync-0.md); not carried over: each device deletes the old node once, unread) | v1.3.0 | [chatstyle-0.md](chatstyle-0.md) |
| `https://ns.another.im/style-publish/0` | The account's "Publish appearance" switch, with its own stamp: the newest explicit flip wins | Removed (since 1.3.0 the hosts' data in the sync store or shared items, [sync-0.md](sync-0.md); not carried over: each device deletes the old node once, unread) | v1.3.0-rc7 | [style-publish-0.md](style-publish-0.md) |
| `https://ns.another.im/chatunread/0` | The chats marked unread, each with the moment it was marked; a newer list replaces the marks whole | Superseded in v1.4.0 by the sync store's `unread/<chat>` (read once to move it) | v1.2.4 | [chatunread-0.md](chatunread-0.md) |
| `https://ns.another.im/autofetch-senders/0` | The senders the user trusts for auto-download (a bare JID, or a room's occupant by its occupant id there); a newer list replaces them whole | Superseded (since v1.4.0 one `sender/…` entry each in the sync store's verified tier, [sync-0.md](sync-0.md) §7.4; the node read once per device to move it, never written) | v1.3.0-beta6 | [autofetch-senders-0.md](autofetch-senders-0.md) |
| `https://ns.another.im/stories-viewed/0` | The XEP-0501 stories the account viewed, each until its story expires; another device's list joined by union | Removed in 1.3.0, parked for 2.0 (tag `park/mls-1.4`, where stories-viewed-0.md is) | v1.3.0 | - |
| `https://ns.another.im/tags/0` | The installation's custom chat-list tags (display filters), on every account's node | Removed (since 1.3.0 the hosts' data in the sync store or shared items, [sync-0.md](sync-0.md); not carried over: each device deletes the old node once, unread) | v0.9.9-alpha6 | [tags-0.md](tags-0.md) |
| `https://ns.another.im/omemo-chats/0` | The per-chat OMEMO switch and mode; a newer list replaces all choices | Superseded in v1.4.0 by `omemo-chat/<jid>` in sync/0 (read once to move) | v1.0.0-beta4 | [omemo-chats-0.md](omemo-chats-0.md) |
| `https://ns.another.im/omemo-trust/0` | The user's OMEMO trust decisions, bound to fingerprints, merged per device | Superseded in v1.4.0 by `omemo-trust/<jid>/<device>` in sync/0 (read once to move) | v1.0.0-beta4 | [omemo-trust-0.md](omemo-trust-0.md) |

## OMEMO and Jingle

| Namespace | Purpose | Status | Since | Spec |
|---|---|---|---|---|
| `https://ns.another.im/omemo-link/0` | OMEMO verification carried by a device-link QR (`omemo`, `ofp`, `osec`) and an HMAC'd claim on a private node | Implemented (MOSTLY) | v1.0.0-beta7 | [omemo-link-0.md](omemo-link-0.md) |
| `https://ns.another.im/history/0` | The archive of one's own devices: a verified device of the account (since 1.4.0 with no further yes) is asked as the server's archive is (a XEP-0313 query for a range of a chat, messages by ids, the chats) for the OMEMO messages another device cannot read; the query sealed to the holder, the gzipped page to a one-time key of the query, both padded. Replaced history-transfer/0 and history-relay/0 | Implemented (MOSTLY) | v1.3.0 | [history-0.md](history-0.md) |
| `https://ns.another.im/verify/0` | Interactive verification of another device of the account: eight emoji over both pinned identity keys and two nonces (the initiator's committed first), confirmed on both devices; or a scanned code whose secret comes back as a MAC. Sealed iqs between the two full JIDs; a reminder of undecided own devices seen online | Implemented (MOSTLY) | v1.4.0 | [verify-0.md](verify-0.md) |
| `https://ns.another.im/mls/0` | MLS (RFC 9420) for a group chat's messages beside an ordinary XEP-0045 room | Removed in 1.3.0, parked for 2.0 (tag `park/mls-1.4`, where mls-0.md is) | v1.3.0-beta1 | - |
| `https://ns.another.im/mls/1` | MLS in a MUX text channel, the channel's service as Delivery Service | Removed in 1.3.0, parked for 2.0 (tag `park/mls-1.4`, where mls-1.md is) | v1.3.0-rc1 | - |
| `https://ns.another.im/jingle/jet-omemo/2` | XEP-0391 envelope: the JET transport secret inside an OMEMO 2 / XEP-0420 envelope | Implemented (MOSTLY) | v1.1.0-beta1 | [jingle-jet-omemo-2.md](jingle-jet-omemo-2.md), full text [../proposals/jet-omemo-2.md](../proposals/jet-omemo-2.md) |
| `https://ns.another.im/jingle/dtls-omemo/0` | Disco feature: a file transfer's data-channel DTLS fingerprints are sealed with OMEMO | Implemented (MOSTLY) | v1.1.0-beta1 | [jingle-dtls-omemo-0.md](jingle-dtls-omemo-0.md) |
| `https://ns.another.im/jingle/sas-commit/0` | A call's SAS commitment: the caller's hash of a nonce and its DTLS fingerprint in its propose, the callee's nonce and fingerprint in its proceed, the caller's nonce revealed in its session-initiate, each side's certificate made before its pc; the code then eight emoji over both nonces and every fingerprint | Implemented | v1.3.5 | [jingle-sas-commit-0.md](jingle-sas-commit-0.md) |
| `https://ns.another.im/jingle/two-videos/0` | Disco feature: a call takes the peer's shared screen as a second video beside its camera's (a content-add with XEP-0507's slides), and shows both | Implemented | v1.5.0 | [jingle-two-videos-0.md](jingle-two-videos-0.md) |
| `https://ns.another.im/p2p/0` | Session-id marker on an older build's direct-file announcement | Removed (unwritten since v1.1.0-beta1, unread since v1.4.0: an unknown element) | v0.9.9-alpha3 | [p2p-0.md](p2p-0.md) |
| `https://ns.another.im/jingle/gateway-sas/0` | A gateway's call SAS: the emoji the other network shows for a bridged call's key, in a Jingle session-info, taken only from a gateway's user | Implemented (read) | v1.1.15 | [jingle-gateway-sas-0.md](jingle-gateway-sas-0.md) |

## Messages

| Namespace | Purpose | Status | Since | Spec |
|---|---|---|---|---|
| `https://ns.another.im/webxdc/0` | The page of a WebXDC app (XEP-0491) that an update's info opens: `<href/>` in the update's `<x/>` | Implemented | v1.5 | [webxdc-0.md](webxdc-0.md) |
| `https://ns.another.im/otr/0` | Disco feature: this device takes OTR v3 secret chats (XEP-0364); the fallback is OTR's v3 whitespace tag, or the query | Removed in v1.4.0 (neither advertised nor read): XEP-0378's `urn:xmpp:otr:0` says the same | v1.2.0 | [otr-0.md](otr-0.md) |
| `https://ns.another.im/pin/0` | A message pinned for everyone in a chat: a 1:1 contact with a mutual subscription, a room's moderators, admins and owners; with a fallback body | Implemented (MOSTLY) | v1.2.3 | [pin-0.md](pin-0.md) |
| `https://ns.another.im/hints/0` | Notification hints, one namespace (since 1.4.0) for `<silent/>` (deliver quietly), `<no-push/>` (no push for it) beside any encryption, and a server's `#sealed-signals` disco feature; replaces silent/0, push-hint/0 and push/sealed-signals/0; written as a XEP-0334 extension | Implemented | v1.4.0 | [hints-0.md](hints-0.md) |
| `https://ns.another.im/silent/0` | A marker on a message: deliver it quietly (no sound, no banner); read beside XEP-0334's proposed `<no-notify/>` | Superseded in v1.4.0 by hints/0 ([hints-0.md](hints-0.md)): read and advertised, never written; removed in the release after 1.4.0 | v1.1.4 | [silent-0.md](silent-0.md) |
| `https://ns.another.im/animation/0` | A hint in a XEP-0446 `<file/>`: the video (or GIF) is an animation, drawn playing, muted and looping (a Telegram GIF through a gateway) | Implemented (read and written) | v1.1.15 | [animation-0.md](animation-0.md) |
| `https://ns.another.im/schedule/0` | Scheduled messages: submit, list, change, cancel and send now at a scheduler (the user's server, or the gateway that serves the chat), headlines of each change, the release matched by origin-id | Removed in 1.4.0 (scheduled sending dropped) | v1.1.4 | [schedule-0.md](schedule-0.md) |
| `https://ns.another.im/contact/0` | A contact card in a message: a JID, a name and phones, with a readable fallback body | Implemented | v1.1.5 | [contact-0.md](contact-0.md) |
| `https://ns.another.im/poll/0` | Polls (v1.1.5 to v1.1.21): superseded by ProcessOne's `urn:fluux:poll:0`, which libtacky speaks since v1.2.0 ([poll-fluux-0.md](poll-fluux-0.md)) | Removed | v1.1.5 | [poll-0.md](poll-0.md) |
| `https://ns.another.im/live-location/0` | A location that moves for a while: corrections of one XEP-0080 message, then stopped | Implemented (read only) | v1.1.5 | [live-location-0.md](live-location-0.md) |
| `https://ns.another.im/service/0` | A network's service action in a chat (a pin, a timer, a screenshot, ...), shown as a notice | Implemented (read only) | v1.1.5 | [service-0.md](service-0.md) |
| `https://ns.another.im/spans/0` | Hidden links and spoilers over a message's text, with a fallback range | Implemented (read only) | v1.1.5 | [spans-0.md](spans-0.md) |
| `https://ns.another.im/push/register/0` | The XEP-0357 `secret` for a push through a public App Server of ours (push.another.im) from an account on another server: an ad-hoc command, then the enable's publish-options | Implemented (the client side) | v1.2.17 | [push-register-0.md](push-register-0.md) |
| `https://ns.another.im/push-hint/0` | `<no-push/>` beside an album's sources or an encrypted caption (before v1.2.0 also a vote or a poll's results): the push service skips it | Superseded in v1.4.0 by hints/0 ([hints-0.md](hints-0.md)): read, never written; removed in the release after 1.4.0 | v1.1.5 | [push-hint-0.md](push-hint-0.md) |
| `https://ns.another.im/push/sealed-signals/0` | A server's disco#info feature: its push service tells a sealed receipt, marker or reaction from a message, so a 1:1 OMEMO 2 chat's receipts and markers may go sealed (its reactions go sealed without asking, since 1.5.0) | Superseded in v1.4.0 by hints/0#sealed-signals ([hints-0.md](hints-0.md)): accepted beside it; removed in the release after 1.4.0 | v1.2.4 | [push-sealed-signals-0.md](push-sealed-signals-0.md) |

## Gateways

| Namespace | Purpose | Status | Since | Spec |
|---|---|---|---|---|
| `https://ns.another.im/folders/0` | A chat's groups as the other network's folders: a room's groups in its XEP-0402 bookmark extensions (a room with no bookmark's, an MLS channel's, in a sealed private list of the account's, since v1.4.0 the sync store's `folders/<room>`), and the user's change of a gateway's contact's or room's groups told to the gateway by iq | Implemented | v1.3.0 | [folders-0.md](folders-0.md) |
| `https://ns.another.im/mtproto/1` | Version 1: each secret chat a bare JID of its own at the gateway, `<peer>+e2e-<C>@D`, its nudge, presence and vCard from it; the iqs of version 0. Since v1.4.0 also a bot's web apps: `<webapps/>` marking XEP-0439 buttons that open a page, `<webapp-open/>` answered by `<webapp url session …/>` (the url a bearer secret), `<webapp-keep/>`, `<webapp-data/>` | Implemented (the device side) | v1.3.0 | [mtproto-1.md](mtproto-1.md) |
| `https://ns.another.im/mtproto-e2e/0` | Telegram secret chats relayed by a gateway: the DH halves and MTProto 2.0 ciphertext between Telegram and the one device that owns a chat, iq by iq; the offline nudge; files by XEP-0363 | Superseded by /1 (its iqs kept) | v1.1.3 | [mtproto-e2e-0.md](mtproto-e2e-0.md) |
| `https://ns.another.im/mtproto-direct/0` | Telegram-style secret chats between two XMPP devices: the DH halves (fixed group) and MTProto 2.0 ciphertext iq by iq between the two full JIDs, no gateway; experimental | Parked to 2.0 (tag park/mls-1.4) | v1.2.0 | [mtproto-direct-0.md](mtproto-direct-0.md) |
| `https://ns.another.im/megolm/0` | Olm and Megolm over XMPP, with no gateway needed: the user id fixed by the JID and the device id computed from the resource and the Ed25519 key, device and cross-signing keys as Matrix's signed JSON in one open PEP node, to-device messages as messages to the bare JID, one-time keys by the claim service (`#claim`, a pool node: the server, or a service its disco#items lists), a live claim or the fallback key, a 1:1 chat, a members-only non-anonymous room or a MUX channel (a channel mode) as a Megolm room, rotation on leave and no history for newcomers, one trust decision across SAS, cross-signing and a binding to the OMEMO device, a MUX voice call's frame keys; a Matrix gateway reduced to a translator of the same payloads (room events, `<sent/>`, room iqs, media, the key backup, `#calls`); the account's cross-signing seeds in the sync store's secret tier, verified users in its verified tier (since 1.4.0; before, sealed on `https://ns.another.im/matrix-secrets/0` and `https://ns.another.im/matrix-verified/0`, now read once to move them in) | Implemented (MOSTLY) | v1.3.0 | [megolm-0.md](megolm-0.md) |
| `https://ns.another.im/matrix-e2e/0` | Matrix end-to-end encryption through a gateway: device registration and keys by iq, the gateway's per-device queue (to-device, device-list changes, key counts), Megolm room events on messages, redactions, 1:1 calls as the Matrix VoIP events (the gateway advertising `https://ns.another.im/matrix-e2e/0#calls`); the account's cross-signing seeds (and, since 1.3.0, the key backup's key) sealed on `https://ns.another.im/matrix-secrets/0`, verified users on `https://ns.another.im/matrix-verified/0`; since 1.3.0 the account's Megolm sessions in the homeserver's key backup through `<backup/>` iqs | Retired (since 1.3.0-rc9 neither spoken nor read; replaced by megolm/0, its §11) | v1.2.0 | [matrix-e2e-0.md](matrix-e2e-0.md) |
| `https://ns.another.im/mux-megolm/0` | A MUX channel that was a Matrix room on the account's own gateway (1.3 betas) | Removed in 1.3.0 (megolm/0 replaces it) | v1.3.0-rc7 | - |
| `https://ns.another.im/matrix-rtc/0` | MatrixRTC calls through a Matrix gateway (MSC4143, generations A and B): membership, slot and ring events of a room sent by iq (state keys checked, sticky and delayed events, the delayed leave as a dead man's switch) and forwarded on messages, the room's call state read by iq, the gateway's foci, OpenID tokens for lk-jwt-service and MSC4195 tokens; media keys ride megolm/0's Olm to-device (matrix-e2e/0's before 1.3.0) | Implemented (the device side, WIP) | v1.3.0 | [matrix-rtc-0.md](matrix-rtc-0.md) |
| `https://ns.another.im/mail/0` | Delta Chat through the domain's mail gateway: the device the Delta Chat client (chatmail MIME, OpenPGP, Autocrypt, SecureJoin), the gateway a courier | Implemented (the device side, off by default) | v1.5.0-rc1 | [mail-0.md](mail-0.md) |
| `https://ns.another.im/room/1` | A gateway room's kind on the other network (group, supergroup, forum, channel, gigagroup) in a XEP-0128 form of its disco#info | Implemented (read only) | v1.2.0-beta5 | [room-1.md](room-1.md) |

## Presence, services and files

| Namespace | Purpose | Status | Since | Spec |
|---|---|---|---|---|
| `https://ns.another.im/shared/0` | A host's values shown to others (a profile style, a cover), one PEP node per audience (open, presence, roster groups, whitelist) with the bytes in `#data` | Implemented (MOSTLY) | v1.3.0 | [sync-0.md](sync-0.md) |
| `https://ns.another.im/cover/0` | The profile cover: a wide picture behind the avatar and name, in a data and a metadata PEP node as XEP-0084 has an avatar, contacts told by `+notify` | Removed (since 1.3.0 the hosts' data in the sync store or shared items, [sync-0.md](sync-0.md); not carried over: each device deletes the old node once, unread) | v1.3.0-rc2 | [cover-0.md](cover-0.md) |
| `https://ns.another.im/profile-style/0` | The profile's look: the avatar's shape and ring, an accent, a wallpaper (its bytes in a data node as XEP-0084's); public or only for the account's own devices | Removed (since 1.3.0 the hosts' data in the sync store or shared items, [sync-0.md](sync-0.md); not carried over: each device deletes the old node once, unread) | v1.3.0 | [profile-style-0.md](profile-style-0.md) |
| `https://ns.another.im/pep-expiry/0` | `<expires at/>` inside a XEP-0107 mood or XEP-0108 activity: a status that ends by itself | Implemented (MOSTLY) | v1.1.0-beta1 | [pep-expiry-0.md](pep-expiry-0.md) |
| `https://ns.another.im/directory/0` | Listing oneself in a people directory (name, phone, personal code); the search is XEP-0055 | Removed: the service left libtacky in 1.3.0, the client's listing in 1.4.0 (the people directory is no longer part of the product); never sent or read | v1.1.0-beta1 | none (directory-0.md deleted in 1.4.0; see git history) |
| `https://ns.another.im/pie/0` | Client data inside a XEP-0227 portable backup, and the sealed backup file | Implemented (MOSTLY) | v0.9.9-alpha3 | [pie-0.md](pie-0.md) |
| `https://ns.another.im/client-access/0` | A XEP-0494 client's sessions (resource, address, online or hibernated, since), push registrations and last address, from anotherim-server's mod_client_access | Implemented, client side (MOSTLY, under XEP-0494) | v1.1.8 | [client-access-0.md](client-access-0.md) |
| `https://ns.another.im/mux/0` | MUX rooms and channels: creation, update, destruction, the native join and leave, subscriptions, participants, summary, the space node's channel extension, invite extensions and preview (module `mux`) | Implemented, client side (WIP) | v1.3.0 | the MUX service's own docs/protocol/mux-0.md (the service defines it; not copied here) |
| `https://ns.another.im/mux/clear/0` | A MUX text channel that is not end-to-end encrypted: a mode named in the channel's `requires` (alone there), chosen when the channel is made; the first mode seen is kept per channel JID on the device and never weakened (module `mux`) | Implemented, client side | v1.5.0-beta1 | the MUX service's own docs/protocol/mux-0.md, section 6.3 |
| `https://ns.another.im/mux/perm/0` | A MUX room's permissions: the catalogue, a member's own permissions, a channel's overwrites (module `mux`) | Implemented, client side (WIP) | v1.3.0 | the MUX service's docs/protocol/mux-perm-0.md |
| `https://ns.another.im/mux/pubsub-node-bookmark/0` | A feed channel's `<pubsub-node jid node/>` bookmark in a MUX room's space node (`urn:xmpp:spaces:0`), beside XEP-0402's `<conference/>` of its text and voice channels; renamed from `urn:xmpp:pubsub-node-bookmark:0`, a name of ours in the XSF's space, which is not read any more (module `mux`) | Implemented, client side (WIP) | Unreleased | the MUX service's docs/protocol/mux-0.md |
| `https://ns.another.im/mux/policy/0` | A MUX service's creation policy form, read by `mux services` | Implemented, client side (WIP) | v1.3.0 | the MUX service's docs/protocol/mux-policy-0.md |
| `https://ns.another.im/mux/voice/0` | A MUX voice channel: its `#info` form, the `<join/>` token for its LiveKit SFU, the occupancy node `#participants`, `<state/>`, `<moderate/>`, `<leave/>`, the `<moved/>` notice, XEP-0482's `<voice/>` invite child and (since 1.3.0-rc7) the pairwise frame keys: `<key pub/>` in `<join/>` and the item, `<keys/>` (module `muxvoice`, groupcall's verbs on the channel) | Implemented, client side (WIP) | v1.3.0-beta6 | the MUX service's docs/protocol/mux-voice-0.md |
| `https://ns.another.im/mux-voice-omemo/0` | A pairwise MUX voice call's X25519 key bound to its owner's OMEMO identity in a channel whose members see each other's JIDs: a signature by the OMEMO device sealed after each frame key, so a trusted OMEMO identity authenticates the call without the code; no element on the wire (an identifier inside the sealed key) | Implemented, client side (WIP) | v1.3.0 | [mux-voice-omemo-0.md](mux-voice-omemo-0.md) |
| `https://ns.another.im/pow/0` | A SHA-256 proof of work a server asks before an anonymous (guest) session, answered in the ANONYMOUS trace | Implemented (the client side) | v1.3.0-rc1 | [pow-0.md](pow-0.md) |

## Test-only

| Namespace | Purpose | Status | Since | Spec |
|---|---|---|---|---|
| `https://ns.another.im/relay/0` | Commands to the stream core's test relay on loopback | Test-only | v1.0.0-alpha6 | [relay-0.md](relay-0.md) |

`https://ns.another.im/test/*` names exist only inside test suites and have no spec.

## Renamed from urn:tacky:* on 2026-11-21 (the old names are deprecated)

**`urn:tacky:*` is deprecated.** Nothing of ours sends or reads it since
v1.3.0-beta4; the server side (apushd, the ejabberd modules) still accepts
the old names beside the new ones for the clients that have not moved, and
drops them in one of the next releases (the user's ruling, 2026-11-21).

`urn:tacky` is not a registered URN namespace, so from v1.3.0-beta4 every
name of ours is a URI under a domain we hold: `urn:tacky:A:B:n` became
`https://ns.another.im/A/B/n`, a `#fragment` stays
(`https://ns.another.im/matrix-e2e/0#calls`), and a prefix test on
`urn:tacky:` tests `https://ns.another.im/`. The switch is hard, with no
dual read and no aliases: a peer or a private PEP node still on the old
names (a 1.2 device's drafts, pins, mutes, OMEMO lists) is not read, and
not deleted either: 1.2 devices of the account may still use it. The spec
files keep their names (`pin-0.md`). The rename table shared by every
project of ours is `/data/another-im/ns-rename-2026-11-21.tsv` in the
workspace; libtacky's names:

| Old | New |
|---|---|
| `urn:tacky:animation:0` | `https://ns.another.im/animation/0` |
| `urn:tacky:autofetch:0` | `https://ns.another.im/autofetch/0` |
| `urn:tacky:callinbox:0` | `https://ns.another.im/callinbox/0` |
| `urn:tacky:chatpins:0` | `https://ns.another.im/chatpins/0` |
| `urn:tacky:chatstyle:0` | `https://ns.another.im/chatstyle/0` |
| `urn:tacky:chatunread:0` | `https://ns.another.im/chatunread/0` |
| `urn:tacky:client-access:0` | `https://ns.another.im/client-access/0` |
| `urn:tacky:contact:0` | `https://ns.another.im/contact/0` |
| `urn:tacky:dice:0` | `https://ns.another.im/dice/0` |
| `urn:tacky:directory:0` | `https://ns.another.im/directory/0` |
| `urn:tacky:drafts:0` | `https://ns.another.im/drafts/0` |
| `urn:tacky:drafts:1` | `https://ns.another.im/drafts/1` |
| `urn:tacky:drafts-keys:0` | `https://ns.another.im/drafts-keys/0` |
| `urn:tacky:history-relay:0` | `https://ns.another.im/history-relay/0` (retired in 1.3.0: [history-0.md](history-0.md)) |
| `urn:tacky:history-transfer:0` | `https://ns.another.im/history-transfer/0` (retired in 1.3.0: [history-0.md](history-0.md)) |
| `urn:tacky:jingle:dtls-omemo:0` | `https://ns.another.im/jingle/dtls-omemo/0` |
| `urn:tacky:jingle:gateway-sas:0` | `https://ns.another.im/jingle/gateway-sas/0` |
| `urn:tacky:jingle:jet-omemo:2` | `https://ns.another.im/jingle/jet-omemo/2` |
| `urn:tacky:live-location:0` | `https://ns.another.im/live-location/0` |
| `urn:tacky:mail:0` | `https://ns.another.im/mail/0` |
| `urn:tacky:matrix-e2e:0` | `https://ns.another.im/matrix-e2e/0` |
| `urn:tacky:matrix-rtc:0` | `https://ns.another.im/matrix-rtc/0` |
| `urn:tacky:matrix-secrets:0` | `https://ns.another.im/matrix-secrets/0` |
| `urn:tacky:matrix-verified:0` | `https://ns.another.im/matrix-verified/0` |
| `urn:tacky:mls:0` | `https://ns.another.im/mls/0` |
| `urn:tacky:mtproto-direct:0` | `https://ns.another.im/mtproto-direct/0` |
| `urn:tacky:mtproto-e2e:0` | `https://ns.another.im/mtproto-e2e/0` |
| `urn:tacky:mute:0` | `https://ns.another.im/mute/0` |
| `urn:tacky:omemo-chats:0` | `https://ns.another.im/omemo-chats/0` |
| `urn:tacky:omemo-link:0` | `https://ns.another.im/omemo-link/0` |
| `urn:tacky:omemo-trust:0` | `https://ns.another.im/omemo-trust/0` |
| `urn:tacky:openpgp-secret:0` | `https://ns.another.im/openpgp-secret/0` |
| `urn:tacky:otr:0` | `https://ns.another.im/otr/0` |
| `urn:tacky:p2p:0` | `https://ns.another.im/p2p/0` |
| `urn:tacky:pep-expiry:0` | `https://ns.another.im/pep-expiry/0` |
| `urn:tacky:pie:0` | `https://ns.another.im/pie/0` |
| `urn:tacky:pin:0` | `https://ns.another.im/pin/0` |
| `urn:tacky:pins:0` | `https://ns.another.im/pins/0` |
| `urn:tacky:poll:0` | `https://ns.another.im/poll/0` |
| `urn:tacky:push` | `https://ns.another.im/push` |
| `urn:tacky:push:fcm:0` | `https://ns.another.im/push/fcm/0` |
| `urn:tacky:push-hint:0` | `https://ns.another.im/push-hint/0` |
| `urn:tacky:push:register:0` | `https://ns.another.im/push/register/0` |
| `urn:tacky:push:sealed-signals:0` | `https://ns.another.im/push/sealed-signals/0` |
| `urn:tacky:push:webpush:0` | `https://ns.another.im/push/webpush/0` |
| `urn:tacky:refused:0` | `https://ns.another.im/refused/0` |
| `urn:tacky:relay:0` | `https://ns.another.im/relay/0` |
| `urn:tacky:room:1` | `https://ns.another.im/room/1` |
| `urn:tacky:schedule:0` | `https://ns.another.im/schedule/0` |
| `urn:tacky:sealed:1` | `https://ns.another.im/sealed/1` |
| `urn:tacky:service:0` | `https://ns.another.im/service/0` |
| `urn:tacky:silent:0` | `https://ns.another.im/silent/0` |
| `urn:tacky:spans:0` | `https://ns.another.im/spans/0` |
| `urn:tacky:stories-viewed:0` | `https://ns.another.im/stories-viewed/0` |
| `urn:tacky:tags:0` | `https://ns.another.im/tags/0` |
| `urn:tacky:test:deep` | `https://ns.another.im/test/deep` |
| `urn:tacky:test:greet` | `https://ns.another.im/test/greet` |
| `urn:tacky:test:who` | `https://ns.another.im/test/who` |
| `urn:tacky:test:*` | `https://ns.another.im/test/*` |
