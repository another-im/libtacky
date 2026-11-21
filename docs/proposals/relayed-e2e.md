# A relayed end-to-end layer (the roadmap's "structural split")

Status: **assessment, not started** (2026-11-02, for 1.2.0-beta1). The
roadmap asks to take the Telegram-specific pieces out of libtacky's secret
chats into a generic layer that any gateway's end-to-end protocol can use:
Telegram's secret chats today (`https://ns.another.im/mtproto-e2e/0`, and
`https://ns.another.im/mtproto-direct/0` between two XMPP devices), Signal next
(`https://ns.another.im/signal-e2e/0`, design and API stubs in 1.2.0), Matrix
beside them (`https://ns.another.im/matrix-e2e/0`, its own module). This file says
what is Telegram-specific today, what the generic layer would be, and what
it costs.

## What is Telegram-specific today

The engine is cleanly apart already: `tacky::xmpp::mtproto`
(tacky/xmpp/mtproto.tcl, 1,421 lines: the TL codec, the layer, sequence
numbers and Resend, re-keying, TTL actions) over `tacky::mtproto`
(tacky-mtproto/src/lib.rs: DH checks, AES-IGE, the KDF). It knows no
XMPP. The coupling is everywhere else:

- **The device module** `tacky_mtproto` (tacky/xmpp/modules/mtproto.tcl,
  3,132 lines) mixes three things: the courier protocol of each mode (the
  gateway's iqs: dh-config, request, accept, send/service, file, chats,
  resume, the offer and state pushes, the owner and `elsewhere`; the direct
  mode's request/accept/message/read/typing/end), the generic secret-chat
  plumbing (one queue per chat with one iq in flight and a held head,
  result-after-commit on every delivery, rows of their own, reads and
  typing, the self-destruct timers, retraction with history kept, the
  history moved to the archive on a flush, files encrypted to the
  account's XEP-0363 service and fetched when opened, the fingerprint and
  verify state), and Telegram's ids (chat id, access_hash, the file's
  id/access_hash/dc_id, random_id as the row's origin-id).
- **The chat kind and its JIDs.** `ChatEntry.kind` `mtproto` and
  `client privateChat` → `mtproto` (modules/client.tcl `privateChat`,
  `ToMtprotoChat`, which matches `*/e2e-*` and `*/mtproto-*`); the chat
  JIDs `<peer>@D/e2e-<id>` and `<contact>/mtproto-<n>`.
- **The `mtproto:` URLs** of files (`mtproto:<id>/<chat tag>/<name>`):
  file.tcl knows them by name in five places (FetchMtproto,
  OnMtprotoSource, OpenFile, KeepMtproto, the at-rest seal), and
  messagestore's attachment sweep matches `%mtproto:%`.
- **Storage**: the tables `mtproto_chat` (the engine's state blob, role,
  owner) and `mtproto_file` (Telegram's file reference, the key and iv,
  and since 1.2.0 the direct mode's ciphertext url), the ops
  `op_mtproto_chat_*` and `op_mtproto_file*`, the full-text triggers'
  `encryption NOT IN ('otr', 'mtproto')`, backup's and the chat sync's
  exclusions.
- **The wire API**: ChatEntry's `mtproto_capable`, `mtproto_direct_capable`,
  `mtproto_state`, `mtproto_owner`, `mtproto_ttl`, `mtproto_direct`,
  `mtproto_device`, `mtproto_verified`; the module `mtproto` (start,
  accept, decline, end, forget, clear_history, set_ttl, state, fingerprint,
  chats, devices, verify, pull) and its events `<Request>`, `<State>`,
  `<Error>`, `<Typing>`, `<Nudge>`, `<Screenshot>`; errorcodes
  `{MTPROTO REFUSED what}`, `{MTPROTO NOT_READY}`; the setting
  `mtproto_enabled`.
- **The nudge**: `<notice xmlns='https://ns.another.im/mtproto-e2e/0' chat/>` in a
  `<message>` for an offline device (client.tcl's message chain asks
  `mtproto OnMessage` first).
- **Shared modules that name it**: message.tcl (send, send_file,
  retry_upload, chat_state, mark_displayed, edit's refusal, the archive
  exclusion and claimsArchived), chatlist.tcl (the rows, capability flags,
  the elsewhere-owned filter), notify.tcl (no text in a notification),
  messagestore (the TTL timers, the mtproto_ttl and mtproto_screenshot
  notices), schedule (no scheduling in a secret chat), backup, chatsync.
  OTR (otr.tcl) runs the same rules through its own branches, so most of
  these places already read `in {otr mtproto}`.

## What a generic layer would be

Not a wire protocol. The three networks' courier protocols differ in kind
-- Telegram's secret chats have one owning device and a DH through the
gateway; Signal fans out to every device of the peer with pre-key bundles
and a service queue; Matrix carries room events in `<message>`s for every
device holding the room key -- and each is best specified against its
network (mtproto-e2e-0, signal-e2e-0, matrix-e2e-0). What is common is on
the device, and that is the layer:

- `tacky_relayed` (a client module, or a snit type each network's module
  delegates to), owning: the secret chat rows and their kind (one kind,
  `relayed`, with `network` `mtproto|signal|…`, or keep the per-network
  kinds behind one predicate `client privateChat` already is); the
  per-chat outbound queue with one in flight, a held head and the retry
  triggers (presence, sign-in, the minute's tick); the inbound rule (the
  rows and the engine's state committed in one transaction before the
  result); reads, typing and the TTL timers; retraction and flush with
  `preserve_history`; the history's exclusions (backup, sync, search,
  notification text, the archive); and the files: encrypt to the
  account's XEP-0363 service, a `relayed:<network>/<id>/<tag>/<name>` URL
  that file.tcl knows once, fetch on open, keep at rest as the mode says.
- An **engine interface** per network: `create/accept/established`,
  `seal`, `open`, `describe` (state, fingerprint picture), the refusals
  (what the network cannot carry: edits, reactions, …), the media mapping
  (the network's document to an attachment and back).
- A **courier binding** per network: the iqs of its namespace, mapping
  the layer's verbs (offer, accept, deliver, read, typing, end, file
  source) to its stanzas, and its addressing (which JID is a chat).
- Storage: `relayed_chat` and `relayed_file` keyed by
  `(account, network, chat)`, the engine's state an opaque blob, the file
  reference a network-defined blob beside the key, iv and source url; a
  migration that copies `mtproto_chat`/`mtproto_file` across.
- The wire: keep `mtproto *` and its ChatEntry fields as they are (a host
  may speak them), and give new networks their own module over the layer
  (`signal *` is reserved that way already). A generic `relayed *` module
  and `relayed_*` fields could come later, with the old names as
  aliases for one release.

## Effort and the call for 1.2.0-beta1

- The layer itself, carved out of modules/mtproto.tcl (about 1,200 of its
  3,132 lines are the generic plumbing): 2 days, with the mtproto suites
  (test_mtproto, test_mtproto_direct, test_mtproto_protocol, 135 cases)
  and both integration suites as the guard.
- Storage with the migration and its upgrade tests: 1 day.
- file.tcl, message.tcl, chatlist.tcl and the other shared modules moved
  from `mtproto` to the layer's predicate and URL scheme: 1 day.
- The wire left as it is: no host changes. Renaming the wire
  (`relayed_*`) would break every host that reads `mtproto_*` and needs a
  release of aliases.

About four to five days, more than the one day the brief allows, and it
moves code every 1.2 lane's merge touches (message.tcl, chatlist.tcl,
file.tcl), so it is **not started**. The right time is when the Signal
module gets its implementation: that is the second user of the layer and
shows which seams are real. Until then the Signal design keeps to the same
rules (iq only, result after commit, rows of its own, the exclusions), so
the layer can take both.
