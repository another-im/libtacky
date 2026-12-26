# Scheduled messages (`https://ns.another.im/schedule/0`)

> **Removed in 1.4.0.** libtacky no longer schedules: the module
> `schedule` and the sends' `at` are gone, and nothing of this namespace
> is sent or read. A store that kept scheduled messages has them moved
> into the history once, at the client's start (messagestore
> adoptScheduled): one its scheduler had released as sent, any other
> failed (`delivery`, or `upload` when a file of it was not up), never
> sent on its own; Retry sends it now. Silent messages
> (`https://ns.another.im/hints/0`, [hints-0.md](hints-0.md)) stay. The rest describes the
> protocol as 1.1.4 to 1.3.10 spoke it.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/schedule/0` (iq payloads, a headline's child, a disco feature and form) |
| **Status** | Removed in 1.4.0 (implemented, the client side, from 1.1.4 to 1.3.10) |
| **Since** | v1.1.4 |
| **Code** | Until 1.3.10: `tacky/xmpp/schedule.tcl` (the client: `SchedulerOf`, `Resolve`, `Check`, `Hold`, `HoldFiles`, `Submit`, `OnSubmitted`, `ListAll`, `ListChat`, `ListedBy`, `OnMessage`, `OnChanged`, `Holds`, `Released`), `tacky/xmpp/messages/message.tcl` (the sends' `at`, `ScheduledWire`, Classify's release match), `tacky/xmpp/encryption/omemo/omemo.tcl` (`OnMessage`: a released copy of ours goes to message.tcl undecrypted), `tacky/core/storage.tcl` (the `scheduled_message` table) |
| **Disco feature** | `https://ns.another.im/schedule/0` on the scheduler, with an XEP-0128 form of its limits |
| **Depends on** | RFC 6120, RFC 6121, XEP-0030, XEP-0082, XEP-0128, XEP-0297, XEP-0359; XEP-0280 and XEP-0313 at the user's server |

## 1. Purpose and requirements

The user writes a message now and has it sent later ("send after 8
hours"). A **scheduler** holds the message until its time and then sends it
as the user. Nothing of the user's devices needs to be online at that time.

There are two kinds of scheduler and one protocol for both:

- the user's own server, which holds the stanza and releases it as the
  user (anotherim-server's `mod_schedule`);
- the entity that serves the chat, for a chat whose domain is a gateway to
  a network with scheduling of its own (a gateway to Telegram): there the
  message is handed to the network's own scheduled messages the moment it
  is submitted, and the gateway answers the same requests from them.

Requirements:

- All the user's devices see the same list, and are told when it changes.
- The released message is the user's message in every way: it reaches the
  user's archive and the user's other devices (carbons), and the recipient
  sees it sent at the release time.
- End-to-end encryption is the client's: a scheduler holds what it was
  given and never decrypts or re-encrypts.
- So nothing is scheduled where the encryption is made at the send, by
  the device, for who is there then: an OTR or MTProto secret chat, an
  encrypted Matrix chat.

## 2. Version history

- v1.1.4: first version.

No XEP or ProtoXEP schedules a message for later delivery (XEP-0079's
`expire-at` is the opposite, and Deprecated; XEP-0203 only marks a stanza
that was held).

## 3. Discovery: who schedules a chat

An entity is a scheduler if its disco#info lists `https://ns.another.im/schedule/0`.
For a chat with JID `C` (a contact's or a room's bare JID), the client
uses (`schedule.tcl SchedulerOf`, `Resolve`):

1. the domain of `C`, when it is a gateway the account is registered with:
   the domain is in the roster at subscription `to` or `both` (XEP-0100
   §4.1 steps 10 and 11), and its disco#info has an identity of category
   `gateway` and lists the feature;
2. otherwise the account's own server (its domain), when it lists the
   feature;
3. otherwise none: the chat cannot be scheduled.

Never anything else: a plain XMPP server that lists the feature (another
server running the same scheduler) is no scheduler for its users' chats,
and no domain but the account's own and a registered gateway's is even
asked. A headline or a result about a chat from any other entity is
ignored before anything in it is read.

The scheduler's disco#info carries its limits as an XEP-0128 form:

```xml
<x xmlns='jabber:x:data' type='result'>
  <field var='FORM_TYPE' type='hidden'><value>https://ns.another.im/schedule/0</value></field>
  <field var='max-horizon'><value>31536000</value></field>
  <field var='max-per-chat'><value>100</value></field>
  <field var='max-total'><value>500</value></field>
  <field var='max-bytes'><value>262144</value></field>
</x>
```

| field | meaning | when absent |
|---|---|---|
| `max-horizon` | seconds ahead of now the latest `at` may be | 365 days |
| `max-per-chat` | items one user may hold for one chat | no limit told |
| `max-total` | items one user may hold in all | no limit told |
| `max-bytes` | the largest submitted `<message/>`, serialised, in bytes | no limit told |

A client's time picker stops at `max-horizon`; the other limits are only
told, the scheduler enforces them (§5).

A server scheduler MAY take an option naming gateway domains it passes
through: a submit for a recipient at one of them is answered `redirect`
(§5), so a gateway's contact is never held by the server even from a client
that skipped step 1.

## 4. The requests

All requests are `<iq/>` from the user's full JID to the scheduler, in
`https://ns.another.im/schedule/0`. A scheduler serves only its own users (the server:
its local accounts; a gateway: its registered users) and an item belongs to
the bare JID that submitted it: any request naming another user's item is
`item-not-found`.

Times (`at`) are XEP-0082 DateTime in UTC (`2026-10-27T07:00:00Z`;
fractional seconds may be given and may be dropped).

### 4.1 Submit

```xml
<iq type='set' to='example.org' id='q1'>
  <schedule xmlns='https://ns.another.im/schedule/0' at='2026-10-27T07:00:00Z'>
    <forwarded xmlns='urn:xmpp:forward:0'>
      <message xmlns='jabber:client' to='bob@example.net' type='chat' id='5f1c'>
        <origin-id xmlns='urn:xmpp:sid:0' id='5f1c'/>
        <silent xmlns='https://ns.another.im/silent/0'/>
        <body>Good morning</body>
        <store xmlns='urn:xmpp:hints'/>
      </message>
    </forwarded>
  </schedule>
</iq>

<iq type='result' from='example.org' id='q1'>
  <scheduled xmlns='https://ns.another.im/schedule/0' id='S1' at='2026-10-27T07:00:00Z'/>
</iq>
```

- The `<forwarded/>` holds exactly one `<message/>`, the stanza as it is to
  be sent: `to` (required), `type` (`chat`, `normal` or `groupchat`), `id`,
  an XEP-0359 `<origin-id/>` (required: it is how the user's devices
  recognise the released message, §6), and a payload: a `<body/>`, an
  OMEMO `<encrypted/>`, or an attachment (XEP-0066 `<x/>`, XEP-0447
  `<file-sharing/>`), with whatever else a send carries (`<silent/>`
  of [silent-0.md](silent-0.md), since 1.4.0 [hints-0.md](hints-0.md), hints, a reply, a fallback). A `from` is
  ignored.
- The result's `id` is the scheduler's own id for the item, an opaque
  string of at most 256 characters, unique for the user; `at` is when it
  will be sent (the submitted time, or now, below).
- An `at` less than 10 seconds ahead, or in the past, sends at once (as
  Telegram does) and still answers with an id; the `<changed
  what='released'/>` follows.
- A gateway answers only for its own users' chats with its own contacts.

### 4.2 List

```xml
<iq type='get' to='example.org' id='q2'>
  <list xmlns='https://ns.another.im/schedule/0' with='bob@example.net'/>
</iq>

<iq type='result' from='example.org' id='q2'>
  <list xmlns='https://ns.another.im/schedule/0'>
    <item id='S1' to='bob@example.net' type='chat' at='2026-10-27T07:00:00Z'
          origin-id='5f1c' silent='true'>
      <forwarded xmlns='urn:xmpp:forward:0'>
        <message xmlns='jabber:client' to='bob@example.net' type='chat' id='5f1c'>…</message>
      </forwarded>
    </item>
    <item id='S2' to='bob@example.net' type='chat' at='2026-10-26T22:00:00Z'
          origin-id='77ab' status='failed' error='service-unavailable'>…</item>
  </list>
</iq>
```

- `with` (a bare JID) lists the items for that chat, each with its
  `<forwarded/>`. Without `with`, every item of the user comes **without**
  its `<forwarded/>`, so the whole-account list stays small.
- Item attributes: `id`, `to` (the bare JID of the chat), `type`, `at`,
  `origin-id` (the message's, when it has one), `silent='true'` when the
  message carries the marker of [silent-0.md](silent-0.md) (since 1.4.0 [hints-0.md](hints-0.md)) (or XEP-0334's
  `<no-notify/>`), `status` (`scheduled`, the default, or `failed`) and, on
  a failed item, `error` (the XMPP error condition, or `blocked`) and an
  optional `text`.
- A gateway lists the items of its network, including ones the user made
  in that network's own apps, rendering each as the message it will mirror
  when it is sent (a body, an attachment's URL); those have no `origin-id`.
- Items come in `at` order.

### 4.3 Change, cancel, send now

```xml
<replace xmlns='https://ns.another.im/schedule/0' id='S1' at='2026-10-27T09:00:00Z'>
  <forwarded xmlns='urn:xmpp:forward:0'><message>…</message></forwarded>
</replace>
<cancel xmlns='https://ns.another.im/schedule/0' id='S1'/>
<release xmlns='https://ns.another.im/schedule/0' id='S1'/>
```

Each in an `<iq type='set'/>`, answered by an empty result or an error.

- `replace` changes the time (`at`), the message (`<forwarded/>`), or both;
  at least one. A new message keeps the item's `to` and `type` (another one
  is `bad-request`) and should keep its origin-id. A gateway takes a new
  body only (its network edits a scheduled message's text or caption); a
  changed attachment there is `feature-not-implemented`. Replacing a
  `failed` item puts it back to `scheduled`.
- `cancel` deletes the item; it is never sent.
- `release` sends it now; on a `failed` item it is the retry.

### 4.4 Errors

| condition | when |
|---|---|
| `bad-request` | no `to`; a `type` other than `chat`, `normal`, `groupchat`; no body, encrypted payload or attachment; no origin-id; `at` unparsable; more than one `<message/>` |
| `not-acceptable` + `<too-far xmlns='https://ns.another.im/schedule/0'/>` | `at` past `max-horizon` |
| `resource-constraint` + `<too-many xmlns='https://ns.another.im/schedule/0'/>` | over `max-per-chat` or `max-total` |
| `policy-violation` + `<too-large xmlns='https://ns.another.im/schedule/0'/>` | the message over `max-bytes` |
| `item-not-found` | no such item of this user |
| `redirect` (type `modify`), text `xmpp:<gateway domain>` | the recipient is at a domain this server passes through: ask that entity (the client follows it only to a gateway it is registered with, §3 step 1) |
| `feature-not-implemented` | a gateway asked to change an attachment |
| `service-unavailable` | the network behind a gateway is down: retry later |
| `not-allowed` | a gateway's chat that cannot be scheduled (an end-to-end chat) |
| `not-allowed` | a `groupchat` submit for a room of the scheduler's own server whose MUC/Sub subscriber the user is not, or a room that does not exist there (the room takes a bare JID's message only from a subscriber, so the release would fail); another server's room cannot be asked and is taken, its error at the release making the item failed |

## 5. Changes are told

Every change, whoever made it (any of the user's devices, the scheduler's
own release, a network's own app for a gateway), is told to the user's
online resources by a headline from the scheduler:

```xml
<message type='headline' from='example.org' to='ann@example.org'>
  <changed xmlns='https://ns.another.im/schedule/0' with='bob@example.net' id='S1'
           what='released'/>
</message>
```

- `what`: `added`, `changed`, `cancelled`, `released` or `failed`; a
  `failed` one carries `reason` (as a failed item's `error`).
- `to` may be the bare JID or each full JID. Headlines are not kept
  offline, which is fine: a device that comes online lists (§6).
- The client takes it only from the account's own server, or from a
  registered gateway (§3) about a chat at that gateway, and then only from
  the scheduler of the chat `with`, only to its own account; everything
  else is ignored before anything is asked (`schedule.tcl OnMessage`,
  `OnChanged`). It re-lists that chat; a `cancelled` one with an `id`
  first drops the row of that item.

## 6. Release

The scheduler sends the message as the user, to the user's server's usual
outgoing path:

- **A server scheduler** sends the stored `<message/>` with `from` set to
  the user's **bare JID** (whatever the client put is overwritten), and
  `to`, `type`, `id`, origin-id, the marker and the payload as submitted.
  No `<delay/>`: the recipient sees it sent at the release time. It passes
  the server's outgoing processing as the user's own send does, so the
  user's archive (XEP-0313) keeps it with a stanza-id and every resource of
  the user gets a sent-carbon (XEP-0280). A release to a JID the user has
  blocked meanwhile is not sent and becomes `failed` with `blocked`. An
  error returned for a message released in the last 10 minutes makes the
  item `failed` with that error's condition. A room accepts a message from
  the user's bare JID only while the user is a MUC/Sub subscriber, so a
  client offers scheduling in a room only then.
- **A gateway** hands the message to its network when it is submitted; at
  release, it mirrors the sent message into the user's archive and carbons
  as the user (XEP-0356), with the origin-id it was submitted with.

The client (`message.tcl` Classify, `schedule.tcl Released`, `omemo.tcl
OnMessage`):

- The released message is matched to the scheduled row by its origin-id
  **before** it is decrypted (a live copy of ours naming a held row skips
  the OMEMO module's decryption and its drop of our own echo): the row, with the plaintext the device holds,
  moves into the history as a sent message, stamped at the release, and
  the copy is not decrypted (so no OMEMO message key is used twice, and a
  device that cannot decrypt its own message still has it).
- An item that a list no longer shows, or that a `cancel` finds gone
  (`item-not-found`), was released (another device's `release`, the
  scheduler's own time, a release racing the cancel) or cancelled
  elsewhere, which the list cannot tell apart: the row waits, hidden, for
  its copy (a carbon, or the archive's catch-up) and moves into the history
  when it comes. A row that waits more than 30 days is dropped. Only a
  `cancel` this device made and the scheduler took, or a `<changed
  what='cancelled'/>` naming the item, drops the row at once.
- Receipts and markers for the released message come to the user's bare
  JID and are matched by id like any others.

## 7. The client's state

- A device lists every chat's items on each `<Ready>`: first without
  `with`, then with `with` for each chat that has items, and keeps the
  plaintext of each (an OMEMO payload is decrypted once, here).
- A submit stores the row at once with the plaintext the device has; the
  result gives it the scheduler's id.
- A submit whose answer never came (the link dropped, the iq timed out) is
  sent again at the next sign-in or resumption only after the chat's list
  has answered: an item there with the row's origin-id is the row's, and
  nothing is submitted twice. A scheduler SHOULD also answer a submit
  whose origin-id one of the user's items for the same chat already has
  with that item.
- A listed item's OMEMO payload is read with no side effect: only a device
  on the account's own device list, under the identity key the client
  pins for it, opens it, on copies of the session and keys that are
  dropped after; no session, pre-key, trust or device row is made or
  changed, nothing is answered or healed. Anything else is shown
  unreadable.

## 8. Security considerations

- The scheduler holds the message, as encrypted as the client made it, for
  up to `max-horizon`. A server scheduler sees what any server sees of the
  message, plus when it will go; a gateway already sees its network's
  messages in the clear.
- OMEMO held for long: the recipient decrypts a message older than ones
  sent since, which the Double Ratchet's skipped keys cover up to the
  receiver's limit (about 1000 messages in that session meanwhile). A
  session the recipient rebuilt, or a device the recipient added after the
  submit, cannot read it; the recipient's client heals as for any message
  it cannot read. Accepted, with no warning.
- Any domain can say it schedules. Taking one that is neither the
  account's server nor a gateway the user registered with would let it
  hold, drop or invent the user's scheduled messages, and feed its
  "listed" payloads to the client as the user's own (the audit of
  2026-10-26, #1). Hence §3's rule, and the side-effect-free reading of
  listed payloads in §7: a listed item is no server's delivery, so it
  never reaches the OMEMO state of the account's own devices.
- The headline's sender is checked (§5): any other entity's `<changed/>`
  is ignored. A list answer is taken only from the chat's scheduler, and an
  item whose `to` is not the chat listed is dropped.
- The release's sender is the user's bare JID, as a carbon or an archive
  entry of the user's own: the usual checks of those apply, and an
  origin-id matches only a row of this account, for the same chat.

## 9. Interoperability

- A client without this extension sees the released message as a message
  the user sent from another device.
- Clients that do not speak it see no scheduled items, only the messages
  when they go.
