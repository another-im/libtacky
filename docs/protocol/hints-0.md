# Notification hints (`https://ns.another.im/hints/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/hints/0` (the `<silent/>`, `<no-push/>` and `<mention/>` elements on a `<message/>`; the disco features `https://ns.another.im/hints/0` and `https://ns.another.im/hints/0#sealed-signals`) |
| **Status** | Implemented (written and read by libtacky; read and named by anotherim-server's `mod_apush`) |
| **Since** | v1.4.0 (replaces [silent-0.md](silent-0.md), [push-hint-0.md](push-hint-0.md) and [push-sealed-signals-0.md](push-sealed-signals-0.md)) |
| **Code** | `tacky/xmpp/messages/message/content/silent.tcl` (`SilentEl`, `IsSilent`), `tacky/xmpp/messages/message.tcl` (`OLD_HINTS`), `tacky/xmpp/messages/message/sealedsignals.tcl` (`OnServerInfo`), the album sources' `<no-push/>`), `tacky/xmpp/messages/content.tcl` (`content::no_push_node`, `content::mention_sign`), `tacky/xmpp/encryption/otr/otr.tcl` (`Wire`), `tacky/xmpp/encryption/omemo/outside.tcl` (`SERVER_SIDE`), `tacky/xmpp/notify/lockedinbox.tcl` (`<Sealed>`'s `silent`) |
| **Disco feature** | `https://ns.another.im/hints/0`: a client or gateway that reads `<silent/>` (`message.tcl` constructor). `https://ns.another.im/hints/0#sealed-signals`: a server whose push service tells a sealed signal from a message (§4.3) |
| **Depends on** | XEP-0334 (the hints it extends), XEP-0357 (the push), XEP-0384 and XEP-0420 (the sealed signals) |

## 1. Purpose

Hints to the servers on a message's way and to the recipient's client about
how loudly to tell of it, in one namespace:

- `<silent/>`: deliver, store and count the message as usual, but announce
  it quietly (no sound, no vibration, no banner). Still pushed, quietly.
- `<no-push/>`: archive and deliver the message, but send no push for it
  (an album's per-file source message, an encrypted caption, an OTR
  stanza): under encryption the push service cannot see what it is.
- `<mention/>` (since 1.5.0): an encrypted group message says whether it
  names somebody, so that a push service need not wake every member's phone
  to find out.
- `#sealed-signals`: a server says its push service tells a bodyless OMEMO 2
  message (a sealed receipt, marker or reaction) from a message, so a
  client may seal receipts and markers without a push for each.

The elements are written so that this can become an extension of
XEP-0334 (Message Processing Hints): empty elements, direct children of the
`<message/>`, always outside any encryption, each one ignorable on its
own. A move to `urn:xmpp:hints` would change the namespace only.

## 2. Version history

- v1.5.0: `<mention any='1|0'/>` (§4.4).
- v1.4.0: first version. Merges `https://ns.another.im/silent/0`
  (v1.1.4), `https://ns.another.im/push-hint/0` (v1.1.5) and
  `https://ns.another.im/push/sealed-signals/0` (v1.2.4) with their
  meaning unchanged (§5).

## 3. Wire format

```xml
<message to='bob@example.net' type='chat' id='5f1c'>
  <encrypted xmlns='urn:xmpp:omemo:2'>…</encrypted>
  <silent xmlns='https://ns.another.im/hints/0'/>
  <store xmlns='urn:xmpp:hints'/>
</message>

<message to='bob@example.net' type='chat' id='a2'>
  <encrypted xmlns='urn:xmpp:omemo:2'>…</encrypted>
  <no-push xmlns='https://ns.another.im/hints/0' kind='sources'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

```xml
<query xmlns='http://jabber.org/protocol/disco#info'>
  …
  <feature var='https://ns.another.im/hints/0#sealed-signals'/>
</query>
```

- The elements are direct children of the `<message/>` and never inside an
  encryption (an OMEMO 2 envelope, OTR). One inside is not read.
- `<silent/>` has no attributes; any message type may carry it.
- `<no-push/>`'s `kind` says why: `sources`, `caption`, `otr`, `own` (a
  room's copy of the sender's own message, written by a server),
  `live-location`, `vote`, `poll-results`. It is informative, except that
  a push service may treat `own` as push-hint-0 did.
- `<mention any='1'/>` or `<mention any='0'/>`: on a `type='groupchat'`
  message whose content is encrypted (OMEMO 2, OMEMO 0.3, Megolm). `any` is
  its only attribute.
- Anything inside any of the elements is ignored.

## 4. Processing

### 4.1 Sender

- `silent: true` on a send (`message send`, `send_file`, `send_album`,
  `send_location`, `send_contact`, `polls send`, `stickers send`, an OTR
  chat) puts `<silent/>` on every stanza of it; the row keeps it, and a
  retry sends it again. A Telegram secret chat carries it as that
  network's own flag.
- libtacky writes `<no-push/>` on an album's source messages, on an
  encrypted caption with no reply or mention in it, and on every OTR stanza
  (`kind='otr'`).
- A receipt or chat marker in a 1:1 chat on OMEMO 2 goes sealed
  only when our server and the peer's both name `#sealed-signals`;
  otherwise in the clear (the hold and its rules: push-sealed-signals-0.md
  §3). A reaction does not ask (since 1.5.0): it is sealed wherever every
  device it goes to is on OMEMO 2, in rooms too, with no `<body/>` beside
  the envelope. A push service that does not name the feature may push for
  one as for a message.

### 4.2 Receiver

- A message with `<silent/>` (or XEP-0334's proposed `<no-notify/>`) as a
  direct child is silent: stored and shown as any, `Message.silent` true,
  its `notify <Notify>` and `<Sealed>` carrying `silent`; the host alerts
  with no sound and no banner. A mention stays a mention; a muted chat
  stays muted.
- A client never reads `<no-push/>`.
- Carbons, the archive and a room pass both elements on untouched.

### 4.3 Push service

- `<silent/>`: push as usual, marked silent (`mod_apush` adds
  `"silent": true` to the sealed summary).
- `<no-push/>`: no push; the message is archived and delivered. It still
  pushes when it mentions the user or is a XEP-0461 reply to one of theirs,
  as far as the server can see.
- A server whose push service does not count a bodyless OMEMO 2 payload as
  a message names `#sealed-signals` in its disco#info.

### 4.4 The sign of a mention

```xml
<message to='room@muc.example.org' type='groupchat' id='b7'>
  <encrypted xmlns='urn:xmpp:omemo:2'>…</encrypted>
  <mention xmlns='https://ns.another.im/hints/0' any='1'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- Sender: on every encrypted group message with content. `any='1'` when it
  marks a mention of whatever kind (a person, everybody, a role) or is a
  reply; `any='0'` otherwise, and on a correction that adds no mention
  (libtacky's never add one). None on a reaction, a retraction, a receipt or
  a marker, and none in the clear, where the mention itself can be read.
- Push service: `any='0'` needs no waking of a member who asked for mentions
  alone; `any='1'`, or no sign at all, may be one of theirs, so the phone is
  woken to look. The sign never makes a notification by itself.
- Receiver: not read. Who is named is said inside the encryption alone.

## 5. Migration from the old names

- Written since v1.4.0: only `https://ns.another.im/hints/0`.
- Read for one release (until the release after 1.4.0, then removed):
  `<silent xmlns='https://ns.another.im/silent/0'/>`, `<no-push
  xmlns='https://ns.another.im/push-hint/0'/>`, and a server's
  `https://ns.another.im/push/sealed-signals/0` (either name opens the
  sealed-signals gate). Advertised beside the new names where they were
  until then: the client's `https://ns.another.im/silent/0`, a server's
  `https://ns.another.im/push/sealed-signals/0`.
- Servers update first: a server that knows only the old names pushes a
  `<no-push/>` message and announces a `<silent/>` one loudly.

## 6. Security considerations

The elements are in the clear by design: the servers learn that a message
was sent quietly or is not worth a push, which its size and timing mostly
tell them anyway. Neither grants anything: a sender can only make its own
message quieter, never louder, or with `<mention any='1'/>` wake a phone that
then finds nothing for it and stays quiet. A server can strip or add them, as
it can withhold or deliver the message.

`<mention/>` tells the servers, and whoever can read the room's archive
there, that a message names somebody or answers one: in a room of a few that
may be as good as a name. It also shows that the sender's client writes this
extension.

## 7. Interoperability

- Clients and servers that do not know the namespace ignore it: the message
  alerts and pushes as usual.
- XEP-0334's proposed `<no-notify/>` (standards@, 2026-02, no namespace of
  its own yet) is read as `<silent/>` and never written.
- A gateway to Telegram maps `<silent/>` to and from Telegram's `silent`
  flag.
