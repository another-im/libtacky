# Push hint (`https://ns.another.im/push-hint/0`)

> **Superseded by [hints-0.md](hints-0.md)** (since 1.4.0): `<no-push xmlns='https://ns.another.im/hints/0'/>` is written instead, and this namespace is read beside it.
> Read for one release, then removed. What follows describes the old name.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/push-hint/0` (an element on a `<message/>`) |
| **Status** | Legacy since v1.4.0: read, never written; superseded by [hints-0.md](hints-0.md), removed in the release after 1.4.0 |
| **Since** | v1.1.5 |
| **Code** | `tacky/xmpp/messages/content.tcl` (`content::no_push_node`), its writers `message.tcl` (album sources, `SendAttachTail`; captions, `send`) and `otr.tcl` (`Wire`, every secret chat stanza) |
| **Disco feature** | none |
| **Depends on** | XEP-0357 (the push it suppresses) |

## 1. Purpose

Some messages are archived and delivered like any other but are not worth a
push notification: a poll vote, a poll's results or close, a live location's
move, an album's per-file source message, an attached caption. In the clear
the push service can tell them by their elements (§4). Under OMEMO those
elements are inside the envelope, so the sender adds this marker beside it.

## 2. Version history

- v1.1.5: first version.
- v1.2.0: `kind='otr'` on every OTR secret chat stanza.
- v1.2.0: libtacky no longer writes it on polls: https://ns.another.im/poll/0 is gone
  (poll-0.md), and a urn:fluux:poll:0 vote is a reaction and its close an
  ordinary message (poll-fluux-0.md).

## 3. Wire format

```xml
<message type='chat' to='bob@example.net' id='v1'>
  <encrypted xmlns='urn:xmpp:omemo:2'>…</encrypted>
  <no-push xmlns='https://ns.another.im/push-hint/0' kind='vote'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- A direct child of the message, always outside any encryption (never inside
  the XEP-0420 envelope).
- `kind` (informative): `vote`, `poll-results` (a correction with results or
  the close), `live-location`, `caption`, `sources`, `otr` (since 1.2.0).
  A reader ignores it.
- libtacky writes it on an album's source messages, in the clear too, and
  on a caption (§4): under OMEMO, and since libtacky 1.4.0 in the clear too,
  where its caption no longer carries the XEP-0428 fallback for
  `urn:xmpp:sfs:0` the service told it by; before v1.2.0 also on its votes and poll
  closes (`vote`, `poll-results`). It sends no live location.
- Since 1.2.0 every stanza of an OTR secret chat carries it with `kind='otr'`
  (the query, the key exchange, data messages, SMP, the end, an error):
  a secret chat tells no push service, nor the platform's behind it, when
  it talks. Such a message is never a XEP-0461 reply in the clear, so the
  exception of §4 never wakes anyone for it either.

## 4. Processing

- A push service (anotherim-server's `mod_apush`) sends no push for a message
  that carries `<no-push/>`; it keeps archiving and delivering it. In the
  clear it also skips, by their own elements: a top-level `<attach-to
  xmlns='urn:xmpp:message-attaching:1'/>` with `<sources xmlns='urn:xmpp:sfs:0'/>`
  (an album's source attachment), an `<attach-to/>` with the XEP-0428
  fallback for `urn:xmpp:sfs:0` and no sources (a caption as libtacky before
  1.4.0 and anotherim-desktop send it, unless it mentions the user), `<vote xmlns='https://ns.another.im/poll/0'/>`, a `<replace/>` with
  `<poll><results/></poll>`, a `<replace/>` with `<live
  xmlns='https://ns.another.im/live-location/0'/>` or `<geoloc/>`.
- A hinted message still pushes when it mentions the user or is a XEP-0461
  reply to one of the user's messages (in a one-to-one chat a reply to the
  account, in a room a reply to the user's nick or occupant id), as far as
  the server can see either in the clear (anotherim-server 708cc6c). So
  libtacky leaves the hint off an encrypted caption that carries a reply or
  mentions, which the server could not see inside the envelope.
- A client never reads it: a message's kind is what its (decrypted) content
  says.

## 5. Security considerations

The marker tells the servers that a message is a vote, a caption and so on,
which they learn in the clear anyway from its size and timing. It cannot make
a message louder; a sender adding it to an ordinary message only loses that
message's push.

## 6. Interoperability

Other servers ignore it and push as usual.
