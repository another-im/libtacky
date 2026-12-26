# Service messages (`https://ns.another.im/service/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/service/0` (an element on a `<message/>`) |
| **Status** | Implemented (read only: a gateway writes them) |
| **Since** | v1.1.5 |
| **Code** | `tacky/xmpp/messages/content.tcl` (`content::parse_service`, `service_body`), `tacky/xmpp/messages/message/content/parse.tcl` (`Service`), `tacky/xmpp/messages/message/content/owncontent.tcl` (`ServiceCall`), `tacky/xmpp/messages/message.tcl` (`ServiceFromChat`), `tacky/xmpp/messages/messagestore.tcl` (the `notice` column, content `service`) |
| **Disco feature** | none |
| **Depends on** | XEP-0428, XEP-0461 (a pin's target) |

## 1. Purpose

What a network says happened in a chat rather than what someone wrote:
Telegram's service actions (a pinned message, a timer set, a screenshot, a
contact who joined, a theme or a gift). A gateway sends them as messages with
an English body for other clients; our client draws a centred, muted line in
the user's language from `kind`.

## 2. Version history

- v1.1.5: first version.

## 3. Wire format

```xml
<message type='chat' from='4711@telegram.example.org' id='tg-4711-912'>
  <body>Reed pinned "see you at 8"</body>
  <service xmlns='https://ns.another.im/service/0' kind='pin' actor='4711@telegram.example.org'/>
  <reply xmlns='urn:xmpp:reply:0' id='tg-4711-905' to='4711@telegram.example.org'/>
  <fallback xmlns='urn:xmpp:fallback:0' for='https://ns.another.im/service/0'/>
</message>
```

| kind | attributes | meaning |
|---|---|---|
| `pin` | — (the XEP-0461 `<reply/>` names the pinned message) | the actor pinned a message |
| `ttl` | `period` (seconds, 0 = off) | the actor set the chat's auto-delete timer |
| `screenshot` | — | the actor took a screenshot of the chat |
| `joined` | — | the actor joined the network |
| `theme` | `emoji` | the actor changed the chat's theme |
| `gift` | `text` (optional) | the actor sent a gift |
| `photo-suggested` | — | the actor suggested a profile photo |
| `custom` | `text` | the network's own text |
| `call` | `reason` (`missed`, `busy`, `hangup`, `disconnect`), `duration` (seconds), `video` (`1`) | a call the gateway did not bridge: stored as a call record, not a service row |

`actor`: the JID of whoever did it (the peer, a room occupant's real or
gateway JID); optional. Other attributes are ignored. An unknown `kind` is
kept and shown by its body.

## 4. Processing

- Accepted only from the chat itself: in a one-to-one chat from the peer's
  bare JID (any resource), in a room from the room's bare JID. Anywhere else
  the element is ignored and the message is an ordinary one.
- A service message is stored as a notice row (the `notice` column, content
  `service {kind actor attrs body}`), never unread, never notified, never the
  chat list's preview, kept in history and read from the archive like any
  other. `body` is the sender's English body, which names who did it, else
  tacky's own line from `kind` (content::service_body); a host words the
  notice in the user's language from `kind`, `actor` and `attrs`.
- `kind='call'` is stored as a call record (content `call`: direction `in`,
  state `missed` for `missed` and `busy`, else `ended` with the duration),
  which a missed call counts as unread as a Jingle missed call does.
- A pin's `<reply/>` resolves as any reply: the row's `reply_to_ts` is the
  pinned message when stored here.

## 5. Security considerations

The element is the chat's word about the chat; a peer could send "pinned" for
something it did not pin, which harms only the peer's own credibility. It is
taken only from the chat's own JID, so a room occupant cannot fake one.

## 6. Interoperability

Other clients show the English body. A Telegram gateway sends them for
Telegram's service actions; our own pins (`https://ns.another.im/pins/0`) are not
touched.
