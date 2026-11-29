# https://ns.another.im/mtproto/1 — a Telegram secret chat is its own contact

Status: Implemented (since 1.3.0, after 1.3.0-rc7). Replaces version 0 (mtproto-e2e-0.md),
whose iqs, items, files, queues, errors and security stay exactly as they
are: this version changes the addresses, the nudge and what the gateway
says about a chat as an XMPP entity. Code: `tacky/xmpp/modules/mtproto.tcl`.

Version 0 made a secret chat a resource of the contact, `<peer>@D/e2e-<C>`,
and nudged from the contact's bare JID. Everything an XMPP server and an
ordinary client key by bare JID (a push, a notification, a read state, the
archive, a block, a name) then took the secret chat for the plain chat with
the person. In version 1 the secret chat has a bare JID of its own, so
every one of those is the secret chat's by itself, with no knowledge of
this extension anywhere but in the device that owns the chat.

The namespace names no Telegram layer: the layer is agreed end to end
inside the chat (decryptedMessageActionNotifyLayer; a device announces
144, takes 46 until the peer says, `tacky/xmpp/mtproto.tcl`), never by
the gateway or by disco. Version 0's namespace was `mtproto-e2e/0`; this
one is `https://ns.another.im/mtproto/1` (the user's ruling of
2026-11-29), its iqs, items and files version 0's under the new name.

## The chat's JID

    <peer>+e2e-<C>@D

`<peer>@D` the contact (a transport's user), `C` Telegram's int32 chat id
in decimal (a leading `-` for a negative one, no leading zeros). The
localpart is the peer's localpart, `+e2e-`, the id: valid under RFC 7622,
stable (neither part ever changes) and reversible (split at the last
`+e2e-`; mtproto.tcl `ChatJid`, `ParseChat`). It is a bare JID; nothing
of the chat uses a resource.

Every stanza of a chat is from or to that JID: the gateway's iqs come from
it, the device's iqs go to it, the nudge, the presence, the vCard and the
disco#info are its. What precedes a chat goes where it did: `dh-config`,
`chats` and `resume` to D, `request` to `<peer>@D` (its result names `C`,
hence the JID). `<chats/>` lists `id` and `peer` as before; a device that
did not make the chat learns its JID from them, from an `<offer>`'s sender
or from a nudge's.

A gateway answers a message to the chat's JID that carries a body with an
error (`not-acceptable`, a text saying the chat is end-to-end encrypted
and is read on the device that owns it), never relaying it: a client that
knows nothing of this extension cannot put anything in the clear.

## Discovery

- D, every `<peer>@D` (and so its XEP-0115 caps) and every chat JID
  advertise `https://ns.another.im/mtproto/1` in disco#info. A chat
  JID's identity is `client/pc`, its features this namespace and
  vcard-temp.
- A device offers a secret chat with a contact under the rule of version
  0 (a transport's user whose caps or domain carry the feature, now /1).
- The device advertises /1 in its caps while `mtproto_enabled` is not 0;
  a gateway offers a chat and delivers items only to a device whose caps
  carry /1.

## The chat as a contact

Not in the roster: a gateway adds no item (that needs a roster privilege
and would put every chat, ended ones too, in every client's contact
list). Servers' and clients' stranger rules let it through all the same,
as any user of a subscribed transport (mod_block_strangers'
allow_transports, libtacky's `message IsStranger`, roster `transportUser`).

- Name and avatar: vcard-temp of the chat JID answers the peer's card
  with `FN` "🔒 <the peer's name>" (and the peer's `PHOTO`); the nudge
  carries the same name as XEP-0172 `<nick/>`.
- Presence: while a chat is offered, waiting or ready, the gateway sends
  the peer's presence (show, status, XEP-0319 idle; no caps) from the
  chat's JID to the user's bare JID whenever it sends the peer's, and an
  unavailable presence once the chat ends. Directed presence: no
  subscription.

## The nudge

When an item is queued for an owner that is offline (and for an offer no
device is online for), the gateway sends once per chat, until the next
acknowledgement, an ordinary message:

    <message type='chat' from='<peer>+e2e-<C>@D' to='<user bare>'>
      <body>New message in your Telegram secret chat</body>
      <nick xmlns='http://jabber.org/protocol/nick'>🔒 Name</nick>
      <notice xmlns='https://ns.another.im/mtproto/1'/>
      <store xmlns='urn:xmpp:hints'/>
    </message>

Its id means nothing. It is archived and pushed (XEP-0357) like any
message, under the secret chat's JID: a push names the secret chat, a tap
opens it, its unread count and read state are the secret chat's. A client
without this extension shows the bodies in a chat of their own, "🔒 Name".
libtacky turns a nudge into `mtproto <Nudge> -chat JID` and no row, live
or archived (`OnMessage`, `claimsArchived`), for a non-groupchat message of
a transport's user whose JID is a chat JID.

## Archive, carbons, blocking, ending

- MAM: only the nudges (iqs are never archived); under the chat JID.
  Carbons: the nudge goes to the bare JID, every resource has it.
- Blocking the chat's JID (XEP-0191) stops everything of it at the user's
  server, the gateway's iqs too: they fail as for a device away, the
  gateway keeps the items (nudges are blocked as well) until the block is
  lifted. Ending is `discard`, not a block.
- Blocking the person (`<peer>@D`) is the gateway's ordinary block of the
  Telegram user; Telegram refuses that user's new secret chats. A chat
  already there is blocked by its own JID.
- Discarding: as version 0. The chat JID stays a valid address of its
  history (nudges in the archive); iqs to an ended chat answer
  `item-not-found`.

## From version 0

A clean switch, no transition period:

- The gateway speaks /1 only; the gateway's store keys chats by `C` and
  account, so nothing there moves. A device still on /0 is offered and
  delivered nothing; its items stay queued until it runs a version that
  speaks /1 (same resource, same owner), then come as usual.
- libtacky renames its rows whenever the store opens with a version 0
  chat in it (storage.tcl `MigrateMtprotoJids`, no mark: a failed rename
  is tried again, a chat an older build made since is renamed too): every
  key `<peer>@D/e2e-<C>` of `mtproto_chat`, `mtproto_file`, the messages and
  every chat-keyed table and module state becomes `<peer>+e2e-<C>@D`, by
  the same machinery that prepares JIDs (`MigrateJids`). A file's
  `mtproto:` url keeps the chat tag it was made with (urls are looked up,
  never recomputed). A chat still under its old key when the module reads
  the store is renamed then, or the chats are not loaded and the gateway's
  iqs are answered `service-unavailable` (retried), never `<not-owner/>`.
- Nothing goes in clear to an old address: `<peer>@D/e2e-<C>` of a
  transport's user is still claimed as a secret chat's (a message with
  content refused, a marker dropped), and the gateway bounces a message
  to a resource `e2e-*` as it does one to a chat's JID.
- Old nudges in the archive (`<notice xmlns='…/0' chat='C'/>` from
  `<peer>@D`) are still claimed: no row in the contact's chat.

## What other clients see

A contact "🔒 Name" at the gateway with the peer's avatar and presence,
whose messages are the nudges, pushed and counted apart from the person;
writing to it is refused with a text. Nothing else of the chat.
