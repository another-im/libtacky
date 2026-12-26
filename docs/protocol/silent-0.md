# Silent messages (`https://ns.another.im/silent/0`)

> **Superseded by [hints-0.md](hints-0.md)** (since 1.4.0): `<silent xmlns='https://ns.another.im/hints/0'/>` is written instead, and this namespace is read (and advertised) beside it.
> Read for one release, then removed. What follows describes the old name.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/silent/0` (an element on a `<message/>`) |
| **Status** | Legacy since v1.4.0: read and advertised, never written; superseded by [hints-0.md](hints-0.md), removed in the release after 1.4.0 |
| **Since** | v1.1.4 |
| **Code** | `tacky/xmpp/messages/message/content/silent.tcl` (`SilentEl`, `WithSilent`, `IsSilent`), `tacky/xmpp/messages/message.tcl` (the sends' `silent` argument, `WriteOrFail`, Classify), `tacky/xmpp/messages/messagestore.tcl` (the `silent` column), `tacky/xmpp/encryption/omemo/outside.tcl` (`SERVER_SIDE`: read outside the envelope only), `tacky/xmpp/notify/notify.tcl` (`<Notify>`'s `silent`), `tacky/xmpp/notify/lockedinbox.tcl` (`<Sealed>`'s), `tacky/xmpp/encryption/mtproto/mtproto.tcl` (a Telegram secret chat's flag), `tacky/xmpp/encryption/otr/otr.tcl` (beside an OTR body) |
| **Disco feature** | `https://ns.another.im/silent/0` (`message.tcl` constructor): this client reads the marker |
| **Depends on** | RFC 6121; read beside XEP-0334's proposed `<no-notify/>` |

## 1. Purpose and requirements

The sender asks that a message reach the recipient quietly: delivered,
stored, unread and counted like any other, but announced with no sound, no
vibration and no banner (a notification in the tray or notification centre
still lands, so it is found later). "Tell my friend at night" without
waking them. Telegram's `silent` flag is the model, and a gateway to
Telegram maps the two onto each other.

Requirements:

- A client that does not know the marker shows and alerts a normal message;
  nothing breaks and no fallback text is needed.
- The marker is visible to the servers on the way (the user's and the
  recipient's), so the recipient's push service can post the notification
  quietly. That the message was sent quietly is the only thing it tells
  them.
- Silent never makes anything louder: a muted chat stays muted.

## 2. Version history

- v1.1.4: first version.

XEP-0334's `<no-notify xmlns='urn:xmpp:hints'/>` was proposed on standards@
(2026-02) with the same meaning but has no ProtoXEP or namespace yet. It is
read as this marker (§4) and never written.

## 3. Wire format

An empty element, a direct child of the `<message/>` (`silent.tcl
SilentEl`):

```xml
<message to='bob@example.net' type='chat' id='5f1c'>
  <origin-id xmlns='urn:xmpp:sid:0' id='5f1c'/>
  <silent xmlns='https://ns.another.im/silent/0'/>
  <body>Call me when you're up</body>
</message>
```

- It is always outside any encryption: next to an OMEMO `<encrypted/>`
  (never inside the XEP-0420 envelope), next to an OTR body, and on every
  message of a send that goes out as several (an album's, a fallback's).
- It carries no attributes and no content; anything inside is ignored.
- Any message type (`chat`, `normal`, `groupchat`) may carry it.

## 4. Processing

Sender:

- Every send of the `message` module (`send`, `send_file`, `send_album`,
  `send_location`, `send_contact`), `polls send` and
  `stickers send` take `silent: bool`.
  The row records it (`chat_message.silent`), and a retry of the row sends
  it again.
- A Telegram secret chat (`https://ns.another.im/mtproto-e2e/0`) has no stanza to
  carry it: the flag is the `<send silent='true'/>` attribute there and the
  `silent` flag of the sealed `decryptedMessage`.

Receiver (`message.tcl` Classify):

- A message with `<silent xmlns='https://ns.another.im/silent/0'/>` or `<no-notify
  xmlns='urn:xmpp:hints'/>` as a direct child is silent. One inside the
  encryption (a sender who put it there) is not read: it was meant for the
  servers too.
- A silent message is stored and shown like any other, with
  `Message.silent` true. Its notification (`notify <Notify>`, and the
  `Sealed` event while the main tier is closed) carries `silent: true`, and
  the host posts it with no sound, no vibration and no heads-up where the
  platform separates those.
- A mention in a silent message is still a mention (counted, highlighted)
  and still quiet. A chat the user muted stays muted.
- Carbons and the archive keep the element, so the user's other devices and
  a catch-up see the flag; a catch-up never sounds anyway.

Rooms: the marker passes through a MUC service untouched and every
occupant's client treats it as above.

## 5. Push

A server that pushes (XEP-0357) still pushes a silent message: a device
that got no push would have no notification and no badge until the app is
opened. The app server and the device decide how quiet it is. Ours
(anotherim-server's `mod_apush`) adds `"silent": true` to the sealed
summary; nothing in the clear changes.

## 6. Security considerations

- The marker is in the clear by design: the user's server, the recipient's
  server and a room see that the message was sent quietly. Nothing else of
  the message is revealed by it.
- It is a hint to the recipient's client, which may ignore it; it grants
  nothing. A peer can send it on any message, which can only make that
  message quieter, never louder.

## 7. Interoperability

- A client without the marker alerts as usual.
- XEP-0334's proposed `<no-notify/>` from other clients is honoured.
- A gateway to Telegram maps the marker to and from Telegram's `silent`
  flag (`messages.sendMessage`, `sendMedia`; the received `message.silent`).
