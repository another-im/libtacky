# https://ns.another.im/mtproto/1 — a Telegram secret chat is its own contact

Status: Implemented (since 1.3.0, after 1.3.0-rc7). Replaces version 0 (mtproto-e2e-0.md),
whose iqs, items, files, queues, errors and security stay exactly as they
are: this version changes the addresses, the nudge and what the gateway
says about a chat as an XMPP entity. Code: `tacky/xmpp/encryption/mtproto/mtproto.tcl`.

Version 0 made a secret chat a resource of the contact, `<peer>@D/e2e-<C>`,
and nudged from the contact's bare JID. Everything an XMPP server and an
ordinary client key by bare JID (a push, a notification, a read state, the
archive, a block, a name) then took the secret chat for the plain chat with
the person. In version 1 the secret chat has a bare JID of its own, so
every one of those is the secret chat's by itself, with no knowledge of
this extension anywhere but in the device that owns the chat.

The namespace names no Telegram layer: the layer is agreed end to end
inside the chat (decryptedMessageActionNotifyLayer; a device announces
144, takes 46 until the peer says, `tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl`), never by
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
- libtacky does not carry version 0 chats over (since 1.3.0-rc9): each
  device deletes their state once (`mtproto_chat` and `mtproto_file` rows
  keyed `<peer>@D/e2e-<C>`; store/cleanup.tcl), and a row of that shape
  is never loaded. Their messages stay, read-only. The gateway's iqs for
  such a chat (`<peer>+e2e-<C>@D`) are answered `<not-owner/>`, so the
  gateway ends it on Telegram; the user starts the chat again.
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

## Web apps

Since libtacky 1.4.0, an addition to this version that changes none of the above. Code:
`tacky/xmpp/networks/telegram/webapps.tcl` (`WebappList`, `WebappOpen`,
`AppAnswer`, `WebappKeep`, `WebappSendData`, `Words`), `quickresponses.tcl`
(`ParseQuick`), `webappmarks.tcl` (`WebappMarks`, `WebappToken`), `chatrows.tcl`
(`peerAppRow`), `console.tcl` (`SECRET_ELEMENTS`).

A bot on the gateway may offer web pages of its own (Telegram's Mini
Apps): a button under a message opens one, and so do the bot's menu
button and its "main app". The page is the bot's site, shown inside the
client. It needs a url made for this user and this opening, and only the
gateway can ask Telegram for one. XEP-0439's actions carry an id and a
label, nothing that says "this one opens a page", and no XEP asks the
other side for a url to embed. So these elements extend this namespace:

- A client without them loses nothing: the buttons stay XEP-0439 buttons,
  and pressing one gives the user the page's plain url.
- The gateway keeps no state per user: what it needs comes back from the
  client in opaque tokens it made (`ref`, `session`).
- The url carries the user's login data for the bot's site. It goes from
  the gateway to the client's page frame and nowhere else.
- Nothing is asked of the gateway until the user presses something.

The element names keep apart from the secret chats' own (`<data/>` is a
child of `<send/>`, `<service/>` and `<message/>` above): `<webapps/>`,
`<webapp-open/>`, `<webapp/>`, `<webapp-keep/>`, `<webapp-data/>`.

**Older gateways.** No version bump: a gateway that does not have this
marks no buttons, and it answers these iqs with an error (`unsupported`,
`item-not-found` or whatever it answers an unknown iq with). A client then
shows no web-app buttons, and `webapp_list` answers none.

**Where it runs.** libtacky's part needs nothing of the secret chats
(no tacky::mtproto, no keys). It is a type of its own installed in every
full-tier client, the browser worker's included, where the secret chats'
component is not. A build without MTProto has it too. The host's methods are
`mtproto webapp_list`, `webapp_open`, `webapp_keep` and `webapp_send_data`.

### Marking buttons

The gateway sends XEP-0439 actions and responses as usual. Beside them,
as a direct child of the same `<message/>`, it adds one `<webapps/>` that
names the buttons that open a page:

```xml
<message type='chat' from='shopbot@gw.example' to='user@example.com/res' id='m1'>
  <body>Order a pizza:

[Menu] [Help]
[Open shop]</body>
  <response xmlns='urn:xmpp:tmp:quick-response' value='Menu'/>
  <response xmlns='urn:xmpp:tmp:quick-response' value='Help'/>
  <action xmlns='urn:xmpp:tmp:quick-response' id='41:c2hvcA' label='Open shop'/>
  <fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:tmp:quick-response'>
    <body start='16' end='41'/>
  </fallback>
  <webapps xmlns='https://ns.another.im/mtproto/1'>
    <app action='41:c2hvcA' ref='eyJrIjoiaW5saW5lIiwibSI6NDF9'/>
    <app response='Menu' ref='eyJrIjoic2ltcGxlIiwidCI6Ik1lbnUifQ'/>
  </webapps>
</message>
```

- `<app action='ID'/>` marks the action with that id, and `<app response='VALUE'/>`
  the response with that value. A mark names exactly one of the two.
- `ref` is the gateway's opaque token for the button: whatever it needs to
  open that page later, such as the button's url or the message it is on.
  It is 1 to 2048 characters with no control or bidi-override character,
  and the client gives it back exactly as it came.
- A mark that names no button of the message counts for nothing. The client
  reads only the first `<webapps/>` and at most 128 `<app/>`s; when one
  id or value is marked twice, the first mark counts. A correction
  (XEP-0308) carries the message's whole set again, marks included, just
  as it carries the buttons.
- A client that knows none of this presses the action
  (`<action-selected/>`) or sends the response's value as usual. The
  gateway answers that press with a message whose body is a line
  `LABEL: URL`: the page's plain url as the bot gave it, with no login
  data. It never answers it with an error.

libtacky reads the marks into `app` and `app_ref` on a received message's
`Message.actions` and `Message.responses` (`quickresponses.tcl:ParseQuick`), and
shows them only on a message from a bot on a gateway the account is
registered with that advertises this namespace (see "Who is asked"; judged
when the row is read, `chatrows.tcl:WebappSender`, so marks stored
before the gateway's features were known show once they are). Messages of
ours never show them. As with the buttons themselves, a room's
chat gets none.

### Opening

```xml
<iq type='get' to='shopbot@gw.example' id='o1'>
  <webapp-open xmlns='https://ns.another.im/mtproto/1' ref='eyJrIjoiaW5saW5lIiwibSI6NDF9'>
    <theme>{"bg_color":"#ffffff","text_color":"#000000"}</theme>
  </webapp-open>
</iq>
```

`<webapp-open/>` carries either `ref` (a button's, from the marks above) or
`kind`: `menu` for the bot's menu button, `main` for its main app.
`<theme/>` is optional: a JSON object of the client's colours, at most
4096 bytes, passed through to the page. Its keys are the bridge's (see
`bridge` below).

The answer:

```xml
<iq type='result' from='shopbot@gw.example' id='o1'>
  <webapp xmlns='https://ns.another.im/mtproto/1'
          url='https://shop.example/app#tgWebAppData=…'
          session='eyJxIjoiMTIzNCIsImsiOiJpbmxpbmUifQ'
          keep='45' data='false' bridge='telegram' same-origin='false'/>
</iq>
```

| Attribute | Required | Meaning |
|---|---|---|
| `url` | yes | The page: an `https:` url with no userinfo, at most 8192 characters. It is a bearer secret (see Security below). |
| `session` | yes | The gateway's opaque token for this opening, 1 to 2048 characters (the same rules as `ref`). It is self-contained, so the gateway stores nothing. |
| `keep` | no (0) | Seconds between `<webapp-keep/>`s while the page is open, 0 to 3600. 0 means none is needed. |
| `data` | no (false) | Whether the page may send data back once (`<webapp-data/>`). True for a reply-keyboard button's app. |
| `bridge` | no ('') | The in-page event protocol the page speaks: a word of at most 32 characters (`[a-z0-9][a-z0-9.-]*`). `telegram` means telegram-web-app.js' events. |
| `same-origin` | no (false) | Whether the page's events may also be checked against the url's origin. |

Booleans are XML's (`true` or `1`). libtacky refuses an answer that breaks
these rules, with the words `bad answer: WHY`.

### Keeping the session, data back

```xml
<iq type='set' to='shopbot@gw.example' id='k1'>
  <webapp-keep xmlns='https://ns.another.im/mtproto/1' session='eyJxIjoiMTIzNCIsImsiOiJpbmxpbmUifQ'/>
</iq>
<iq type='set' to='shopbot@gw.example' id='d1'>
  <webapp-data xmlns='https://ns.another.im/mtproto/1' session='eyJxIjoiMTIzNCIsImsiOiJzaW1wbGUifQ'>{"size":"L"}</webapp-data>
</iq>
```

- `<webapp-keep/>` goes every `keep` seconds while the page is open. An
  empty result keeps the session alive. An error ends it, and the client
  closes the page.
- `<webapp-data/>` is only for an app whose answer said `data='true'`. It
  carries 1 to 4096 bytes of text, and the page closes after it. Telegram
  shows the data as a message of the user's.

### What a bot offers

```xml
<iq type='get' to='shopbot@gw.example' id='a1'>
  <webapps xmlns='https://ns.another.im/mtproto/1'/>
</iq>

<iq type='result' from='shopbot@gw.example' id='a1'>
  <webapps xmlns='https://ns.another.im/mtproto/1'>
    <app kind='menu' label='Shop'/>
    <app kind='main'/>
  </webapps>
</iq>
```

Each kind appears at most once, and `label` is optional. An empty
`<webapps/>` means the bot offers none.

### Who is asked

Only a bot on a gateway the account is registered with that speaks this
namespace offers web apps: D is a roster item the account is subscribed
to (`to` or `both`, as for its registration) and D's disco#info lists
`https://ns.another.im/mtproto/1`. Any other JID is refused before
anything is sent to it: an ordinary contact, a contact on a gateway the
account is not registered with, and a bot whose registered gateway does
not list the feature (libtacky asks D's disco#info when it does not know
yet, then answers `not a web app gateway`). The feature is kept per
gateway across starts and asked again at every sign-in, whenever a
roster result or push makes D a subscribed item (the roster comes after
sign-in on a fresh device, a registration may come mid-session), and when
a row of a bot on a registered D whose feature is not known yet is read
(once: a D that answers with an error is not asked again until the next
sign-in or a roster change of D, its bots' rows showing no marks);
D removed from the roster or no longer subscribed to is forgotten at once,
in the store too. When the answer changes what a bot's rows show, libtacky
tells those rows again as `message <Edited>` (the newest 200 with a mark),
so a host redraws them without asking
(`webapps.tcl:GatewayContact`, `WithGateway`, `OnRosterChanged`,
`Reserve`); neither fact needs the secret chats' component. Without this rule any contact could send buttons
that open a page of its own in the client's mini-app frame, with the
gateway's bridge and theme.

Every request in this section goes to the bot's bare JID (`<peer>@D`):
the one that sent the marked message, or the chat's. A request never goes
to D, to a room, to a room occupant or to a secret chat's JID
(`<peer>+e2e-<C>@D`); libtacky refuses those and sends nothing.

The client sends a `ref` only to the sender of a received message that
offered it, and only if that message did not come end-to-end encrypted.
These iqs go in the clear, as XEP-0439's `<action-selected/>` does, and
libtacky refuses `select_action` on an encrypted message too.

### Errors

| Condition | When | libtacky's words (`webapps.tcl:Words`) |
|---|---|---|
| `<item-not-found/>` | a `ref` or `session` that is no longer valid (a stale button, a session that ended) | `gone: …`; the host closes the page |
| `<not-acceptable/>`, `<bad-request/>` | a malformed request, data that is too long, a button that opens no page | `not acceptable: …` |
| `<feature-not-implemented/>`, `<service-unavailable/>` | a gateway or bot without web apps | `unsupported: …`; `webapp_list` reads it as none |
| `<forbidden/>`, `<not-authorized/>`, `<registration-required/>`, `<not-allowed/>` | the user's account on the gateway is not linked or not allowed | `refused: CONDITION` |
| (no request sent) | a JID that is not a bot on a registered gateway speaking this namespace | `not a web app gateway: …` |
| `<remote-server-timeout/>` (or no answer) | the gateway or Telegram does not answer | `timed out: …` |
| another condition | | `failed: CONDITION` |

### Security

- **The url is a bearer secret.** It carries signed login data of the user
  for the bot's site (`tgWebAppData`), and whoever holds it can act as the
  user there until it expires. It goes from the gateway to the client and
  then to the page's frame, and neither side logs or stores it. libtacky
  hands it to the host only in `webapp_open`'s answer: it puts it in no
  event and writes no answer to its log. The XML console and the stanza
  logs blank the `url` attribute of this namespace's `<webapp/>`
  (`console.tcl` `SECRET_ELEMENTS`, a rule set jlog shares). The host
  drops the url when the page closes.
- **The page is foreign.** The host shows it in a sandboxed frame of
  another origin, with no access to the client and no permissions, and
  checks every event the page sends.
- **Only on a press.** Opening a page shows the bot's site the user's IP
  address and their Telegram name, so a client asks once per bot before
  the first open.
- **No state at the gateway.** `ref` and `session` are the gateway's own
  self-contained tokens. They only parametrise the user's own calls on
  the user's own session, so they need no MAC: a forged one opens nothing
  the user could not open anyway.
- **Bounds.** `ref` and `session` 2048 characters, `url` 8192, `<theme/>`
  4096 bytes, `<webapp-data/>` 4096 bytes, 128 marks a message.
