# Push hint (`urn:tacky:push-hint:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:push-hint:0` (an element on a `<message/>`) |
| **Status** | Implemented (written by libtacky; read by anotherim-server's `mod_apush`) |
| **Since** | v1.1.5 |
| **Code** | `tacky/xmpp/modules/content.tcl` (`NoPushNode`), its writers in `polls.tcl` (votes, closes) and `message.tcl` (captions under OMEMO) |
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

## 3. Wire format

```xml
<message type='chat' to='bob@example.net' id='v1'>
  <encrypted xmlns='urn:xmpp:omemo:2'>…</encrypted>
  <no-push xmlns='urn:tacky:push-hint:0' kind='vote'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- A direct child of the message, always outside any encryption (never inside
  the XEP-0420 envelope).
- `kind` (informative): `vote`, `poll-results` (a correction with results or
  the close), `live-location`, `caption`, `sources`. A reader ignores it.
- libtacky writes it on every message of these kinds, in the clear too.

## 4. Processing

- A push service (anotherim-server's `mod_apush`) sends no push for a message
  that carries `<no-push/>`; it keeps archiving and delivering it. In the
  clear it also skips, by their own elements: a top-level `<attach-to
  xmlns='urn:xmpp:message-attaching:1'/>` with `<sources xmlns='urn:xmpp:sfs:0'/>`
  (an album's source attachment), an `<attach-to/>` with the XEP-0428
  fallback for `urn:xmpp:sfs:0` and no sources (a caption, unless it mentions
  the user), `<vote xmlns='urn:tacky:poll:0'/>`, a `<replace/>` with
  `<poll><results/></poll>`, a `<replace/>` with `<live
  xmlns='urn:tacky:live-location:0'/>` or `<geoloc/>`.
- A client never reads it: a message's kind is what its (decrypted) content
  says.

## 5. Security considerations

The marker tells the servers that a message is a vote, a caption and so on,
which they learn in the clear anyway from its size and timing. It cannot make
a message louder; a sender adding it to an ordinary message only loses that
message's push.

## 6. Interoperability

Other servers ignore it and push as usual.
